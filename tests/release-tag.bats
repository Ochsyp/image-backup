#!/usr/bin/env bats
# -------------------------------------------------------
# release-tag tests
#
# Runs tools/release-tag in throwaway repositories, a bare origin and a clone holding a copy
# of tools/release-meta, with test SSH keys and piped answers, and holds it to the tag it
# signs and pushes, its refusals, which leave no tag behind, and its usage errors. git reads
# no user or system configuration and no repository from the environment.
# -------------------------------------------------------

load helpers

RELEASE_TAG="$REPO_DIR/tools/release-tag"
# The repository URL of the synthetic changelogs, a placeholder.
BASE=https://github.com/example/image-backup

# Two signing keys without a passphrase, an allowed signers file that lists only the first,
# release-key, for the principal maintainer, and one that lists only the second, other-key,
# for another principal, as an everyday signing setup may.
setup_file() {
    clear_git_repo_env
    ssh-keygen -q -t ed25519 -N '' -C maintainer -f "$BATS_FILE_TMPDIR/release-key"
    ssh-keygen -q -t ed25519 -N '' -C other -f "$BATS_FILE_TMPDIR/other-key"
    printf 'maintainer namespaces="git" %s\n' "$(cut -d ' ' -f 1,2 "$BATS_FILE_TMPDIR/release-key.pub")" \
        > "$BATS_FILE_TMPDIR/allowed_signers"
    printf 'maintainer@example.com namespaces="git" %s\n' \
        "$(cut -d ' ' -f 1,2 "$BATS_FILE_TMPDIR/other-key.pub")" > "$BATS_FILE_TMPDIR/everyday_signers"
}

# A git configuration of the test's own, fixed commit dates so that hashes and dates repeat,
# and the paths of origin and the clone, which a test creates. GITHUB_ACTIONS and
# RELEASE_META_TODAY are cleared because either would change what release-meta prints, and
# RELEASE_TAG_PIPED_ANSWERS=1 lets release-tag read the answers the tests pipe in.
setup() {
    unset GITHUB_ACTIONS RELEASE_META_TODAY
    export RELEASE_TAG_PIPED_ANSWERS=1
    export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_DATE=2000-01-01T00:00:00Z GIT_COMMITTER_DATE=2000-01-01T00:00:00Z
    printf '[user]\n\tname = Maintainer\n\temail = maintainer@example.com\n[init]\n\tdefaultBranch = main\n' \
        > "$GIT_CONFIG_GLOBAL"
    ORIGIN="$BATS_TEST_TMPDIR/origin.git"
    CLONE="$BATS_TEST_TMPDIR/clone"
    RUN_DIR="$CLONE"
}

# Every run, refused or not, removes the directory it extracts the release files into.
teardown() {
    local -a left=("$BATS_TEST_TMPDIR"/tmp.*)
    if [[ -e "${left[0]}" ]]; then
        printf 'temporary files left behind: %s\n' "${left[*]}" >&2
        return 1
    fi
}

# Write the synthetic image-backup of the clone as the one line VERSION="$1".
write_version() {
    printf 'VERSION="%s"\n' "$1" > "$CLONE/image-backup"
}

# Write the clone's CHANGELOG.md: ## [Unreleased] holding the entry $1 unless it is empty,
# then a section dated 2000-01-01 for each further argument, a version, newest first, and
# the link references release-meta expects.
write_changelog() {
    local entry="$1" i n
    shift
    local -a versions=("$@")
    n=${#versions[@]}
    {
        printf '# Changelog\n\n## [Unreleased]\n\n'
        [[ -n "$entry" ]] && printf -- '- %s\n\n' "$entry"
        for (( i = 0; i < n; i++ )); do
            printf '## [%s] - 2000-01-01\n\n- Release %s.\n\n' "${versions[i]}" "${versions[i]}"
        done
        if (( n == 0 )); then
            printf '[Unreleased]: %s/commits/main\n' "$BASE"
        else
            printf '[Unreleased]: %s/compare/v%s...HEAD\n' "$BASE" "${versions[0]}"
        fi
        for (( i = 0; i < n; i++ )); do
            if (( i == n - 1 )); then
                printf '[%s]: %s/releases/tag/v%s\n' "${versions[i]}" "$BASE" "${versions[i]}"
            else
                printf '[%s]: %s/compare/v%s...v%s\n' "${versions[i]}" "$BASE" "${versions[i+1]}" "${versions[i]}"
            fi
        done
    } > "$CLONE/CHANGELOG.md"
}

# Commit every change in the clone with the message $1.
commit() {
    git -C "$CLONE" add -A
    git -C "$CLONE" commit -q -m "$1"
}

# Create the bare repository origin and its clone, with tools/release-meta copied in and a
# first commit at VERSION="0.0.0" with an [Unreleased] entry.
init_repos() {
    git init -q --bare "$ORIGIN"
    git clone -q "$ORIGIN" "$CLONE" 2> /dev/null
    mkdir "$CLONE/tools"
    cp "$REPO_DIR/tools/release-meta" "$CLONE/tools/release-meta"
    write_version 0.0.0
    write_changelog "Work in progress."
    commit "chore: start"
}

# Create origin and the clone as init_repos does, then the release commit of 1.0.0, whose
# hash goes to RELEASE_COMMIT, and a later change, and push main.
make_repos() {
    init_repos
    write_version 1.0.0
    write_changelog "" 1.0.0
    commit "chore: release v1.0.0 (#1)"
    RELEASE_COMMIT="$(git -C "$CLONE" rev-parse HEAD)"
    write_changelog "A later change." 1.0.0
    commit "docs: a later change (#2)"
    git -C "$CLONE" push -q origin main
}

# Set the clone's own config up for signing as CONTRIBUTING.md describes, with the key $1,
# release-key by default, and the allowed signers file that lists release-key.
configure_signing() {
    git -C "$CLONE" config --local gpg.format ssh
    git -C "$CLONE" config --local user.signingkey "$BATS_FILE_TMPDIR/${1:-release-key}"
    git -C "$CLONE" config --local gpg.ssh.allowedSignersFile "$BATS_FILE_TMPDIR/allowed_signers"
}

# Point the clone's gpg.ssh.program at a stand-in for ssh-keygen that answers every
# verification with the line FAKE_LINE and the status FAKE_STATUS, for the answers a real key
# cannot give, and passes signing and every other call to the real ssh-keygen.
use_fake_keygen() {
    cat > "$BATS_TEST_TMPDIR/fake-keygen" <<'EOF'
#!/bin/bash
case "$1 $2" in
    "-Y find-principals") echo maintainer ;;
    "-Y verify") cat > /dev/null; echo "${FAKE_LINE:?}"; exit "${FAKE_STATUS:?}" ;;
    *) exec ssh-keygen "$@" ;;
esac
EOF
    chmod +x "$BATS_TEST_TMPDIR/fake-keygen"
    git -C "$CLONE" config gpg.ssh.program "$BATS_TEST_TMPDIR/fake-keygen"
}

# Run release-tag in RUN_DIR with the arguments after ANSWERS and the text ANSWERS on stdin,
# through bats `run --separate-stderr`.
run_release_tag() {
    run --separate-stderr _exec_release_tag "$@"
}

# Execute release-tag in RUN_DIR with $1 on stdin and TMPDIR in the test's directory, which
# teardown checks.
_exec_release_tag() {
    local answers="$1"
    shift
    cd "$RUN_DIR" && printf '%s' "$answers" | TMPDIR="$BATS_TEST_TMPDIR" "$RELEASE_TAG" "$@"
}

# Fail unless the run exited 1 with a stderr line that reads exactly "release-tag: " and $1.
assert_refused() {
    local line
    if [[ "$status" -eq 1 ]]; then
        for line in "${stderr_lines[@]}"; do
            [[ "$line" == "release-tag: $1" ]] && return 0
        done
    fi
    printf 'exit status %s; no stderr line: release-tag: %s\nstderr:\n%s\n' "$status" "$1" "$stderr" >&2
    return 1
}

# Fail unless tag $2, v1.0.0 by default, exists exactly where $1 says: none, clone or both.
assert_tag_in() {
    local tag="${2:-v1.0.0}" in_clone=no in_origin=no
    git -C "$CLONE" rev-parse -q --verify "refs/tags/$tag" > /dev/null && in_clone=yes
    git -C "$ORIGIN" rev-parse -q --verify "refs/tags/$tag" > /dev/null && in_origin=yes
    case "$1:$in_clone:$in_origin" in
        none:no:no|clone:yes:no|both:yes:yes) return 0 ;;
    esac
    printf 'tag %s: in the clone %s, on origin %s; expected %s\n' "$tag" "$in_clone" "$in_origin" "$1" >&2
    return 1
}

# Run release-tag with the arguments after MESSAGE and fail unless it exits 64 with nothing on
# stdout, "release-tag: MESSAGE" as its first stderr line and the usage after it.
expect_usage_error() {
    local message="$1"
    shift
    RUN_DIR="$BATS_TEST_TMPDIR"
    run_release_tag '' "$@"
    if [[ "$status" -ne 64 || -n "$output" || "${stderr_lines[0]-}" != "release-tag: $message" \
        || "${stderr_lines[1]-}" != "Usage: "*" vX.Y.Z" ]]; then
        printf 'release-tag %s: exit status %s, stderr:\n%s\n' "$*" "$status" "$stderr" >&2
        return 1
    fi
}

@test "Answering y twice signs v1.0.0 on the release commit and pushes it, annotated, signed and verified" {
    make_repos
    configure_signing
    run_release_tag $'y\ny\n' v1.0.0
    if [[ "$status" -ne 0 ]]; then
        printf 'exit status %s, stderr:\n%s\n' "$status" "$stderr" >&2
        return 1
    fi
    [[ "$output" == "Release commit: $RELEASE_COMMIT"$'\n'"  chore: release v1.0.0 (#1)"$'\n'* ]]
    [[ "$output" == *$'\n'"Previous release: none"$'\n'"Commits in this first release:"$'\n'* ]]
    [[ "$output" == *" chore: start"$'\n'"Pushed v1.0.0. Next steps:"$'\n'* ]]
    [[ "$stderr" == *"Sign v1.0.0 on $RELEASE_COMMIT? [y/N] "* ]]
    [[ "$stderr" == *"Push v1.0.0 to origin? [y/N] "* ]]
    assert_tag_in both
    [ "$(git -C "$ORIGIN" cat-file -t refs/tags/v1.0.0)" = tag ]
    [ "$(git -C "$ORIGIN" rev-parse 'refs/tags/v1.0.0^{commit}')" = "$RELEASE_COMMIT" ]
    [ "$(git -C "$ORIGIN" for-each-ref --format='%(tag)|%(contents:subject)' refs/tags/v1.0.0)" = 'v1.0.0|image-backup v1.0.0' ]
    [[ "$(git -C "$ORIGIN" cat-file tag refs/tags/v1.0.0)" == *'-----BEGIN SSH SIGNATURE-----'* ]]
    run git -C "$ORIGIN" -c gpg.ssh.allowedSignersFile="$BATS_FILE_TMPDIR/allowed_signers" verify-tag v1.0.0
    [ "$status" -eq 0 ]
    [[ "$output" == 'Good "git" signature for maintainer with ED25519 key SHA256:'* ]]
}

@test "A second release names the previous tag and lists only the commits since it" {
    local second
    make_repos
    configure_signing
    git -C "$CLONE" tag -a -m "image-backup v1.0.0" v1.0.0 "$RELEASE_COMMIT"
    git -C "$CLONE" push -q origin refs/tags/v1.0.0
    write_version 1.1.0
    write_changelog "" 1.1.0 1.0.0
    commit "chore: release v1.1.0 (#3)"
    second="$(git -C "$CLONE" rev-parse HEAD)"
    git -C "$CLONE" push -q origin main
    run_release_tag $'y\nn\n' v1.1.0
    [ "$status" -eq 0 ]
    [[ "$output" == *$'\n'"Previous release: v1.0.0"$'\n'"Commits since v1.0.0:"$'\n'* ]]
    [[ "$output" == *" chore: release v1.1.0 (#3)"$'\n'* ]]
    [[ "$output" == *" docs: a later change (#2)"$'\n'* ]]
    [[ "$output" != *"chore: start"* ]]
    [ "$(git -C "$CLONE" rev-parse 'refs/tags/v1.1.0^{commit}')" = "$second" ]
}

@test "A release pull request merged with a merge commit gets its tag on the merge commit" {
    local merge
    init_repos
    configure_signing
    git -C "$CLONE" switch -q -c chore/release-1.0.0
    write_version 1.0.0
    write_changelog "" 1.0.0
    commit "chore: release v1.0.0"
    git -C "$CLONE" switch -q main
    git -C "$CLONE" merge -q --no-ff -m "Merge pull request #1 from chore/release-1.0.0" chore/release-1.0.0
    merge="$(git -C "$CLONE" rev-parse HEAD)"
    git -C "$CLONE" push -q origin main
    run_release_tag $'y\nn\n' v1.0.0
    [ "$status" -eq 0 ]
    [ "$(git -C "$CLONE" rev-parse 'refs/tags/v1.0.0^{commit}')" = "$merge" ]
}

@test "Any answer to the signing question but y or yes stops with exit 1 and leaves no tag" {
    local answers
    make_repos
    configure_signing
    for answers in $'n\n' $'\n' '' $'yes please\n'; do
        run_release_tag "$answers" v1.0.0
        assert_refused "stopped; nothing was created"
        [[ "$stderr" != *"Push v1.0.0"* ]]
        assert_tag_in none
    done
    run_release_tag $'yes\nno\n' v1.0.0
    [ "$status" -eq 0 ]
    assert_tag_in clone
}

@test "Declining the push keeps only the verified local tag and says how to push or delete it" {
    make_repos
    configure_signing
    run_release_tag $'y\nn\n' v1.0.0
    [ "$status" -eq 0 ]
    assert_tag_in clone
    [[ "$output" == *$'\n'"The signed tag v1.0.0 stays in this clone only."$'\n'* ]]
    [[ "$output" == *$'\n'"  Push it:   git push origin refs/tags/v1.0.0"$'\n'* ]]
    [[ "$output" == *$'\n'"  Delete it: git tag -d v1.0.0"$'\n'"Once v1.0.0 is pushed:"$'\n'* ]]
    run git -C "$CLONE" verify-tag v1.0.0
    [ "$status" -eq 0 ]
    [[ "$output" == 'Good "git" signature for maintainer with ED25519 key SHA256:'* ]]
}

@test "A tag that exists on origin, or only in this clone, is refused and left as it is" {
    make_repos
    configure_signing
    git -C "$ORIGIN" tag v1.0.0 "$RELEASE_COMMIT"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "tag v1.0.0 already exists on origin"
    [ "$(git -C "$ORIGIN" cat-file -t refs/tags/v1.0.0)" = commit ]
    git -C "$ORIGIN" tag -d v1.0.0 > /dev/null
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "tag v1.0.0 exists in this clone but not on origin; delete it with git tag -d v1.0.0 if it is left over"
    assert_tag_in clone
    [ "$(git -C "$CLONE" cat-file -t refs/tags/v1.0.0)" = commit ]
}

@test "A fetch that would move a local tag stops the release" {
    make_repos
    configure_signing
    git -C "$CLONE" tag v0.9.0 "$RELEASE_COMMIT~1"
    git -C "$ORIGIN" tag v0.9.0 "$RELEASE_COMMIT"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git fetch --tags origin failed; if it names a tag it would clobber, that tag moved on origin: find out why before any release"
    [[ "$stderr" == *"would clobber existing tag"* ]]
    assert_tag_in none
}

@test "A version that no commit on origin/main sets is refused, even when a local commit sets it" {
    local message='no commit on origin/main sets VERSION="2.0.0" in image-backup; merge the release pull request first'
    make_repos
    configure_signing
    run_release_tag $'y\ny\n' v2.0.0
    assert_refused "$message"
    write_version 2.0.0
    commit "chore: release v2.0.0"
    run_release_tag $'y\ny\n' v2.0.0
    assert_refused "$message"
    assert_tag_in none v2.0.0
}

@test "Two commits on origin/main that each set the VERSION are refused" {
    local second
    make_repos
    configure_signing
    write_version 1.0.1
    commit "chore: release v1.0.1 (#3)"
    write_version 1.0.0
    commit "revert: back to 1.0.0 (#4)"
    second="$(git -C "$CLONE" rev-parse HEAD)"
    git -C "$CLONE" push -q origin main
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "2 commits on origin/main set VERSION=\"1.0.0\" in image-backup: $second $RELEASE_COMMIT; find out why before any release"
    assert_tag_in none
}

@test "A later commit that only moves the VERSION line leaves the tag on the release commit" {
    local release
    init_repos
    configure_signing
    printf 'VERSION="1.0.0"\n# one\n# two\n' > "$CLONE/image-backup"
    write_changelog "" 1.0.0
    commit "chore: release v1.0.0 (#1)"
    release="$(git -C "$CLONE" rev-parse HEAD)"
    printf '# one\n# two\nVERSION="1.0.0"\n' > "$CLONE/image-backup"
    commit "refactor: move the VERSION line (#2)"
    git -C "$CLONE" push -q origin main
    # git log -G finds both commits; the first parent of the second already has the line.
    run git -C "$CLONE" log --first-parent --format=%H -G '^VERSION="1\.0\.0"$' main -- image-backup
    [ "${#lines[@]}" -eq 2 ]
    run_release_tag $'y\nn\n' v1.0.0
    [ "$status" -eq 0 ]
    [ "$(git -C "$CLONE" rev-parse 'refs/tags/v1.0.0^{commit}')" = "$release" ]
}

@test "A release commit at which release-meta check --release fails is refused, after its problems" {
    local release
    init_repos
    configure_signing
    write_version 1.0.0
    write_changelog "Left behind." 1.0.0
    commit "chore: release v1.0.0 (#1)"
    release="$(git -C "$CLONE" rev-parse HEAD)"
    git -C "$CLONE" push -q origin main
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "release-meta check --release v1.0.0 fails at commit $release; a merged commit cannot change, so release the next version with the fix"
    [[ "$stderr" == *"release-meta: CHANGELOG.md:5: [Unreleased] is not empty; release v1.0.0 moves every entry under ## [1.0.0]"* ]]
    [[ "$stderr" != *"Sign v1.0.0"* ]]
    assert_tag_in none
}

@test "gpg.format other than ssh, or no user.signingkey, is refused with a pointer to CONTRIBUTING.md" {
    local setup="set up release signing in this clone as the Releasing section of CONTRIBUTING.md describes"
    make_repos
    configure_signing
    git -C "$CLONE" config gpg.format openpgp
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git config --local gpg.format must be ssh, not openpgp; $setup"
    git -C "$CLONE" config --unset gpg.format
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git config --local gpg.format must be ssh; $setup"
    git -C "$CLONE" config gpg.format ssh
    git -C "$CLONE" config --unset user.signingkey
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git config --local user.signingkey must name the release-signing key; $setup"
    assert_tag_in none
}

# The global config may sign everyday work with another key, which hosts would reject.
@test "A signing setup in the global git config alone is refused" {
    make_repos
    git config --global gpg.format ssh
    git config --global user.signingkey "$BATS_FILE_TMPDIR/other-key"
    git config --global gpg.ssh.allowedSignersFile "$BATS_FILE_TMPDIR/everyday_signers"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git config --local gpg.format must be ssh; set up release signing in this clone as the Releasing section of CONTRIBUTING.md describes"
    assert_tag_in none
}

@test "A missing gpg.ssh.allowedSignersFile setting or file is refused" {
    local setup="set up release signing in this clone as the Releasing section of CONTRIBUTING.md describes" missing
    make_repos
    configure_signing
    git -C "$CLONE" config --unset gpg.ssh.allowedSignersFile
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git config --local gpg.ssh.allowedSignersFile must name the allowed signers file; $setup"
    git -C "$CLONE" config gpg.ssh.allowedSignersFile "$BATS_TEST_TMPDIR/missing"
    # git on Windows may store the path in its own form, so the message is built from it.
    missing="$(git -C "$CLONE" config --type=path --get gpg.ssh.allowedSignersFile)"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "the allowed signers file $missing does not exist; $setup"
    assert_tag_in none
}

@test "A signing key that the allowed signers file does not list is refused and its tag deleted" {
    make_repos
    configure_signing other-key
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "the signature on v1.0.0 does not verify for the principal maintainer with gpg.ssh.allowedSignersFile (No principal matched.); the tag is deleted"
    [[ "$stderr" == *'Good "git" signature with ED25519 key SHA256:'* ]]
    [[ "$stderr" != *"Push v1.0.0"* ]]
    assert_tag_in none
}

# verify-tag exits 0 here, so only the principal in its "Good" line tells the keys apart.
@test "A key that the allowed signers file lists for another principal is refused and its tag deleted" {
    local fingerprint
    make_repos
    configure_signing other-key
    git -C "$CLONE" config gpg.ssh.allowedSignersFile "$BATS_FILE_TMPDIR/everyday_signers"
    fingerprint="$(ssh-keygen -lf "$BATS_FILE_TMPDIR/other-key.pub" | cut -d ' ' -f 2)"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "the signature on v1.0.0 does not verify for the principal maintainer with gpg.ssh.allowedSignersFile (Good \"git\" signature for maintainer@example.com with ED25519 key $fingerprint); the tag is deleted"
    [[ "$stderr" != *"Push v1.0.0"* ]]
    assert_tag_in none
}

@test "A verify-tag that exits 0 without the principal, or names it but fails, is refused" {
    local prefix="the signature on v1.0.0 does not verify for the principal maintainer with gpg.ssh.allowedSignersFile"
    make_repos
    configure_signing
    use_fake_keygen
    FAKE_LINE='Good "git" signature with ED25519 key SHA256:AAAA' FAKE_STATUS=0 \
        run_release_tag $'y\ny\n' v1.0.0
    assert_refused "$prefix (Good \"git\" signature with ED25519 key SHA256:AAAA); the tag is deleted"
    assert_tag_in none
    FAKE_LINE='Good "git" signature for maintainer with ED25519 key SHA256:AAAA' FAKE_STATUS=1 \
        run_release_tag $'y\ny\n' v1.0.0
    assert_refused "$prefix (Good \"git\" signature for maintainer with ED25519 key SHA256:AAAA); the tag is deleted"
    assert_tag_in none
}

@test "A push that origin rejects is refused and deletes the local tag" {
    make_repos
    configure_signing
    printf '#!/bin/sh\nexit 1\n' > "$ORIGIN/hooks/pre-receive"
    chmod +x "$ORIGIN/hooks/pre-receive"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "git push origin refs/tags/v1.0.0 failed; the local tag is deleted, so run release-tag again"
    assert_tag_in none
}

@test "A release tag that exists only in this clone is refused, since the workflow reads origin's tags" {
    make_repos
    configure_signing
    git -C "$CLONE" tag -a -m "image-backup v0.9.0" v0.9.0 "$RELEASE_COMMIT~1"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "tag v0.9.0 exists in this clone but not on origin; delete it with git tag -d v0.9.0 if it is left over"
    assert_tag_in none
}

@test "Answers piped in without RELEASE_TAG_PIPED_ANSWERS are refused before any check" {
    make_repos
    configure_signing
    unset RELEASE_TAG_PIPED_ANSWERS
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "stdin is not a terminal; run release-tag in a terminal and answer its questions there"
    [ "${#stderr_lines[@]}" -eq 1 ]
    assert_tag_in none
}

@test "A closed stdin answers no to the signing question without a read error" {
    make_repos
    configure_signing
    run --separate-stderr bash -c 'cd "$1" && TMPDIR="$2" "$3" v1.0.0 <&-' _ \
        "$CLONE" "$BATS_TEST_TMPDIR" "$RELEASE_TAG"
    assert_refused "stopped; nothing was created"
    [[ "$stderr" != *"read error"* ]]
    assert_tag_in none
}

@test "Outside a git work tree, or in a clone without origin, it is refused" {
    make_repos
    configure_signing
    RUN_DIR="$ORIGIN"
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "the current directory is not in a git work tree; run this in a clone of the repository"
    RUN_DIR="$CLONE"
    git -C "$CLONE" remote rename origin upstream
    run_release_tag $'y\ny\n' v1.0.0
    assert_refused "this clone has no remote named origin"
    assert_tag_in none
}

@test "A missing or malformed tag, or a further argument, exits 64 with the usage" {
    expect_usage_error "no tag given"
    expect_usage_error "the tag must be vX.Y.Z, not 1.0.0" 1.0.0
    expect_usage_error "the tag must be vX.Y.Z, not v1.0" v1.0
    expect_usage_error "the tag must be vX.Y.Z, not v01.0.0" v01.0.0
    expect_usage_error "the tag must be vX.Y.Z, not v1.0.0-rc.1" v1.0.0-rc.1
    expect_usage_error "unexpected argument: --push" v1.0.0 --push
}
