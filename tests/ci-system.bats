#!/usr/bin/env bats
# -------------------------------------------------------
# ci/system tests
#
# Runs ci/system with stub git, docker and uname first on PATH, so the standard's install-tools
# "clones" a bats that only prints its version. Checks the build for the machine's own
# architecture, the four docker run lines, that bats comes from install-tools, and that a failing
# install, build, run or TAP stream, or an image of another architecture, fails the script.
# -------------------------------------------------------

load helpers

BATS_PIN=3bca150ec86275d6d9d5a4fd7d48ab8b6c6f3d87
IMAGE_ID=sha256:5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e

setup() {
    STUB_BIN="$BATS_TEST_TMPDIR/bin"
    STUB_STATE="$BATS_TEST_TMPDIR/state"
    mkdir -p "$STUB_BIN" "$STUB_STATE"
    : > "$STUB_STATE/docker.log"
    : > "$STUB_STATE/git.log"
    write_git_stub
    write_docker_stub
    write_uname_stub
    export STUB_STATE IMAGE_ID BATS_PIN RUNNER_TEMP="$BATS_TEST_TMPDIR"
    # install-tools would add its folder to a real job's later steps.
    unset GITHUB_PATH
    TOOLS="$BATS_TEST_TMPDIR/tools"
}

# A git that answers clone by making the folder with a bin/bats that prints the pinned version,
# and rev-parse with the commit STUB_COMMIT or the pin, and logs each call.
write_git_stub() {
    cat > "$STUB_BIN/git" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_STATE/git.log"
for arg in "$@"; do
    case "$arg" in
        clone)
            mkdir -p "${@: -1}/bin"
            printf '#!/bin/bash\necho "Bats 1.13.0"\n' > "${@: -1}/bin/bats"
            chmod +x "${@: -1}/bin/bats"
            exit 0
            ;;
        rev-parse) printf '%s\n' "${STUB_COMMIT:-$BATS_PIN}"; exit 0 ;;
    esac
done
EOF
    chmod +x "$STUB_BIN/git"
}

# A docker that logs each call as one line, writes IMAGE_ID to the --iidfile of a build (or
# fails it with STUB_BUILD_FAIL), answers image inspect with STUB_PLATFORM or linux/amd64, and
# answers each run with the TAP and exit status found in
# state/files.tap and state/files.rc, or the integration, wholerun or nights ones, else a clean
# two-test stream.
write_docker_stub() {
    cat > "$STUB_BIN/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s ' "$@" >> "$STUB_STATE/docker.log"
printf '\n' >> "$STUB_STATE/docker.log"
case "$1" in
    build)
        [[ -z "${STUB_BUILD_FAIL:-}" ]] || exit 1
        while (( $# )); do
            [[ "$1" == --iidfile ]] && printf '%s' "$IMAGE_ID" > "$2"
            shift
        done
        ;;
    image) printf '%s\n' "${STUB_PLATFORM:-linux/amd64}" ;;
    run)
        case "$*" in
            *files.bats*) name=files ;;
            *integration.bats*) name=integration ;;
            *wholerun.bats*) name=wholerun ;;
            *nights.bats*) name=nights ;;
            *) exit 3 ;;
        esac
        if [[ -f "$STUB_STATE/$name.tap" ]]; then cat "$STUB_STATE/$name.tap"; else printf '1..2\nok 1 a\nok 2 b\n'; fi
        if [[ -f "$STUB_STATE/$name.rc" ]]; then exit "$(< "$STUB_STATE/$name.rc")"; fi
        ;;
esac
EOF
    chmod +x "$STUB_BIN/docker"
}

# A uname that answers -m with STUB_MACHINE or x86_64.
write_uname_stub() {
    cat > "$STUB_BIN/uname" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == -m ]] || exit 2
printf '%s\n' "${STUB_MACHINE:-x86_64}"
EOF
    chmod +x "$STUB_BIN/uname"
}

# Run ci/system from the repository root with the stubs first on PATH.
run_ci_system() {
    run bash -c 'cd "$1" && PATH="$2:$PATH" exec ci/system' _ "$REPO_DIR" "$STUB_BIN"
}

# Print line $1 of the docker log, without the trailing space the stub leaves.
docker_line() {
    local line
    line="$(sed -n "${1}p" "$STUB_STATE/docker.log")"
    printf '%s\n' "${line% }"
}

# Write TAP text $2 to the stub's answer for run $1.
set_tap() {
    printf '%s\n' "$2" > "$STUB_STATE/$1.tap"
}

@test "ci/system builds ci/bookworm by itself and runs the image four times: files, integration, wholerun, nights" {
    run_ci_system
    [ "$status" -eq 0 ]
    [[ "$(docker_line 1)" == "build --quiet --platform linux/amd64 --iidfile "*" ci/bookworm" ]]
    [ "$(docker_line 2)" = "image inspect --format {{.Os}}/{{.Architecture}} $IMAGE_ID" ]
    [ "$(wc -l < "$STUB_STATE/docker.log")" -eq 6 ]
    [[ "$(docker_line 3)" == *" $TOOLS/bin/bats --tap tests/container/files.bats" ]]
    [[ "$(docker_line 4)" == *" $TOOLS/bin/bats --tap tests/container/integration.bats" ]]
    [[ "$(docker_line 5)" == *" $TOOLS/bin/bats --tap tests/container/wholerun.bats" ]]
    [[ "$(docker_line 6)" == *" $TOOLS/bin/bats --tap tests/container/nights.bats" ]]
    [[ "$output" == *"ci/system: the suites run on linux/amd64, natively"* ]]
}

@test "On an arm64 machine ci/system builds and runs the arm64 image" {
    STUB_MACHINE=aarch64 STUB_PLATFORM=linux/arm64 run_ci_system
    [ "$status" -eq 0 ]
    [[ "$(docker_line 1)" == "build --quiet --platform linux/arm64 --iidfile "*" ci/bookworm" ]]
    [ "$(wc -l < "$STUB_STATE/docker.log")" -eq 6 ]
    [[ "$output" == *"ci/system: the suites run on linux/arm64, natively"* ]]
}

@test "ci/system fails and runs nothing when the image is of another architecture, so never through emulation" {
    STUB_MACHINE=aarch64 STUB_PLATFORM=linux/amd64 run_ci_system
    [ "$status" -ne 0 ]
    [[ "$output" == *"the image is linux/amd64, not linux/arm64"* ]]
    [ "$(wc -l < "$STUB_STATE/docker.log")" -eq 2 ]
    STUB_MACHINE=x86_64 STUB_PLATFORM=linux/arm64 run_ci_system
    [ "$status" -ne 0 ]
    ! grep -q '^run ' "$STUB_STATE/docker.log"
}

@test "ci/system fails and builds nothing on a machine that is neither amd64 nor arm64" {
    STUB_MACHINE=riscv64 run_ci_system
    [ "$status" -ne 0 ]
    [[ "$output" == *"runs on amd64 or arm64 only, not on riscv64"* ]]
    [ ! -s "$STUB_STATE/docker.log" ]
}

@test "Every docker run line drops the container, cuts the network, mounts the checkout read-only and names the image by its ID" {
    local n line
    run_ci_system
    [ "$status" -eq 0 ]
    for n in 3 4 5 6; do
        line="$(docker_line "$n")"
        [[ "$line" == "run --rm "* ]]
        [[ "$line" == *" --network none "* ]]
        [[ "$line" == *" --volume $REPO_DIR:/src:ro "* ]]
        [[ "$line" == *" --volume $TOOLS:$TOOLS:ro "* ]]
        [[ "$line" =~ --volume\ [^\ ]+:/work\  ]]
        [[ "$line" == *" --env TMPDIR=/work "* ]]
        [[ "$line" == *" $IMAGE_ID $TOOLS/bin/bats "* ]]
    done
}

@test "No docker run line passes a --device option or binds /dev" {
    local n line
    run_ci_system
    [ "$status" -eq 0 ]
    for n in 3 4 5 6; do
        line="$(docker_line "$n")"
        [[ "$line" != *'--device'* ]]
        [[ "$line" != *':/dev'* ]]
        [[ "$line" != *' /dev'* ]]
    done
}

@test "Only the integration, whole-run and nights runs are privileged" {
    run_ci_system
    [ "$status" -eq 0 ]
    [[ "$(docker_line 3)" != *'--privileged'* ]]
    [[ "$(docker_line 4)" == *" --privileged "*" $IMAGE_ID "* ]]
    [[ "$(docker_line 5)" == *" --privileged "*" $IMAGE_ID "* ]]
    [[ "$(docker_line 6)" == *" --privileged "*" $IMAGE_ID "* ]]
}

@test "ci/system takes bats from install-tools, which clones bats-core at its tag and checks the commit" {
    run_ci_system
    [ "$status" -eq 0 ]
    grep -q 'clone .*--branch v1.13.0 ' "$STUB_STATE/git.log"
    grep -q 'rev-parse HEAD' "$STUB_STATE/git.log"
}

@test "ci/system fails and builds nothing when bats-core is at another commit" {
    STUB_COMMIT=0000000000000000000000000000000000000000 run_ci_system
    [ "$status" -ne 0 ]
    [ ! -s "$STUB_STATE/docker.log" ]
}

@test "ci/system fails and runs nothing when the build fails" {
    STUB_BUILD_FAIL=1 run_ci_system
    [ "$status" -ne 0 ]
    [ "$(wc -l < "$STUB_STATE/docker.log")" -eq 1 ]
}

@test "ci/system fails on a skip in the files run and still runs the other three runs" {
    set_tap files $'1..2\nok 1 a\nok 2 b # skip no tool'
    run_ci_system
    [ "$status" -ne 0 ]
    [ "$(wc -l < "$STUB_STATE/docker.log")" -eq 6 ]
}

@test "ci/system fails on a test that is not ok in the integration run" {
    set_tap integration $'1..2\nok 1 a\nnot ok 2 b'
    run_ci_system
    [ "$status" -ne 0 ]
}

@test "ci/system fails on a test that is not ok in the whole-run run, and on a skip there" {
    set_tap wholerun $'1..2\nok 1 a\nnot ok 2 b'
    run_ci_system
    [ "$status" -ne 0 ]
    set_tap wholerun $'1..2\nok 1 a\nok 2 b # skip no loop'
    run_ci_system
    [ "$status" -ne 0 ]
}

@test "ci/system fails on a test that is not ok in the nights run, and on a skip there" {
    set_tap nights $'1..2\nok 1 a\nnot ok 2 b'
    run_ci_system
    [ "$status" -ne 0 ]
    set_tap nights $'1..2\nok 1 a\nok 2 b # skip no loop'
    run_ci_system
    [ "$status" -ne 0 ]
}

@test "ci/system fails on an empty plan and on a short run" {
    set_tap integration '1..0'
    run_ci_system
    [ "$status" -ne 0 ]
    set_tap integration $'1..3\nok 1 a\nok 2 b'
    run_ci_system
    [ "$status" -ne 0 ]
}

@test "ci/system fails when docker run exits non-zero although every test is ok" {
    printf '1\n' > "$STUB_STATE/files.rc"
    run_ci_system
    [ "$status" -ne 0 ]
    [ "$(wc -l < "$STUB_STATE/docker.log")" -eq 6 ]
}
