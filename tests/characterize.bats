#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup characterization tests
#
# Pins what image-backup does today, so later changes alter its
# behaviour only on purpose. Each test runs the real script, or a driver sourcing it,
# against the stubs from helpers.bash, with the IB_* seams keeping its log and mounts
# in the test's temp dir.
# -------------------------------------------------------

load helpers

# Fails a test that hangs, such as an option parse that never shifts, instead of the
# whole suite. Generous, because process start-up under Git Bash is slow and uneven.
export BATS_TEST_TIMEOUT=120

# Stub every external command at the host defaults and point the script's seams into
# the test's temp directory, with IB_BOOTSRC=/boot on every host.
setup() {
    stub_init
    stub_host
    export_seams
    assert_stubs_win
}

# Holds every test to the log line contract, to silence from the stubs, and to no
# command falling through to PATH. bats runs teardown with errexit off, so the checks
# live in one helper whose status is the teardown's own.
teardown() {
    assert_clean_run
}

# Run the script with the argv of the README's nightly example, the image placed in
# the test's temp directory instead of /mnt/backup.
nightly_run() {
    run_script -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
}

# Fail unless the run was a usage error: exit 64, MESSAGE as the log's only line, nothing on
# stdout, which is no terminal, the usage text on stderr, and no command run at all.
assert_usage_error() {
    local message="$1"
    [ "$status" -eq 64 ]
    assert_log ERROR "$message"
    [ "$(script_log_lines)" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" "$(usage_text)"
    assert_text_equal "$(normalized_stub_log)" ""
}

# Point IB_LOCKFILE into a directory that does not exist, so the lock file cannot be opened.
use_unopenable_lockfile() {
    export IB_LOCKFILE="$BATS_TEST_TMPDIR/missing/image-backup.lock"
}

# Run $SCRIPT as run_script does, but with POSIXLY_CORRECT=1 in its environment, so bash
# runs it in POSIX mode, where a failed redirection on a bare `exec` ends the shell.
run_script_posix() {
    run --separate-stderr env POSIXLY_CORRECT=1 PATH="$STUB_BIN:$PATH" \
        TMPDIR="$BATS_TEST_TMPDIR" bash "$SCRIPT" "$@"
}

# The tests that exit before the lock is held run a driver whose cleanup writes a marker
# into the trace, so an EXIT trap set too early, which would run cleanup in a copy that
# lost the lock, breaks their exact traces. So would a renice or ionice run too early.

@test "A help request prints the usage text and exits 0 before any command runs" {
    use_cleanup_marker
    run_script -h
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "$(usage_text)"
    assert_text_equal "$(normalized_stub_log)" ""
    [ ! -e "$SCRIPT_LOG" ]
}

@test "A non-root caller is refused with a logged error before any other command runs" {
    mkdispatch id <<'EOF'
    -u) echo 1000 ;;
EOF
    use_cleanup_marker
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "$SCRIPT must be run as root user"
    [ "$(script_log_lines)" -eq 1 ]
    assert_text_equal "$(normalized_stub_log)" "id -u"
}

@test "A lock held by another copy exits 75 with one error before anything touches a mount, loop or the image" {
    mkdispatch flock <<'EOF'
    '-n 9') exit 1 ;;
EOF
    use_cleanup_marker
    nightly_run
    [ "$status" -eq 75 ]
    assert_log ERROR "image-backup is already running (lock $IB_LOCKFILE held)"
    [ "$(script_log_lines)" -eq 1 ]
    assert_text_equal "$(normalized_stub_log)" $'id -u\nflock -n 9'
    [ -e "$IB_LOCKFILE" ]
}

@test "A lock file that cannot be opened exits 75 with one error before flock runs" {
    use_unopenable_lockfile
    use_cleanup_marker
    nightly_run
    [ "$status" -eq 75 ]
    assert_log ERROR "Cannot open lock file $IB_LOCKFILE"
    [ "$(script_log_lines)" -eq 1 ]
    assert_text_equal "$(normalized_stub_log)" "id -u"
}

@test "A lock file that cannot be opened still exits 75 with one error when bash runs in POSIX mode" {
    use_unopenable_lockfile
    use_cleanup_marker
    run_script_posix -g 10240 "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 75 ]
    assert_log ERROR "Cannot open lock file $IB_LOCKFILE"
    [ "$(script_log_lines)" -eq 1 ]
    assert_text_equal "$(normalized_stub_log)" "id -u"
}

@test "A non-numeric -g value is a usage error: exit 64, one logged error, usage on stderr, no command run" {
    use_cleanup_marker
    run_script -g abc "$BATS_TEST_TMPDIR/pi.img"
    assert_usage_error "Option -g expects a non-negative number of MB, got 'abc'"
}

@test "An unknown option is a usage error: exit 64, one logged error, usage on stderr, no command run" {
    use_cleanup_marker
    run_script --bogus "$BATS_TEST_TMPDIR/pi.img"
    assert_usage_error "Unknown option: --bogus"
}

@test "A command line without an image path is a usage error: exit 64, one logged error, no command run" {
    use_cleanup_marker
    run_script -g 10240
    assert_usage_error "No image file specified"
}

# Each case is the argument list, a '|', then the one ERROR it must log.
@test "--verify with -i, -g, -o or -k is a usage error: exit 64, one logged error, usage on stderr, no command run" {
    local spec message
    local -a argv
    use_cleanup_marker
    while IFS='|' read -r spec message; do
        read -r -a argv <<< "$spec"
        rm -f "$SCRIPT_LOG"
        run_script "${argv[@]}"
        assert_usage_error "$message"
    done <<EOF
--verify -i $BATS_TEST_TMPDIR/pi.img|Option --verify cannot be combined with -i
-g 0 --verify $BATS_TEST_TMPDIR/pi.img|Option --verify cannot be combined with -g
--verify -o --exclude=/srv/app/data.img $BATS_TEST_TMPDIR/pi.img|Option --verify cannot be combined with -o
$BATS_TEST_TMPDIR/pi.img --keep 3 --verify|Option --verify cannot be combined with --keep
EOF
}

# The driver's renice records the traps main has set by the time it lowers the priority, then
# runs the stub; its require_tools marks the trace and exits 0.
@test "main sets the EXIT, INT, TERM and HUP traps once the lock is held, then runs renice and ionice once each before require_tools, and a clean exit logs nothing" {
    use_driver <<'EOF'
renice() { trap -p EXIT INT TERM HUP >> "$STUB_LOG"; command renice "$@"; }
require_tools() { printf 'require_tools\n' >> "$STUB_LOG"; exit 0; }
EOF
    nightly_run
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "id -u
flock -n 9
trap -- 'cleanup' EXIT
trap -- 'on_signal INT 2' SIGINT
trap -- 'on_signal TERM 15' SIGTERM
trap -- 'on_signal HUP 1' SIGHUP
renice -n 10 -p <PID>
ionice -c 2 -n 7 -p <PID>
require_tools"
    [ ! -e "$SCRIPT_LOG" ]
}

# The driver's parse_args records the umask main has set before anything else, and the id
# stub the one the first command of a real run inherits, before the lock file or log exists.
@test "main sets umask 077 before it parses the options or runs a command, so what the run creates is private" {
    umask 0022
    use_driver <<'EOF'
parse_args() { umask >> "$STUB_LOG"; exit 0; }
EOF
    nightly_run
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "0077"
    [ ! -e "$SCRIPT_LOG" ]
    SCRIPT="$REPO_DIR/image-backup"
    : > "$STUB_LOG"
    mkdispatch id <<'EOF'
    -u) umask >> "$STUB_LOG"; echo 1000 ;;
EOF
    nightly_run
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_stub_log)" $'id -u\n0077'
    [ ! -e "$IB_LOCKFILE" ]
}

# The image's root filesystem has 8192 MB free, less than the 10240 MB reserve -g asks for, so
# the run grows the image by what is missing to twice the reserve, rounded up to a whole GiB: by
# 16384 MB.
# A dry run of the copy, which writes little here, comes first. The grow moves the backup table
# and extends partition 2 with sfdisk, compares the table with
# the one before, has sgdisk check it, then checks and grows the filesystem, before the copy.
@test "A run with less free in the image than the -g reserve grows the image, its partition 2 and its filesystem before the backup" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_image_fs
    run_script -g 10240 -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    assert_log INFO "The root filesystem of $BATS_TEST_TMPDIR/pi.img has 8192 MB free, less than the reserve of 10240 MB; growing the image by 12288 MB"
    assert_log INFO "Partition 2 of $BATS_TEST_TMPDIR/pi.img now ends at sector $(( FIXTURE_LAST_LBA + 12288 * 2048 ))"
    assert_log INFO "Grew $BATS_TEST_TMPDIR/pi.img by 12288 MB; its root filesystem has 20480 MB free"
    [ "$(script_log_count WARN)" -eq 0 ]
    [ "$(< "$STUB_STATE/sfdisk-script")" = ',+' ]
    [[ "$(normalized_script_log)" == *' grown_mb=12288 '* ]]
    assert_text_equal "$(normalized_stub_log | grep -E '^(truncate|sfdisk --quiet|sgdisk -v|e2fsck -f|resize2fs|rsync -aHAX) ')" "rsync -aHAX --numeric-ids --one-file-system --dry-run --stats --exclude <TMP>/run/mnt --exclude /boot --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log --exclude=/srv/app/data.img / <TMP>/run/mnt/
truncate -s +12288M <TMP>/pi.img
sfdisk --quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 <TMP>/pi.img
sgdisk -v <TMP>/pi.img
e2fsck -f -y /dev/loop0
resize2fs /dev/loop0
rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --one-file-system --delete-delay --stats --log-file=<TMP>/image-backup.rsync.log --exclude <TMP>/run/mnt --exclude /boot --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log --exclude=/srv/app/data.img / <TMP>/run/mnt/
sgdisk -v <TMP>/pi.img"
    assert_loops_detached
    assert_golden grow
    assert_golden_log grow
}

# Without -i nothing is created: the run checks the tools, the host and the target
# directory, then refuses before release_stale_mounts or any write.
@test "The nightly command line against a missing image exits 75 with one error and creates nothing" {
    nightly_run
    [ "$status" -eq 75 ]
    assert_log ERROR "Image $BATS_TEST_TMPDIR/pi.img is missing - create it with -i"
    [ "$(script_log_count ERROR)" -eq 1 ]
    refute_log "Creating initial image $BATS_TEST_TMPDIR/pi.img"
    [ ! -e "$BATS_TEST_TMPDIR/pi.img" ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img.partial" ]
    assert_golden create-missing
    assert_golden_log create-missing
}
