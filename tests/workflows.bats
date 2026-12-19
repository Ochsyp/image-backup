#!/usr/bin/env bats
# -------------------------------------------------------
# Workflow rule tests
#
# Reads the GitHub Actions workflows as text, line by line. Holds every workflow to pinned
# actions, unpersisted credentials, no pull_request_target and no expressions in run scripts,
# and release.yml to its triggers, jobs, checks and permissions, drafts only, the token only
# in the env of steps that run gh, and timeouts. Also checks that the system stage is on, that --privileged appears only
# in ci/system, and that Dependabot has a monthly entry for the Debian image.
# -------------------------------------------------------

load helpers

WORKFLOWS="$REPO_DIR/.github/workflows"
RELEASE_YML="$WORKFLOWS/release.yml"
# A job key under jobs:, two spaces in; group 1 captures the name.
JOB_KEY_RE='^  ([A-Za-z0-9_-]+):[[:space:]]*$'

# Print the lines of the top-level block KEY of FILE, without the key line: from "KEY:" at
# the start of a line up to the next line that starts with neither a blank nor a #.
top_block() {
    local file="$1" key="$2" line in=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^[^[:space:]#] ]]; then
            in=0
            if [[ "$line" == "$key:"* ]]; then
                in=1
                continue
            fi
        fi
        if (( in )); then printf '%s\n' "$line"; fi
    done < "$file"
}

# Print the two-space keys of the top-level block KEY of FILE, in order: the jobs under
# jobs:, the triggers under on:.
block_keys() {
    local line
    while IFS= read -r line; do
        if [[ "$line" =~ $JOB_KEY_RE ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; fi
    done < <(top_block "$1" "$2")
}

# Print the names of the jobs of release.yml in order.
job_names() {
    block_keys "$RELEASE_YML" jobs
}

# Print the lines of job $2 of workflow $1, from the line after its key up to the next job key.
job_block_of() {
    local line in=0
    while IFS= read -r line; do
        if [[ "$line" =~ $JOB_KEY_RE ]]; then
            in=0
            [[ "${BASH_REMATCH[1]}" != "$2" ]] || in=1
            continue
        fi
        if (( in )); then printf '%s\n' "$line"; fi
    done < <(top_block "$1" jobs)
}

# Print the lines of job $1 of release.yml.
job_block() {
    job_block_of "$RELEASE_YML" "$1"
}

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

# Set PARENT to the index in LINES of the parent of line $1: the nearest line above it that
# is neither blank nor a comment and is indented less; -1 when there is none.
find_parent() {
    local i="$1" indent j
    [[ "${LINES[i]}" =~ ^(\ *) ]]
    indent=${#BASH_REMATCH[1]}
    for (( j = i - 1; j >= 0; j-- )); do
        [[ "${LINES[j]}" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "${LINES[j]}" =~ ^(\ *) ]]
        if (( ${#BASH_REMATCH[1]} < indent )); then
            PARENT=$j
            return
        fi
    done
    PARENT=-1
}

# Succeed if the step whose "- " line is LINES[$1] runs gh or tools/release-gate, which runs
# gh. The step ends at the next line, neither blank nor a comment, indented no deeper than its
# dash; comment lines never count as a call.
step_runs_gh() {
    local j="$1" dash k
    [[ "${LINES[j]}" =~ ^(\ *)- ]]
    dash=${#BASH_REMATCH[1]}
    for (( k = j; k < ${#LINES[@]}; k++ )); do
        [[ "${LINES[k]}" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "${LINES[k]}" =~ ^(\ *) ]]
        (( k == j || ${#BASH_REMATCH[1]} > dash )) || return 1
        [[ "${LINES[k]}" =~ (^|[^[:alnum:]_./-])(gh|tools/release-gate)\  ]] && return 0
    done
    return 1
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

# Fail, printing the lines, if FILE holds the fixed string $1. A bare "! grep" cannot fail a
# test, because errexit ignores a negated command.
refute_text() {
    if grep -nF -- "$1" "$2" >&2; then
        printf 'unexpected %s in %s\n' "$1" "${2##*/}" >&2
        return 1
    fi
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

@test "release.yml has the jobs verify, tests, draft, audit and rehearsal, each on its own event" {
    local job want
    assert_text_equal "$(job_names)" $'verify\ntests\ndraft\naudit\nrehearsal'
    for job in verify tests draft audit rehearsal; do
        case "$job" in
            audit) want=release ;;
            rehearsal) want=workflow_dispatch ;;
            *) want=push ;;
        esac
        if ! job_block "$job" | grep -qx "    if: github.event_name == '$want'"; then
            printf 'job %s does not run on %s alone\n' "$job" "$want" >&2
            return 1
        fi
    done
}

@test "release.yml grants the token nothing at the top, and every job sets its own permissions" {
    local job
    [ "$(grep -c '^permissions:' "$RELEASE_YML")" -eq 1 ]
    grep -qx 'permissions: {}' "$RELEASE_YML"
    for job in $(job_names); do
        if ! job_block "$job" | grep -qx '    permissions:'; then
            printf 'job %s sets no permissions of its own\n' "$job" >&2
            return 1
        fi
    done
}

@test "Only the draft and rehearsal jobs of release.yml get contents: write, and no job more" {
    local job
    for job in $(job_names); do
        case "$job" in
            draft|rehearsal) job_block "$job" | grep -qx '      contents: write' ;;
            *)
                if job_block "$job" | grep -q 'write'; then
                    printf 'job %s asks for write access\n' "$job" >&2
                    return 1
                fi ;;
        esac
    done
    [ "$(grep -c ': write' "$RELEASE_YML")" -eq 2 ]
    refute_text write-all "$RELEASE_YML"
}

@test "release.yml runs on a pushed v* tag, a published release and a manual run, and nothing else" {
    assert_text_equal "$(block_keys "$RELEASE_YML" on)" $'push\nrelease\nworkflow_dispatch'
    assert_text_equal "$(top_block "$RELEASE_YML" on)" "  push:
    tags: ['v*']
  release:
    types: [published]
  workflow_dispatch:"
}

@test "No workflow runs on pull_request_target" {
    run grep -rn 'pull_request_target' "$WORKFLOWS"
    [ "$status" -eq 1 ]
}

@test "Every action in every workflow is pinned to a full commit SHA with a version comment" {
    local file
    [ "$(grep -c 'uses:' "$RELEASE_YML")" -ge 4 ]
    for file in "$WORKFLOWS"/*.yml; do
        run unpinned_uses "$file"
        [ "$status" -eq 0 ]
        assert_text_equal "$output" ""
    done
}

@test "Every checkout in every workflow sets persist-credentials: false" {
    local file
    [ "$(grep -c 'actions/checkout@' "$RELEASE_YML")" -eq 4 ]
    for file in "$WORKFLOWS"/*.yml; do
        run checkouts_persisting_credentials "$file"
        [ "$status" -eq 0 ]
        assert_text_equal "$output" ""
    done
}

@test "release.yml creates releases only as drafts, verifies the tag in the draft job and never generates notes" {
    local line n=0
    while IFS= read -r line; do
        [[ "$line" == *'gh release create'* ]] || continue
        n=$((n + 1))
        if [[ "$line" != *' --draft'* ]]; then
            printf 'gh release create without --draft: %s\n' "$line" >&2
            return 1
        fi
    done < "$RELEASE_YML"
    [ "$n" -eq 3 ]
    job_block draft | grep 'gh release create' | grep -q -- ' --verify-tag'
    job_block rehearsal | grep -q 'gh release delete "$NAME" --yes$'
    refute_text --generate-notes "$RELEASE_YML"
    refute_text --cleanup-tag "$RELEASE_YML"
}

# GitHub's release list can trail the write, so one read right after the rehearsal's draft is
# not enough; the reads stay bounded, so a list that never shows the draft still fails the run.
@test "The rehearsal of release.yml reads the release list up to ten times, 3 s apart, before calling its draft missing" {
    job_block rehearsal | grep -qxF '          for _ in 1 2 3 4 5 6 7 8 9 10; do'
    job_block rehearsal | grep -qxF '            listed="$(releases)" || listed=""'
    job_block rehearsal | grep -qxF '            [[ -n "$listed" ]] && break'
    job_block rehearsal | grep -qxF '            sleep 3'
    job_block rehearsal | grep -qF 'does not show the draft $NAME after 30 seconds'
}

# Only the maintainer publishes a draft, and a published release keeps its assets: none.
@test "No step of release.yml publishes, edits or uploads to a release, or calls the API with another method" {
    local text
    for text in 'release edit' 'release upload' 'draft=false' '--method' '-X'; do
        refute_text "$text" "$RELEASE_YML"
    done
}

@test "The verify and audit jobs of release.yml run release-gate and release-meta check --release" {
    job_block verify | grep -qxF '        run: tools/release-gate tag "$TAG" >> "$GITHUB_OUTPUT"'
    job_block verify | grep -qxF "        run: git tag --list 'v*' | tools/release-meta check --release \"\$TAG\""
    job_block audit | grep -qxF '          if ! tools/release-gate published "$TAG"; then'
    job_block audit | grep -qF "| tools/release-meta check --release \"\$TAG\"; then"
}

@test "The draft job refuses an existing release, then a moved tag, before it creates the draft" {
    local block
    block="$(job_block draft)"
    [[ "$block" == *'select(.tag_name == env.TAG)'*'"$object" != "$TAG_OBJECT"'*'gh release create "$TAG"'* ]]
}

@test "The draft job of release.yml needs verify and tests and never runs twice at once" {
    local block
    block="$(job_block draft)"
    [[ "$block" == *$'\n    needs: [verify, tests]\n'* ]]
    [[ "$block" == *$'\n    concurrency:\n      group: release-draft\n      cancel-in-progress: false\n'* ]]
    job_block tests | grep -qx '      - run: .github/standard/bin/run-stage test'
}

# gh also reads GITHUB_TOKEN, so the token may appear nowhere but on these lines.
@test "release.yml sets GH_TOKEN to github.token only in the env of a step that runs gh, and uses no secret" {
    local i n=0 step
    local -a LINES
    mapfile -t LINES < "$RELEASE_YML"
    for i in "${!LINES[@]}"; do
        [[ "${LINES[i]}" == *GH_TOKEN:* ]] || continue
        n=$((n + 1))
        [[ "${LINES[i]}" =~ ^\ +GH_TOKEN:\ \$\{\{\ github\.token\ \}\}$ ]] || {
            printf 'line %d sets GH_TOKEN to something else: %s\n' $((i + 1)) "${LINES[i]}" >&2
            return 1
        }
        find_parent "$i"
        [[ "${LINES[PARENT]-}" =~ ^\ +env:$ ]] || {
            printf 'line %d: GH_TOKEN is not under an indented env: key\n' $((i + 1)) >&2
            return 1
        }
        find_parent "$PARENT"
        [[ "${LINES[PARENT]-}" =~ ^\ +-\  ]] || {
            printf 'line %d: GH_TOKEN is in an env: that belongs to no step\n' $((i + 1)) >&2
            return 1
        }
        step=$PARENT
        find_parent "$PARENT"
        [[ "${LINES[PARENT]-}" =~ ^\ +steps:$ ]] || {
            printf 'line %d: GH_TOKEN is in a list item outside steps:\n' $((i + 1)) >&2
            return 1
        }
        step_runs_gh "$step" || {
            printf 'line %d: GH_TOKEN is set for a step that runs neither gh nor tools/release-gate\n' \
                $((i + 1)) >&2
            return 1
        }
    done
    (( n >= 5 ))
    [ "$(grep -c 'github\.token' "$RELEASE_YML")" -eq "$n" ]
    refute_text GITHUB_TOKEN "$RELEASE_YML"
    refute_text secrets "$RELEASE_YML"
}

@test "Every job of release.yml has a timeout" {
    local job block
    for job in $(job_names); do
        block="$(job_block "$job")"
        if ! grep -qE '^    timeout-minutes: [0-9]+$' <<< "$block"; then
            printf 'job %s has no timeout-minutes\n' "$job" >&2
            return 1
        fi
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

@test "release.yml runs bash steps by default" {
    assert_text_equal "$(top_block "$RELEASE_YML" defaults)" "  run:
    shell: bash"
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
