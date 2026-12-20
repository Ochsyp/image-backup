#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup lint checks
#
# Holds image-backup, every script under ci/ and the container test helpers to bash -n and
# ShellCheck with no findings, and the ci/ scripts and container files to the git modes CI needs.
# -------------------------------------------------------

load helpers

# The mode check reads this repository's index, never one that a GIT_DIR in the environment
# names.
setup_file() {
    clear_git_repo_env
}

# Set CI_SHELL to every file under ci/ that starts with #!, plus the container test helpers,
# relative to the repository root, and fail if there is none.
find_ci_shell() {
    local path
    CI_SHELL=()
    shopt -s globstar
    for path in "$REPO_DIR"/ci/**; do
        [[ -f "$path" && "$(head -c 2 "$path")" == '#!' ]] && CI_SHELL+=("${path#"$REPO_DIR"/}")
    done
    (( ${#CI_SHELL[@]} > 0 ))
    [[ -f "$REPO_DIR/tests/container/container.bash" ]]
    CI_SHELL+=(tests/container/container.bash)
}

# Fail unless git, once it tracks FILE, records it with mode $2.
assert_git_mode() {
    local entry
    entry="$(cd "$REPO_DIR" && git ls-files --stage -- "$1" 2>/dev/null)" || entry=""
    if [[ -n "$entry" && "$entry" != "$2 "* ]]; then
        printf 'git records %s; want mode %s\n' "$entry" "$2" >&2
        return 1
    fi
}

@test "image-backup passes a bash -n syntax check" {
    run bash -n "$REPO_DIR/image-backup"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "ShellCheck reports nothing in image-backup" {
    command -v shellcheck > /dev/null || skip "shellcheck is not on PATH"
    run_shellcheck -x -f gcc image-backup
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "Every script under ci/ and the container helpers pass a bash -n syntax check" {
    local file
    find_ci_shell
    for file in "${CI_SHELL[@]}"; do
        run bash -n "$REPO_DIR/$file"
        if [[ "$status" -ne 0 || -n "$output" ]]; then
            printf '%s: exit status %s\n%s\n' "$file" "$status" "$output" >&2
            return 1
        fi
    done
}

@test "ShellCheck reports nothing in any script under ci/ or in the container helpers" {
    command -v shellcheck > /dev/null || skip "shellcheck is not on PATH"
    find_ci_shell
    run_shellcheck -x -f gcc "${CI_SHELL[@]}"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# CI runs ci/system by its path, so git must record it as 100755; the helpers are sourced and
# the suites run by bats, which needs no more than that.
@test "Git records ci scripts and container suites as 100755 and the container helpers as 100644" {
    local file
    find_ci_shell
    for file in "${CI_SHELL[@]}"; do
        if [[ "$file" == *.bash ]]; then
            assert_git_mode "$file" 100644
        else
            [[ -x "$REPO_DIR/$file" ]] || { printf '%s is not executable\n' "$file" >&2; return 1; }
            assert_git_mode "$file" 100755
        fi
    done
    for file in "$REPO_DIR"/tests/container/*.bats; do
        assert_git_mode "tests/container/${file##*/}" 100755
    done
}
