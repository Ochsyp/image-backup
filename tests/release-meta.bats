#!/usr/bin/env bats
# -------------------------------------------------------
# release-meta tests
#
# Runs tools/release-meta check, with and without --release, and notes on the repository
# itself and on a one-line image-backup and a synthetic CHANGELOG.md in the test's temp
# directory, with release tags on stdin, and holds it to its output, one stderr line per
# problem and its exit status.
# -------------------------------------------------------

load helpers

RELEASE_META="$REPO_DIR/tools/release-meta"
# The repository URL of the synthetic changelogs, a placeholder.
BASE=https://github.com/example/image-backup

# The repository test reads this repository's tags, never those of one that a GIT_DIR in the
# environment names.
setup_file() {
    clear_git_repo_env
}

# A fresh synthetic repository for each test. GITHUB_ACTIONS and RELEASE_META_TODAY are
# cleared because CI sets the first for every step and either would change the output.
setup() {
    FAKE="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$FAKE"
    unset GITHUB_ACTIONS RELEASE_META_TODAY
}

# Write the synthetic image-backup as the one line VERSION="$1".
write_version() {
    printf 'VERSION="%s"\n' "$1" > "$FAKE/image-backup"
}

# Write a CHANGELOG.md for the first release, 1.0.0 dated $1 (2000-01-01 by default), with
# the links it needs. The ## [1.0.0] heading is line 5.
changelog_first_release() {
    cat > "$FAKE/CHANGELOG.md" <<EOF
# Changelog

## [Unreleased]

## [1.0.0] - ${1:-2000-01-01}

### Added

- The first release.

[Unreleased]: $BASE/compare/v1.0.0...HEAD
[1.0.0]: $BASE/releases/tag/v1.0.0
EOF
}

# Write a CHANGELOG.md for 1.1.0 dated $1 (2000-01-02 by default) above 1.0.0 dated $2
# (2000-01-01 by default), with compare links. The headings are lines 5 and 11.
changelog_second_release() {
    cat > "$FAKE/CHANGELOG.md" <<EOF
# Changelog

## [Unreleased]

## [1.1.0] - ${1:-2000-01-02}

### Added

- A second feature.

## [1.0.0] - ${2:-2000-01-01}

### Added

- The first release.

[Unreleased]: $BASE/compare/v1.1.0...HEAD
[1.1.0]: $BASE/compare/v1.0.0...v1.1.0
[1.0.0]: $BASE/releases/tag/v1.0.0
EOF
}

# Run release-meta check on the synthetic repository through bats `run --separate-stderr`,
# with the arguments on stdin as tags, one per line.
check_fake() {
    run --separate-stderr "$RELEASE_META" check --root "$FAKE" < <(printf '%s\n' "$@")
}

# Run release-meta check --release $1 on the synthetic repository as check_fake does, with
# the other arguments on stdin as tags.
check_release_fake() {
    local tag="$1"
    shift
    run --separate-stderr "$RELEASE_META" check --release "$tag" --root "$FAKE" \
        < <(printf '%s\n' "$@")
}

# Run release-meta notes $1 on the synthetic repository through bats `run --separate-stderr`,
# with nothing on stdin.
notes_fake() {
    run --separate-stderr "$RELEASE_META" notes "$1" --root "$FAKE" < /dev/null
}

# Fail unless the run exited 0 with nothing on stderr and printed exactly $1.
assert_notes() {
    if [[ "$status" -ne 0 || -n "$stderr" ]]; then
        printf 'exit status %s, stderr:\n%s\n' "$status" "$stderr" >&2
        return 1
    fi
    assert_text_equal "$output" "$1"
}

# Fail unless the run exited 0 with nothing on stderr and printed exactly the lines
# version=$1, latest=$2 and state=$3.
assert_state() {
    if [[ "$status" -ne 0 || -n "$stderr" ]]; then
        printf 'exit status %s, stderr:\n%s\n' "$status" "$stderr" >&2
        return 1
    fi
    assert_text_equal "$output" "version=$1"$'\n'"latest=$2"$'\n'"state=$3"
}

# Fail unless the run exited 1 with nothing on stdout and one stderr line that reads
# exactly "release-meta: " and $1.
assert_problem() {
    local line
    if [[ "$status" -eq 1 && -z "$output" ]]; then
        for line in "${stderr_lines[@]}"; do
            [[ "$line" == "release-meta: $1" ]] && return 0
        done
    fi
    printf 'exit status %s, stdout %s; no stderr line: release-meta: %s\nstderr:\n%s\n' \
        "$status" "$output" "$1" "$stderr" >&2
    return 1
}

# Run release-meta with the arguments after MESSAGE and fail unless it exits 64 with
# nothing on stdout, "release-meta: MESSAGE" as its first stderr line and the usage after it.
expect_usage_error() {
    local message="$1"
    shift
    run --separate-stderr "$RELEASE_META" "$@" < /dev/null
    if [[ "$status" -ne 64 || -n "$output" || "${stderr_lines[0]-}" != "release-meta: $message" \
        || "${stderr_lines[1]-}" != "Usage: "*" check [--release vX.Y.Z] [--root DIR]" ]]; then
        printf 'release-meta %s: exit status %s, stderr:\n%s\n' "$*" "$status" "$stderr" >&2
        return 1
    fi
}

# The repository itself, fed its own tags as CI feeds them. Its state changes with each
# release, so only the version line is held, to image-backup's VERSION.
@test "The repository itself, with its own tags on stdin, exits 0 and reports image-backup's VERSION" {
    local version
    version="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$REPO_DIR/image-backup")"
    run --separate-stderr "$RELEASE_META" check --root "$REPO_DIR" \
        < <(cd "$REPO_DIR" && git tag --list 'v*')
    if [[ "$status" -ne 0 || -n "$stderr" ]]; then
        printf 'exit status %s, stderr:\n%s\n' "$status" "$stderr" >&2
        return 1
    fi
    [ -n "$version" ]
    [ "${#lines[@]}" -eq 3 ]
    [ "${lines[0]}" = "version=$version" ]
}

@test "Without --root it checks the repository that holds it, from any directory" {
    mkdir -p "$FAKE/tools" "$BATS_TEST_TMPDIR/elsewhere"
    cp "$RELEASE_META" "$FAKE/tools/release-meta"
    write_version 1.0.0
    changelog_first_release
    cd "$BATS_TEST_TMPDIR/elsewhere"
    run --separate-stderr "$FAKE/tools/release-meta" check < /dev/null
    assert_state 1.0.0 '' pending
    cd "$FAKE/tools"
    run --separate-stderr ./release-meta check < /dev/null
    assert_state 1.0.0 '' pending
}

@test "A first release 1.0.0 with its section and a releases/tag link is pending until tagged" {
    write_version 1.0.0
    changelog_first_release
    check_fake
    assert_state 1.0.0 '' pending
}

@test "The first release is released once tag v1.0.0 is on stdin" {
    write_version 1.0.0
    changelog_first_release
    check_fake v1.0.0
    assert_state 1.0.0 v1.0.0 released
}

@test "1.1.0 above the tagged 1.0.0, with compare links, is pending" {
    write_version 1.1.0
    changelog_second_release
    check_fake v1.0.0
    assert_state 1.1.0 v1.0.0 pending
}

@test "Tags that are not vX.Y.Z are ignored" {
    write_version 1.0.0
    changelog_first_release
    check_fake v1.0 v1.0.0-rc.1 other 1.0.0 v01.0.0 'v1.0.0 '
    assert_state 1.0.0 '' pending
}

@test "The latest tag is the highest in SemVer order, so v1.10.0 is above v1.9.0" {
    write_version 1.10.0
    cat > "$FAKE/CHANGELOG.md" <<EOF
# Changelog

## [Unreleased]

## [1.10.0] - 2000-01-02

## [1.9.0] - 2000-01-01

[Unreleased]: $BASE/compare/v1.10.0...HEAD
[1.10.0]: $BASE/compare/v1.9.0...v1.10.0
[1.9.0]: $BASE/releases/tag/v1.9.0
EOF
    check_fake v1.9.0 v1.10.0
    assert_state 1.10.0 v1.10.0 released
}

@test "Link references with other labels are ignored, repeated or not" {
    write_version 1.0.0
    changelog_first_release
    printf '[docs]: %s\n' https://example.com/one https://example.com/two >> "$FAKE/CHANGELOG.md"
    check_fake
    assert_state 1.0.0 '' pending
}

@test "A VERSION bumped without its section exits 1 naming the section it needs" {
    write_version 1.1.0
    changelog_first_release
    check_fake v1.0.0
    assert_problem "VERSION is 1.1.0, so CHANGELOG.md needs ## [1.1.0] - YYYY-MM-DD as its newest version section"
}

@test "A version section without a tag that is not the pending VERSION exits 1" {
    write_version 1.1.0
    changelog_second_release
    check_fake
    assert_problem "CHANGELOG.md:11: [1.0.0] has no tag v1.0.0; only the pending VERSION may lack one"
}

@test "A tag without a version section exits 1" {
    write_version 1.1.0
    changelog_second_release
    check_fake v1.0.0 v0.9.0
    assert_problem "tag v0.9.0 has no ## [0.9.0] section in CHANGELOG.md"
}

@test "A date after the day after today in UTC exits 1, and the day after today passes" {
    export RELEASE_META_TODAY=2000-01-01
    write_version 1.0.0
    changelog_first_release 2000-01-02
    check_fake
    assert_state 1.0.0 '' pending
    changelog_first_release 2000-01-03
    check_fake
    assert_problem "CHANGELOG.md:5: [1.0.0] is dated 2000-01-03, after 2000-01-02, the day after today (UTC)"
}

@test "A RELEASE_META_TODAY that is not a calendar date exits 1" {
    export RELEASE_META_TODAY=2000-02-30
    write_version 1.0.0
    changelog_first_release
    check_fake
    assert_problem "RELEASE_META_TODAY is not a calendar date: 2000-02-30"
}

@test "A date that is not on the calendar exits 1" {
    write_version 1.0.0
    changelog_first_release 2000-02-30
    check_fake
    assert_problem "CHANGELOG.md:5: [1.0.0] has date 2000-02-30, which is not a calendar date"
}

@test "Versions that do not descend from top to bottom exit 1" {
    write_version 1.1.0
    cat > "$FAKE/CHANGELOG.md" <<EOF
# Changelog

## [Unreleased]

## [1.0.0] - 2000-01-01

## [1.1.0] - 2000-01-01

[Unreleased]: $BASE/compare/v1.0.0...HEAD
[1.0.0]: $BASE/compare/v1.1.0...v1.0.0
[1.1.0]: $BASE/releases/tag/v1.1.0
EOF
    check_fake v1.0.0
    assert_problem "CHANGELOG.md:7: [1.1.0] is not lower than [1.0.0] above it; versions must descend from top to bottom"
}

@test "Dates that increase from top to bottom exit 1" {
    write_version 1.1.0
    changelog_second_release 2000-01-01 2000-01-02
    check_fake v1.0.0
    assert_problem "CHANGELOG.md:11: [1.0.0] is dated 2000-01-02, after [1.1.0] above it, dated 2000-01-01; dates must not increase from top to bottom"
}

@test "A wrong link reference for a version or for [Unreleased] exits 1 naming the URL it expects" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-01-01' '' \
        "[Unreleased]: $BASE/compare/v1.0.0...HEAD" "[1.0.0]: $BASE/compare/v0.9.0...v1.0.0" \
        > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:8: [1.0.0] links to $BASE/compare/v0.9.0...v1.0.0; expected $BASE/releases/tag/v1.0.0"
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-01-01' '' \
        "[Unreleased]: $BASE/commits/main" "[1.0.0]: $BASE/releases/tag/v1.0.0" > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:7: [Unreleased] links to $BASE/commits/main; expected $BASE/compare/v1.0.0...HEAD"
}

@test "A missing link reference exits 1 naming the reference it needs" {
    write_version 1.0.0
    cat > "$FAKE/CHANGELOG.md" <<EOF
# Changelog

## [Unreleased]

## [1.0.0] - 2000-01-01

[Unreleased]: $BASE/compare/v1.0.0...HEAD
EOF
    check_fake
    assert_problem "CHANGELOG.md has no link reference [1.0.0]: $BASE/releases/tag/v1.0.0"
}

@test "Without an [Unreleased] link reference each missing reference is still reported" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-01-01' > "$FAKE/CHANGELOG.md"
    check_fake
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" "release-meta: CHANGELOG.md has no link reference [Unreleased]
release-meta: CHANGELOG.md has no link reference [1.0.0]"
}

@test "An [Unreleased] URL with neither ending, or a compare URL before the first section, exits 1" {
    write_version 0.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' "[Unreleased]: $BASE/tree/main" \
        > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:5: [Unreleased] links to $BASE/tree/main, which ends in neither /commits/main nor /compare/vX.Y.Z...HEAD"
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' "[Unreleased]: $BASE/compare/v0.1.0...HEAD" \
        > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:5: [Unreleased] links to $BASE/compare/v0.1.0...HEAD; expected $BASE/commits/main"
}

@test "A second link reference for a version or for [Unreleased] exits 1" {
    write_version 1.0.0
    changelog_first_release
    printf '[1.0.0]: %s\n' "$BASE/releases/tag/v1.0.0" >> "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:13: a second link reference for [1.0.0]"
    changelog_first_release
    printf '[Unreleased]: %s\n' "$BASE/compare/v1.0.0...HEAD" >> "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:13: a second link reference for [Unreleased]"
}

@test "A VERSION below the latest tag exits 1" {
    write_version 1.0.0
    changelog_second_release
    check_fake v1.0.0 v1.1.0
    assert_problem "VERSION 1.0.0 in image-backup is lower than the latest tag v1.1.0"
}

@test "Two VERSION lines exit 1" {
    printf 'VERSION="1.0.0"\nVERSION="1.0.0"\n' > "$FAKE/image-backup"
    changelog_first_release
    check_fake
    assert_problem 'image-backup:2: another VERSION="X.Y.Z" line; exactly one is allowed'
}

@test "No VERSION line exits 1" {
    printf '#!/bin/bash\n' > "$FAKE/image-backup"
    changelog_first_release
    check_fake
    assert_problem 'image-backup has no VERSION="X.Y.Z" line'
}

# Only the newest section can be the pending VERSION, whatever VERSION is.
@test "Without a VERSION line an untagged section below the newest is still reported" {
    printf '#!/bin/bash\n' > "$FAKE/image-backup"
    changelog_second_release
    check_fake
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" 'release-meta: image-backup has no VERSION="X.Y.Z" line
release-meta: CHANGELOG.md:11: [1.0.0] has no tag v1.0.0; only the pending VERSION may lack one'
}

@test "A root without image-backup or CHANGELOG.md exits 1 naming both" {
    check_fake
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" "release-meta: cannot read $FAKE/image-backup
release-meta: cannot read $FAKE/CHANGELOG.md"
}

@test "A VERSION line with a trailing comment exits 1" {
    printf 'VERSION="1.0.0" # the first release\n' > "$FAKE/image-backup"
    changelog_first_release
    check_fake
    assert_problem 'image-backup:1: not exactly VERSION="X.Y.Z": VERSION="1.0.0" # the first release'
}

@test "A VERSION line that ends in CRLF exits 1, the carriage return shown as a backslash and r" {
    printf 'VERSION="1.0.0"\r\n' > "$FAKE/image-backup"
    changelog_first_release
    check_fake
    assert_problem 'image-backup:1: not exactly VERSION="X.Y.Z": VERSION="1.0.0"\r'
}

@test "A VERSION line with a v prefix, a suffix, a leading zero or two parts exits 1" {
    local value
    changelog_first_release
    for value in v1.0.0 1.0.0-rc.1 01.0.0 1.0; do
        write_version "$value"
        check_fake
        assert_problem "image-backup:1: not exactly VERSION=\"X.Y.Z\": VERSION=\"$value\""
    done
}

@test "A heading that is neither ## [Unreleased] nor a version section exits 1" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## 1.0.0' '' \
        "[Unreleased]: $BASE/commits/main" > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:5: a heading other than ## [Unreleased] or ## [X.Y.Z] - YYYY-MM-DD: ## 1.0.0"
}

@test "A CHANGELOG.md without ## [Unreleased] exits 1" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [1.0.0] - 2000-01-01' '' \
        "[Unreleased]: $BASE/compare/v1.0.0...HEAD" "[1.0.0]: $BASE/releases/tag/v1.0.0" \
        > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md has no ## [Unreleased] heading"
}

@test "## [Unreleased] below a version section, or a second one, exits 1" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [1.0.0] - 2000-01-01' '' '## [Unreleased]' '' \
        "[Unreleased]: $BASE/compare/v1.0.0...HEAD" "[1.0.0]: $BASE/releases/tag/v1.0.0" \
        > "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:5: ## [Unreleased] comes after the version section on line 3; it must come before every version section"
    changelog_first_release
    printf '## [Unreleased]\n' >> "$FAKE/CHANGELOG.md"
    check_fake
    assert_problem "CHANGELOG.md:13: a second ## [Unreleased] heading; exactly one is allowed"
}

@test "Under GITHUB_ACTIONS=true each problem line starts with ::error::" {
    printf '#!/bin/bash\n' > "$FAKE/image-backup"
    changelog_first_release
    GITHUB_ACTIONS=true check_fake
    [ "$status" -eq 1 ]
    assert_text_equal "$stderr" '::error::release-meta: image-backup has no VERSION="X.Y.Z" line'
}

@test "Several problems are all reported, one stderr line each, in the order found" {
    printf 'VERSION="1.0.0" # the first release\n' > "$FAKE/image-backup"
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-02-30' '' \
        "[Unreleased]: $BASE/compare/v1.0.0...HEAD" "[1.0.0]: $BASE/releases/tag/v1.0" \
        > "$FAKE/CHANGELOG.md"
    check_fake v0.9.0
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" "release-meta: image-backup:1: not exactly VERSION=\"X.Y.Z\": VERSION=\"1.0.0\" # the first release
release-meta: image-backup has no VERSION=\"X.Y.Z\" line
release-meta: CHANGELOG.md:5: [1.0.0] has date 2000-02-30, which is not a calendar date
release-meta: CHANGELOG.md:8: [1.0.0] links to $BASE/releases/tag/v1.0; expected $BASE/releases/tag/v1.0.0
release-meta: tag v0.9.0 has no ## [0.9.0] section in CHANGELOG.md"
}

@test "check --release vX.Y.Z passes for the tagged release with an empty [Unreleased]" {
    write_version 1.1.0
    changelog_second_release
    check_release_fake v1.1.0 v1.0.0 v1.1.0
    assert_state 1.1.0 v1.1.0 released
}

@test "check --release counts lines of blanks and spaces under [Unreleased] as empty" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '   ' '' '## [1.0.0] - 2000-01-01' '' \
        '- The first release.' '' "[Unreleased]: $BASE/compare/v1.0.0...HEAD" \
        "[1.0.0]: $BASE/releases/tag/v1.0.0" > "$FAKE/CHANGELOG.md"
    check_release_fake v1.0.0 v1.0.0
    assert_state 1.0.0 v1.0.0 released
}

@test "check --release exits 1 when VERSION is another version" {
    write_version 1.1.0
    changelog_second_release
    check_release_fake v1.0.0 v1.0.0
    assert_problem 'VERSION is 1.1.0 in image-backup; release v1.0.0 needs VERSION="1.0.0"'
}

@test "check --release exits 1 when its tag is not on stdin, so the release is still pending" {
    write_version 1.0.0
    changelog_first_release
    check_release_fake v1.0.0
    assert_problem "tag v1.0.0 is not among the tags read on stdin"
}

@test "check --release exits 1 naming the first entry left under [Unreleased]" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '### Fixed' '' '- A late fix.' '' \
        '## [1.0.0] - 2000-01-01' '' '- The first release.' '' \
        "[Unreleased]: $BASE/compare/v1.0.0...HEAD" "[1.0.0]: $BASE/releases/tag/v1.0.0" \
        > "$FAKE/CHANGELOG.md"
    check_release_fake v1.0.0 v1.0.0
    assert_problem "CHANGELOG.md:5: [Unreleased] is not empty; release v1.0.0 moves every entry under ## [1.0.0]"
}

# Without --release, entries under [Unreleased] are the normal state between releases.
@test "check without --release accepts entries under [Unreleased]" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '- Work in progress.' '' \
        '## [1.0.0] - 2000-01-01' '' "[Unreleased]: $BASE/compare/v1.0.0...HEAD" \
        "[1.0.0]: $BASE/releases/tag/v1.0.0" > "$FAKE/CHANGELOG.md"
    check_fake v1.0.0
    assert_state 1.0.0 v1.0.0 released
}

@test "notes X.Y.Z prints the section up to the next section, without the blank lines around it" {
    changelog_second_release
    notes_fake 1.1.0
    assert_notes $'### Added\n\n- A second feature.'
}

@test "notes X.Y.Z of the last section stops at the first link reference" {
    changelog_second_release
    notes_fake 1.0.0
    assert_notes $'### Added\n\n- The first release.'
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-01-01' '' \
        '- See the docs.' '[docs]: https://example.com/docs' '- Not part of the notes.' \
        > "$FAKE/CHANGELOG.md"
    notes_fake 1.0.0
    assert_notes '- See the docs.'
}

# The draft job runs it on a checkout of the tag, where nothing else is checked.
@test "notes reads no tags from stdin and needs no image-backup" {
    changelog_first_release
    open_y_stdin
    run --separate-stderr "$RELEASE_META" notes 1.0.0 --root "$FAKE" <&"$STDIN_FD"
    assert_stdin_unread
    assert_notes $'### Added\n\n- The first release.'
}

@test "notes exits 1 for a missing section, an empty section or a missing CHANGELOG.md" {
    notes_fake 1.0.0
    assert_problem "cannot read $FAKE/CHANGELOG.md"
    changelog_second_release
    notes_fake 2.0.0
    assert_problem "CHANGELOG.md has no ## [2.0.0] - YYYY-MM-DD section"
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.1.0] - 2000-01-02' '' '' \
        '## [1.0.0] - 2000-01-01' '' '- The first release.' > "$FAKE/CHANGELOG.md"
    notes_fake 1.1.0
    assert_problem "CHANGELOG.md:5: [1.1.0] has no notes, only blank lines and headings"
}

# A section of headings alone would become release notes that say nothing.
@test "notes and check --release exit 1 for a section that holds only headings" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-01-01' '' '### Added' '' \
        '### Fixed' '' "[Unreleased]: $BASE/compare/v1.0.0...HEAD" \
        "[1.0.0]: $BASE/releases/tag/v1.0.0" > "$FAKE/CHANGELOG.md"
    notes_fake 1.0.0
    assert_problem "CHANGELOG.md:5: [1.0.0] has no notes, only blank lines and headings"
    check_release_fake v1.0.0 v1.0.0
    assert_problem "CHANGELOG.md:5: [1.0.0] has no notes, only blank lines and headings"
    [ "${#stderr_lines[@]}" -eq 1 ]
    check_fake v1.0.0
    assert_state 1.0.0 v1.0.0 released
}

# notes stops at the first link reference, so check allows nothing but more of them after it.
@test "check exits 1 for text after a link reference, naming the first such line once" {
    write_version 1.0.0
    printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '## [1.0.0] - 2000-01-01' '' '### Added' '' \
        '- See [the docs].' '[the docs]: https://example.com/docs' '' '### Fixed' '' '- A fix.' '' \
        "[Unreleased]: $BASE/compare/v1.0.0...HEAD" "[1.0.0]: $BASE/releases/tag/v1.0.0" \
        > "$FAKE/CHANGELOG.md"
    check_fake v1.0.0
    assert_problem "CHANGELOG.md:12: text after the link reference on line 10; link references belong in one block at the end"
    [ "${#stderr_lines[@]}" -eq 1 ]
}

@test "A missing or unknown mode, an unknown option or --root without a value exits 64 with the usage on stderr" {
    expect_usage_error "no mode given"
    expect_usage_error "unknown mode: verify" verify
    expect_usage_error "unknown option: --bogus" check --bogus
    expect_usage_error "option --root requires a directory" check --root
    expect_usage_error "option --root requires a directory" check --root ''
}

@test "A missing or malformed --release tag or notes version, or --release with notes, exits 64 with the usage" {
    expect_usage_error "option --release requires a tag vX.Y.Z" check --release
    expect_usage_error "option --release takes a tag vX.Y.Z, not 1.0.0" check --release 1.0.0
    expect_usage_error "option --release takes a tag vX.Y.Z, not v1.0" check --release v1.0
    expect_usage_error "notes requires a version X.Y.Z" notes
    expect_usage_error "notes takes a version X.Y.Z, not v1.0.0" notes v1.0.0
    expect_usage_error "option --release applies to check only" notes 1.0.0 --release v1.0.0
    expect_usage_error "unknown option: --bogus" notes 1.0.0 --bogus
}
