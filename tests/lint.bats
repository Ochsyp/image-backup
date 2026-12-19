#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup lint checks
#
# Syntax-checks image-backup and every script under tools/, and checks that git records each
# tool as executable. Holds the script's ShellCheck findings to the per-code counts in
# tests/shellcheck-baseline.txt, so existing findings may only shrink, and allows the
# scripts under tools/ none. Holds every script under ci/ and the container test helpers to
# bash -n, ShellCheck with no findings and the git modes CI needs.
# -------------------------------------------------------

load helpers

BASELINE="$TESTS_DIR/shellcheck-baseline.txt"

# The mode check reads this repository's index, never one that a GIT_DIR in the environment
# names.
setup_file() {
    clear_git_repo_env
}

# Set TOOLS to the path of every file under tools/, relative to the repository root, and
# fail if there is none.
find_tools() {
    local path
    TOOLS=()
    shopt -s globstar
    for path in "$REPO_DIR"/tools/**; do
        [[ -f "$path" ]] && TOOLS+=("${path#"$REPO_DIR"/}")
    done
    (( ${#TOOLS[@]} > 0 ))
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

@test "Every script under tools/ passes a bash -n syntax check" {
    local tool
    find_tools
    for tool in "${TOOLS[@]}"; do
        run bash -n "$REPO_DIR/$tool"
        if [[ "$status" -ne 0 || -n "$output" ]]; then
            printf '%s: exit status %s\n%s\n' "$tool" "$status" "$output" >&2
            return 1
        fi
    done
}

# CI runs each tool by its path, so git must record it as executable. Git Bash runs any file
# that starts with #!, so once git tracks a tool its recorded mode is checked too.
@test "Every script under tools/ is executable, and git records it as 100755 once it tracks it" {
    local tool entry
    find_tools
    for tool in "${TOOLS[@]}"; do
        if [[ ! -x "$REPO_DIR/$tool" ]]; then
            printf '%s is not executable\n' "$tool" >&2
            return 1
        fi
        entry="$(cd "$REPO_DIR" && git ls-files --stage -- "$tool" 2>/dev/null)" || entry=""
        if [[ -n "$entry" && "$entry" != "100755 "* ]]; then
            printf 'git records %s; stage it with git add --chmod=+x\n' "$entry" >&2
            return 1
        fi
    done
}

@test "ShellCheck reports nothing in any script under tools/" {
    command -v shellcheck > /dev/null || skip "shellcheck is not on PATH"
    find_tools
    run_shellcheck -x -f gcc "${TOOLS[@]}"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "The ShellCheck baseline holds only gcc-format findings for image-backup" {
    local line n=0
    local re='^image-backup:[0-9]+:[0-9]+: (error|warning|note): .+ \[SC[0-9]{4}\]$'
    while IFS= read -r line; do
        if [[ ! "$line" =~ $re ]]; then
            printf 'not a gcc-format finding: %s\n' "$line" >&2
            return 1
        fi
        n=$((n + 1))
    done < "$BASELINE"
    (( n > 0 ))
}

@test "ShellCheck reports no code in image-backup more often than the baseline allows" {
    local code n over=0
    local -A allowed=() found=()
    command -v shellcheck > /dev/null || skip "shellcheck is not on PATH"
    run_shellcheck -x -f gcc image-backup
    # 0 means clean and 1 means findings; anything higher is a usage or I/O error.
    [ "$status" -le 1 ]
    while read -r code n; do allowed[$code]=$n; done < <(shellcheck_code_counts < "$BASELINE")
    while read -r code n; do found[$code]=$n; done < <(shellcheck_code_counts <<< "$output")
    for code in "${!found[@]}"; do
        if (( ${found[$code]} > ${allowed[$code]:-0} )); then
            printf '%s: %d findings, the baseline allows %d\n' \
                "$code" "${found[$code]}" "${allowed[$code]:-0}" >&2
            over=1
        fi
    done
    (( over == 0 ))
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
