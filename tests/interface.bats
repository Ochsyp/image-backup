#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup interface tests
#
# Holds the script to the parts of the stable interface in docs/logging.md a test can see: -h
# and --version answer without root, the lock, the log or any other command, the
# script sources no other file, and it holds one VERSION line in the form that
# the standard's VERSION_COPY check and release-prepare match.
# -------------------------------------------------------

load helpers

# The VERSION line that VERSION_COPY in .github/standard.conf names; group 1 captures the version.
VERSION_LINE_RE='^VERSION="((0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8}))"$'

# Stubs for every external command, id answering for a user other than root, and the
# IB_* seams, so that any command, log line or lock file the script made would show.
setup() {
    stub_init
    stub_host
    mkdispatch id <<'EOF'
    -u) echo 1000 ;;
EOF
    export_seams
    assert_stubs_win
}

teardown() {
    assert_clean_run
}

# Print the version from image-backup's VERSION line. Fails, naming the lines, unless
# exactly one line starts with VERSION= and it has the form VERSION_COPY names.
script_version() {
    local -a found
    mapfile -t found < <(grep '^VERSION=' "$REPO_DIR/image-backup")
    if (( ${#found[@]} != 1 )) || [[ ! "${found[0]}" =~ $VERSION_LINE_RE ]]; then
        printf 'image-backup holds %d VERSION= line(s):\n' "${#found[@]}" >&2
        printf '%s\n' "${found[@]}" >&2
        return 1
    fi
    printf '%s\n' "${BASH_REMATCH[1]}"
}

# Run the script with the arguments given, first with no lock file and then with one
# holding a marker, which the script's open of the lock file would truncate. Fails unless
# both runs exit 0 with nothing on stderr, the first leaves no lock file, the second
# leaves the marker, and neither writes the log or runs a stubbed command. Leaves status,
# output and stderr from the second run.
run_without_side_effects() {
    run_script "$@"
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [ ! -e "$IB_LOCKFILE" ]
    printf 'held\n' > "$IB_LOCKFILE"
    run_script "$@"
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [ "$(< "$IB_LOCKFILE")" = held ]
    [ ! -e "$SCRIPT_LOG" ]
    [ ! -s "$STUB_LOG" ]
}

# Print each line of FILE that runs source or . as a command: at the start of the line;
# after ; & | ( { ` or !; after a ) and a blank, as in a case arm; or after a keyword that
# a command can follow, and a blank. The name may follow a quote, as in eval "source x".
# Comment lines are skipped.
source_commands() {
    local line n=0
    local start='^|[;&|({`!]|\)[[:space:]]'
    local keyword='(^|[[:space:];])(if|elif|then|do|else|while|until|time|builtin|command|eval)[[:space:]]'
    local re="($start|$keyword)[[:space:]]*[\"']?(source|\\.)([[:space:]]|\$)"
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        if [[ "$line" =~ $re ]]; then
            printf '%d: %s\n' "$n" "$line"
        fi
    done < "$1"
}

@test "-h alone prints the usage text and exits 0 for a non-root caller, with no lock, log or command" {
    run_without_side_effects -h
    assert_text_equal "$output" "$(usage_text)"
}

@test "--version alone prints exactly image-backup and the script's VERSION and exits 0 for a non-root caller, with no lock, log or command" {
    local version
    version="$(script_version)"
    run_without_side_effects --version
    [ "$output" = "image-backup $version" ]
    # run drops trailing newlines, so the exact bytes are compared from a file.
    PATH="$STUB_BIN:$PATH" bash "$SCRIPT" --version > "$BATS_TEST_TMPDIR/version.out"
    printf 'image-backup %s\n' "$version" | cmp - "$BATS_TEST_TMPDIR/version.out"
}

# The samples prove that the scan reports each form it looks for, and no lookalike, before
# it clears the script.
@test "image-backup runs no source or . command, so it reads no other script at run time" {
    local sample="$BATS_TEST_TMPDIR/sample"
    cat > "$sample" <<'EOF'
  source lib.sh
x && . ./lib.sh
if true; then . lib.sh; fi
if true;then . lib.sh; fi
if source lib.sh; then :; fi
elif . lib.sh; then :
while . lib.sh; do :; done
until . lib.sh; do :; done
! source lib.sh
builtin source lib.sh
command . lib.sh
time source lib.sh
eval "source lib.sh"
x=$(. lib.sh)
x=`source lib.sh`
{ . lib.sh; }
    -x) . lib.sh ;;
EOF
    run source_commands "$sample"
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "$(grep -n '' "$sample" | sed 's/:/: /')"
    cat > "$sample" <<'EOF'
# source lib.sh
BOOTSRC=/boot
x=./lib.sh
[[ -f ./lib.sh ]]
find . -name x
command -v source
resource lib.sh
echo "Stopped (see the log). Next"
EOF
    run source_commands "$sample"
    [ "$status" -eq 0 ]
    assert_text_equal "$output" ""
    run source_commands "$REPO_DIR/image-backup"
    [ "$status" -eq 0 ]
    assert_text_equal "$output" ""
}

@test "image-backup holds exactly one line starting with VERSION=, in the X.Y.Z form VERSION_COPY names" {
    run --separate-stderr script_version
    [ "$status" -eq 0 ]
    [ -n "$output" ]
}
