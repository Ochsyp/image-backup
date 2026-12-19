#!/usr/bin/env bats
# -------------------------------------------------------
# Workflow rule tests
#
# Reads the GitHub Actions workflows as text, line by line. Holds every workflow to pinned
# actions, unpersisted credentials, no pull_request_target and no expressions in run scripts.
# release.yml is the standard's copy, which standard-check holds to the MANIFEST. Also checks
# that the system stage is on, that --privileged appears only in ci/system, and that Dependabot
# has a monthly entry for the Debian image.
# -------------------------------------------------------

load helpers

WORKFLOWS="$REPO_DIR/.github/workflows"

# Print the lines of the Dependabot entry for ecosystem $1: from its "- package-ecosystem:" line
# up to the next entry or the end of the file.
dependabot_entry() {
    local line in=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^\ \ -\ package-ecosystem:\ (.*)$ ]]; then
            in=0
            [[ "${BASH_REMATCH[1]}" != "$1" ]] || in=1
        fi
        if (( in )); then printf '%s\n' "$line"; fi
    done < "$REPO_DIR/.github/dependabot.yml"
}

# Print each step of FILE that uses actions/checkout without persist-credentials: false, as
# FILE:LINE of the step's "- " line. A step runs from that line to the next line, neither
# blank nor a comment, that is indented no deeper than its dash.
checkouts_persisting_credentials() {
    local file="$1" i j k dash found
    local -a LINES
    mapfile -t LINES < "$file"
    for i in "${!LINES[@]}"; do
        [[ "${LINES[i]}" =~ ^[[:space:]-]*uses:[[:space:]]*actions/checkout@ ]] || continue
        for (( j = i; j > 0; j-- )); do
            [[ "${LINES[j]}" =~ ^\ *-\  ]] && break
        done
        [[ "${LINES[j]}" =~ ^(\ *)- ]]
        dash=${#BASH_REMATCH[1]}
        found=0
        for (( k = j + 1; k < ${#LINES[@]}; k++ )); do
            [[ "${LINES[k]}" =~ ^[[:space:]]*(#|$) ]] && continue
            [[ "${LINES[k]}" =~ ^(\ *) ]]
            (( ${#BASH_REMATCH[1]} > dash )) || break
            [[ "${LINES[k]}" =~ ^\ *persist-credentials:\ false$ ]] && found=1
        done
        (( found )) || printf '%s:%d\n' "${file##*/}" $((j + 1))
    done
}

# Print each uses: of FILE that is neither a local workflow (./) nor an action pinned to a
# full commit SHA with a version comment, as FILE:LINE: VALUE.
unpinned_uses() {
    local file="$1" line n=0
    local pinned='^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]+(\.[0-9]+)*$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        [[ "$line" =~ ^[[:space:]-]*uses:[[:space:]]*(.*)$ ]] || continue
        [[ "${BASH_REMATCH[1]}" == ./* || "${BASH_REMATCH[1]}" =~ $pinned ]] && continue
        printf '%s:%d: %s\n' "${file##*/}" "$n" "${BASH_REMATCH[1]}"
    done < "$file"
}

# Print each line of a run: script in FILE that holds "${{", as FILE:LINE: TEXT. A script runs
# from a run: key with a value on its line to the next line, other than a blank one, indented
# no deeper than that key. Actions expands an expression there before the shell parses it.
expressions_in_run() {
    local file="$1" line n=0 key=-1
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        if (( key >= 0 )) && [[ "$line" =~ ^(\ *)[^[:space:]] ]] && (( ${#BASH_REMATCH[1]} <= key )); then
            key=-1
        fi
        if [[ "$line" =~ ^(\ *)(-\ +)?run:[[:space:]]*[^[:space:]] ]]; then
            key=$(( ${#BASH_REMATCH[1]} + ${#BASH_REMATCH[2]} ))
        fi
        if (( key >= 0 )) && [[ "$line" == *'${{'* ]]; then
            printf '%s:%d: %s\n' "${file##*/}" "$n" "$line"
        fi
    done < "$file"
}

@test "No workflow runs on pull_request_target" {
    run grep -rn 'pull_request_target' "$WORKFLOWS"
    [ "$status" -eq 1 ]
}

@test "Every action in every workflow is pinned to a full commit SHA with a version comment" {
    local file
    [ "$(cat "$WORKFLOWS"/*.yml | grep -c 'uses:')" -ge 4 ]
    for file in "$WORKFLOWS"/*.yml; do
        run unpinned_uses "$file"
        [ "$status" -eq 0 ]
        assert_text_equal "$output" ""
    done
}

@test "Every checkout in every workflow sets persist-credentials: false" {
    local file
    [ "$(cat "$WORKFLOWS"/*.yml | grep -c 'actions/checkout@')" -ge 4 ]
    for file in "$WORKFLOWS"/*.yml; do
        run checkouts_persisting_credentials "$file"
        [ "$status" -eq 0 ]
        assert_text_equal "$output" ""
    done
}

@test "No run: script in any workflow holds an Actions expression" {
    local file
    for file in "$WORKFLOWS"/*.yml; do
        run expressions_in_run "$file"
        [ "$status" -eq 0 ]
        assert_text_equal "$output" ""
    done
}

@test "The standard's config turns on the test and system stages" {
    grep -qx 'CI_STAGES=test system' "$REPO_DIR/.github/standard.conf"
}

@test "The privileged flag appears only in ci/system, on the integration, whole-run and nights lines" {
    local files
    files="$(cd "$REPO_DIR" && grep -rlF -- '--privileged' .github/workflows .github/dependabot.yml ci)"
    assert_text_equal "$files" "ci/system"
    assert_text_equal "$(grep -F -- '--privileged' "$REPO_DIR/ci/system")" \
"    run_suite \"\$image\" integration --privileged || failed=1
    run_suite \"\$image\" wholerun --privileged || failed=1
    run_suite \"\$image\" nights --privileged || failed=1"
}

@test "Dependabot checks the Debian image in ci/bookworm monthly, grouped, without a cooldown" {
    assert_text_equal "$(dependabot_entry docker)" "  - package-ecosystem: docker
    directory: /ci/bookworm
    schedule:
      interval: monthly
    commit-message:
      prefix: ci
    groups:
      docker:
        patterns: [\"*\"]"
}
