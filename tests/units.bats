#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup unit tests
#
# Calls single functions of the sourced script against the stubs from helpers.bash.
# Each call runs inside bats `run`, so an err_exit ends that subshell, not the test.
# -------------------------------------------------------

load helpers

# Stubs, the IB_* seams and the script's functions in the test's shell.
setup() {
    stub_init
    stub_host
    export_seams
    source_script
}

# Holds every log line a function wrote to the contract and the stubs to silence.
teardown() {
    assert_clean_run
}

# Run run_e2fsck on /dev/loop0p2, then print ERRCOUNT, so `run` captures both the
# status and the error count it leaves.
e2fsck_errcount() {
    run_e2fsck /dev/loop0p2
    local rc=$?
    printf '%s\n' "$ERRCOUNT"
    return "$rc"
}

# Call log with arguments $@ and PATH holding only the stub directory, so a command log() ran
# would fail with "command not found" on stderr, or show in the stub log as a stub.
log_on_stub_path() {
    local PATH="$STUB_BIN"
    log "$@"
}

# Call log with arguments $@ under a DEBUG trap, which functrace hands to every subshell, and
# print the PID of each command that ran outside this shell; nothing when log() forked none.
log_forks() {
    local pids="$BATS_TEST_TMPDIR/pids" pid
    : > "$pids"
    set -T
    trap 'printf "%s\n" "$BASHPID" >> "$pids"' DEBUG
    log "$@"
    trap - DEBUG
    set +T
    while read -r pid; do
        [[ "$pid" == "$BASHPID" ]] || printf '%s\n' "$pid"
    done < "$pids"
}

# Call log with arguments $@ through a umask that appends its arguments to the stub log, as a
# stub does, before the builtin runs.
log_recording_umask() {
    umask() { printf 'umask %s\n' "$*" >> "$STUB_LOG"; builtin umask "$@"; }
    log "$@"
}

# Succeed when the test's temp directory keeps the modes chmod sets, as on Linux, and fail where
# it does not, as on Git Bash's NTFS mount. Reads the mode with the real stat.
modes_kept() {
    local probe="$BATS_TEST_TMPDIR/mode-probe"
    : > "$probe"
    chmod 0604 -- "$probe"
    [[ "$(command -p stat -c %a -- "$probe")" == 604 ]]
}

# The date stub would show in the stub log, and any other command, missing from PATH, on stderr.
# A missing log is the control: log() forks to create it, and log_forks must see that.
@test "log() appends to an existing log without running a command or forking, and writes nothing to a stdout that is no terminal" {
    mkstub date
    printf '%s\n' '[INFO]  [2000-01-01 03:00:00] earlier' > "$SCRIPT_LOG"
    run --separate-stderr log_on_stub_path INFO "$COLOR_INFO" "Backup finished successfully"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -z "$stderr" ]
    [ ! -s "$STUB_LOG" ]
    assert_text_equal "$(normalized_script_log)" \
        $'[INFO]  [TS] earlier\n[INFO]  [TS] Backup finished successfully'
    run log_forks WARN "$COLOR_WARN" "second"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    rm "$SCRIPT_LOG"
    run log_forks WARN "$COLOR_WARN" "third"
    [ "$status" -eq 0 ]
    [ -n "$output" ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] third"
}

# The chgrp stub stands in for the real one, which needs a group adm and the right to use it.
# The modes themselves are read back only where the filesystem keeps them.
@test "log() creates a missing log under umask 027, so with mode 0640, gives it group adm, and leaves an existing log's group and mode alone" {
    mkdispatch chgrp <<'EOF'
    'adm -- '*) ;;
EOF
    run --separate-stderr log_recording_umask INFO "$COLOR_INFO" "first"
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    assert_text_equal "$(normalized_stub_log)" $'umask 027\nchgrp adm -- <TMP>/image-backup.log'
    if modes_kept; then
        [ "$(command -p stat -c %a -- "$SCRIPT_LOG")" = 640 ]
        chmod 0604 -- "$SCRIPT_LOG"
    fi
    : > "$STUB_LOG"
    run --separate-stderr log_recording_umask WARN "$COLOR_WARN" "second"
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [ ! -s "$STUB_LOG" ]
    assert_text_equal "$(normalized_script_log)" $'[INFO]  [TS] first\n[WARN]  [TS] second'
    if modes_kept; then
        [ "$(command -p stat -c %a -- "$SCRIPT_LOG")" = 604 ]
    fi
}

@test "log() writes a new log's line, and nothing to stderr, when chgrp cannot give it group adm" {
    mkdispatch chgrp <<'EOF'
    'adm -- '*) echo "chgrp: invalid group: 'adm'" >&2; exit 1 ;;
EOF
    run --separate-stderr log ERROR "$COLOR_ERROR" "first"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -z "$stderr" ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] first"
}

# IB_TTY stands in for a terminal on stdout. The message holds a backslash escape, an escape
# sequence and a printf directive, which both copies must show as they are.
@test "log() also writes the line in colour to a stdout that is a terminal, and takes the message literally in both copies" {
    local msg='C:\new \e[0m 100%s'
    local re='^\[WARN\]  \[([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2})\] (.*)$'
    IB_TTY=1 run --separate-stderr log WARN "$COLOR_WARN" "$msg"
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [[ "$(< "$SCRIPT_LOG")" =~ $re ]]
    [ "${BASH_REMATCH[2]}" = "$msg" ]
    [ "$output" = $'\e[33m[WARN] \e[0m ['"${BASH_REMATCH[1]}"'] '"$msg" ]
}

@test "run_logged logs stdout lines at INFO and stderr lines at WARN after the command exits, both tagged" {
    mkdispatch emit <<'EOF'
    '') printf 'first problem\n' >&2; printf 'copied one\ncopied two\n'; printf 'second problem\n' >&2 ;;
EOF
    run run_logged TOOL emit
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] [TOOL] copied one
[INFO]  [TS] [TOOL] copied two
[WARN]  [TS] [TOOL] first problem
[WARN]  [TS] [TOOL] second problem"
}

@test "run_logged logs stderr matching ROUTINE_STDERR or an e2fsck or resize2fs banner at INFO" {
    mkdispatch emit <<'EOF'
    '') printf '%s\n' 'e2fsck 1.47.0 (5-Feb-2023)' 'resize2fs 1.47.0 (5-Feb-2023)' \
            'Caution: expected' 'tune2fs 1.47.0 (5-Feb-2023)' 'Not expected' >&2 ;;
EOF
    ROUTINE_STDERR='^Caution: ' run run_logged TOOL emit
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] [TOOL] e2fsck 1.47.0 (5-Feb-2023)
[INFO]  [TS] [TOOL] resize2fs 1.47.0 (5-Feb-2023)
[INFO]  [TS] [TOOL] Caution: expected
[WARN]  [TS] [TOOL] tune2fs 1.47.0 (5-Feb-2023)
[WARN]  [TS] [TOOL] Not expected"
}

@test "run_logged drops blank lines and strips tabs and control characters from both streams" {
    mkdispatch emit <<'EOF'
    '') printf 'one\ttwo\n   \n\nbell\a and carriage return\r\n'
        printf '\t\n\033[1mbold\033[0m\x01\n' >&2 ;;
EOF
    run run_logged TOOL emit
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] [TOOL] one two
[INFO]  [TS] [TOOL] bell and carriage return
[WARN]  [TS] [TOOL] [1mbold[0m"
}

@test "run_logged returns the command's own exit status, zero or not" {
    mkdispatch emit <<'EOF'
    ok) printf 'done\n' ;;
    fail) printf 'partial\n'; printf 'broken\n' >&2; exit 3 ;;
EOF
    run run_logged TOOL emit ok
    [ "$status" -eq 0 ]
    run run_logged TOOL emit fail
    [ "$status" -eq 3 ]
    assert_log INFO "[TOOL] partial"
    assert_log WARN "[TOOL] broken"
}

@test "run_e2fsck returns 0 and logs no warning when e2fsck exits 0" {
    mkstub e2fsck 0
    run e2fsck_errcount
    [ "$status" -eq 0 ]
    [ "$output" = 0 ]
    [ ! -e "$SCRIPT_LOG" ]
    assert_text_equal "$(< "$STUB_LOG")" "e2fsck -f -y /dev/loop0p2"
}

@test "run_e2fsck returns 0 with one warning when e2fsck exits 1, 2 or 3" {
    local rc
    for rc in 1 2 3; do
        mkstub e2fsck "$rc"
        rm -f "$SCRIPT_LOG"
        run e2fsck_errcount
        [ "$status" -eq 0 ]
        [ "$output" = 0 ]
        assert_text_equal "$(normalized_script_log)" \
            "[WARN]  [TS] e2fsck corrected filesystem errors on /dev/loop0p2 (status $rc); continuing."
    done
}

@test "run_e2fsck returns e2fsck's status 4 or 8 with one error and a raised ERRCOUNT" {
    local rc
    for rc in 4 8; do
        mkstub e2fsck "$rc"
        rm -f "$SCRIPT_LOG"
        run e2fsck_errcount
        [ "$status" -eq "$rc" ]
        [ "$output" = 1 ]
        assert_text_equal "$(normalized_script_log)" \
            "[ERROR] [TS] e2fsck on /dev/loop0p2 returned $rc (errors left uncorrected, or an operational failure)."
    done
}

@test "require_number refuses an empty or non-numeric value through err_exit, which exits 1" {
    local value
    for value in '' abc; do
        rm -f "$SCRIPT_LOG"
        run require_number "ext4 block count" "$value"
        [ "$status" -eq 1 ]
        assert_text_equal "$(normalized_script_log)" \
            "[ERROR] [TS] Refusing to change the image: the ext4 block count is '$value', expected a number"
    done
}

@test "require_number refuses zero through err_exit and accepts a positive integer" {
    run require_number "ext4 block size" 0
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Refusing to change the image: the ext4 block size is 0"
    rm "$SCRIPT_LOG"
    run require_number "ext4 block size" 5
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$SCRIPT_LOG" ]
}

# Run detect_host, then print the BOOTSRC, BOOTMNT, BOOT_LABEL and ROOT_LABEL it set, one per
# line.
detected_boot() {
    detect_host
    printf '%s\n' "$BOOTSRC" "$BOOTMNT" "$BOOT_LABEL" "$ROOT_LABEL"
}

@test "detect_host without IB_BOOTSRC picks /boot/firmware when findmnt finds it mounted, else /boot" {
    unset IB_BOOTSRC
    source_script
    run --separate-stderr detected_boot
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "/boot/firmware
$SCRIPT_MNT/boot/firmware
bootfs
rootfs"
    mkdispatch findmnt <<'EOF'
    '-n -M /boot/firmware') exit 1 ;;
    '-n -o SOURCE -M /') echo /dev/nvme0n1p2 ;;
    '-n -o SOURCE -M /boot') echo /dev/nvme0n1p1 ;;
EOF
    run --separate-stderr detected_boot
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "/boot
$SCRIPT_MNT/boot
bootfs
rootfs"
}

# The fixture's root label is rootfs, the fallback itself, so a second host labels it piroot.
@test "detect_host takes the host's boot and root labels, and boot and rootfs where a label is empty" {
    blkid_with 's/LABEL="rootfs"/LABEL="piroot"/'
    run --separate-stderr detected_boot
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "/boot
$SCRIPT_MNT/boot
bootfs
piroot"
    blkid_with 's/ LABEL="[a-z]*"/ LABEL=""/'
    run --separate-stderr detected_boot
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "/boot
$SCRIPT_MNT/boot
boot
rootfs"
}

# Run detect_host, then print the ROOT_PART, BOOT_PART and ROOT_DEV it set, one per
# line.
detected_parts() {
    detect_host
    printf '%s\n' "$ROOT_PART" "$BOOT_PART" "$ROOT_DEV"
}

# systemd-1 is the automount findmnt lists beneath the boot filesystem it mounts.
@test "detect_host strips a bind suffix, takes the filesystem on top of a stack and trims lsblk's answer" {
    stub_findmnt "'-n -o SOURCE -M /') echo '/dev/nvme0n1p2[/@]' ;;
    '-n -o SOURCE -M /boot') printf '%s\n' systemd-1 '/dev/nvme0n1p1[/boot]' ;;"
    mkdispatch lsblk <<'EOF'
    '-no PKNAME /dev/nvme0n1p1'|'-no PKNAME /dev/nvme0n1p2') echo ' nvme0n1 ' ;;
EOF
    run --separate-stderr detected_parts
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "/dev/nvme0n1p2
/dev/nvme0n1p1
/dev/nvme0n1"
}

@test "release_stale_mounts releases mounts under the mount point deepest first, detaches the image's loop and removes the directory" {
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    mkdir -p "$SCRIPT_MNT/boot"
    seed_mount /dev/loop0p2 "$SCRIPT_MNT" ext4
    seed_mount /dev/loop0p1 "$SCRIPT_MNT/boot" vfat
    "$STUB_BIN/losetup" -f --show --offset 537919488 --sizelimit 45634027520 "$IMGFILE" > /dev/null
    write_proc_mounts
    : > "$STUB_LOG"
    run release_stale_mounts
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" \
"[WARN]  [TS] Releasing stale mount at <TMP>/run/mnt/boot left by an earlier run
[WARN]  [TS] Releasing stale mount at <TMP>/run/mnt left by an earlier run
[WARN]  [TS] Detaching stale loop device /dev/loop0 backed by <TMP>/pi.img"
    assert_text_equal "$(normalized_stub_log)" \
"umount <TMP>/run/mnt/boot
umount <TMP>/run/mnt
losetup -j <TMP>/pi.img
losetup -d /dev/loop0
udevadm settle --timeout=10
losetup -j <TMP>/pi.img"
    assert_loops_detached
    [ ! -e "$SCRIPT_MNT" ]
}

@test "need_arg exits 64 through usage_error with 'Option -g requires an argument' when -g has no value" {
    run --separate-stderr need_arg -g ''
    [ "$status" -eq 64 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Option -g requires an argument"
    [[ "${stderr_lines[0]}" == "Usage: "*" [options] IMGFILE" ]]
    rm "$SCRIPT_LOG"
    run --separate-stderr parse_args -g
    [ "$status" -eq 64 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Option -g requires an argument"
    rm "$SCRIPT_LOG"
    run --separate-stderr need_arg -g -o no-dash
    [ "$status" -eq 64 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Option -g requires an argument, not '-o'"
    rm "$SCRIPT_LOG"
    run --separate-stderr need_arg -o -n
    [ "$status" -eq 0 ]
    [ ! -e "$SCRIPT_LOG" ]
    [ ! -s "$STUB_LOG" ]
}

# Run preflight_target on image path $1 as main does after detect_host on the fixture
# host, then print the IMGFILE it leaves.
preflight_then_print() {
    IMGFILE="$1"
    # Read by preflight_target in the sourced script, which ShellCheck does not follow here.
    # shellcheck disable=SC2034
    ROOT_PART=/dev/nvme0n1p2 BOOT_PART=/dev/nvme0n1p1 PTUUID=5ca1ab1e-0000-4000-8000-000000000001
    preflight_target
    printf '%s\n' "$IMGFILE"
}

@test "preflight_target makes IMGFILE absolute and canonical before it checks the directory and the image" {
    mkdir "$BATS_TEST_TMPDIR/sub"
    touch "$BATS_TEST_TMPDIR/pi.img"
    run preflight_then_print "$BATS_TEST_TMPDIR/sub/../pi.img"
    [ "$status" -eq 0 ]
    [ "$output" = "$BATS_TEST_TMPDIR/pi.img" ]
    cd "$BATS_TEST_TMPDIR/sub"
    run preflight_then_print ../pi.img
    [ "$status" -eq 0 ]
    [ "$output" = "$BATS_TEST_TMPDIR/pi.img" ]
    # The stub log quotes each argument with printf %q, which escapes the comma and the space.
    assert_text_equal "$(normalized_stub_log)" "findmnt -n -o SOURCE\\,TARGET -T <TMP>
stat -c %u\\ %a -- <TMP>
stat -c %u\\ %a -- <ABOVE-TMP>
sfdisk --disk-id <TMP>/pi.img
findmnt -n -o SOURCE\\,TARGET -T <TMP>
stat -c %u\\ %a -- <TMP>
stat -c %u\\ %a -- <ABOVE-TMP>
sfdisk --disk-id <TMP>/pi.img"
    [ ! -e "$SCRIPT_LOG" ]
}

# Compared with the raw stub log, where normalized_stub_log would fold the directories above
# the test's temp directory into one line.
@test "preflight_target reads the owner and mode of the image directory and of every directory above it, up to /" {
    local dir="$BATS_TEST_TMPDIR/a/b" args expected=""
    mkdir -p "$dir"
    touch "$dir/pi.img"
    run preflight_then_print "$dir/pi.img"
    [ "$status" -eq 0 ]
    while :; do
        printf -v args ' %q' -c '%u %a' -- "$dir"
        expected+="stat$args"$'\n'
        [[ "$dir" == / ]] && break
        dir="${dir%/*}"
        dir="${dir:-/}"
    done
    assert_text_equal "$(grep '^stat ' "$STUB_LOG")" "${expected%$'\n'}"
}

# The root-backed bind lies beneath the backup disk here, hidden by it, so it is no refusal.
@test "preflight_target judges the mount on top where findmnt lists several on the image directory" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) printf '%s\n' '/dev/nvme0n1p2[/srv/x] /mnt/backup' '/dev/sda1 /mnt/backup' ;;"
    run preflight_then_print "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    [ "$output" = "$BATS_TEST_TMPDIR/pi.img" ]
    [ ! -e "$SCRIPT_LOG" ]
}

# stat's %a prints no leading zeros, so modes 0055 and 0000 come as 55 and 0.
@test "preflight_target accepts an image directory that root owns with mode 700, 755, 55 or 0, with -i or without" {
    local mode
    touch "$BATS_TEST_TMPDIR/pi.img"
    for mode in 700 755 55 0; do
        seed_stat "$BATS_TEST_TMPDIR" 0 0 "$mode"
        run preflight_then_print "$BATS_TEST_TMPDIR/pi.img"
        [ "$status" -eq 0 ]
        CREATE=TRUE run preflight_then_print "$BATS_TEST_TMPDIR/new.img"
        [ "$status" -eq 0 ]
        [ "$output" = "$BATS_TEST_TMPDIR/new.img" ]
    done
    [ ! -e "$SCRIPT_LOG" ]
    [ ! -e "$BATS_TEST_TMPDIR/new.img" ]
}

# The sticky bit keeps others from renaming the entries root owns, so a directory like /tmp,
# root's with mode 1777, may lie above the image directory.
@test "preflight_target accepts directories above the image directory that root owns with mode 755, 1777 or 0" {
    local mode
    mkdir -p "$BATS_TEST_TMPDIR/a/b"
    touch "$BATS_TEST_TMPDIR/a/b/pi.img"
    for mode in 755 1777 0; do
        seed_stat "$BATS_TEST_TMPDIR/a" 0 0 "$mode"
        seed_stat "$BATS_TEST_TMPDIR" 0 0 "$mode"
        run preflight_then_print "$BATS_TEST_TMPDIR/a/b/pi.img"
        [ "$status" -eq 0 ]
    done
    [ ! -e "$SCRIPT_LOG" ]
}

# Each case names a directory above the image directory a/b, relative to the test's temp
# directory or - for the temp directory itself, then the owner and the mode it gets.
@test "preflight_target exits 75 with one error for a directory anywhere above the image directory that another user owns or that group or others can write without the sticky bit" {
    local fix="move the image into a root-owned 0700 directory, for example one made with 'install -d -m 0700 -o root -g root DIR', with every directory above it also owned by root and not writable by group or others, such as /mnt/backup as root 0755"
    local rel uid mode up
    mkdir -p "$BATS_TEST_TMPDIR/a/b"
    touch "$BATS_TEST_TMPDIR/a/b/pi.img"
    while read -r rel uid mode; do
        up="$BATS_TEST_TMPDIR"
        [[ "$rel" == - ]] || up+="/$rel"
        : > "$STUB_STATE/stat"
        rm -f "$SCRIPT_LOG"
        seed_stat "$up" "$uid" "$uid" "$mode"
        run preflight_then_print "$BATS_TEST_TMPDIR/a/b/pi.img"
        if [[ "$status" -ne 75 || "$(script_log_count ERROR)" -ne 1 ]] \
            || ! assert_log ERROR "Directory $up above image directory $BATS_TEST_TMPDIR/a/b has owner uid $uid and mode $mode, but root must own it and, unless it is sticky, only root may write to it; $fix"; then
            printf 'case %s %s %s: status %s\n' "$rel" "$uid" "$mode" "$status" >&2
            return 1
        fi
    done <<'EOF'
a 1000 755
- 1000 755
a 0 775
a 0 757
a 0 2
a 1000 1777
EOF
}

# Run secure_image on image $1 with a chmod that appends its quoted argv to the stub log, as a
# stub does, and has the stat stub report the mode it sets, before the real one runs.
secure_image_recording_chmod() {
    chmod() {
        local args
        printf -v args ' %q' "$@"
        printf 'chmod%s\n' "$args" >> "$STUB_LOG"
        seed_stat "${@: -1}" - - "$1"
        command chmod "$@"
    }
    IMGFILE="$1"
    secure_image
}

@test "secure_image sets an image of any other owner, group or mode to root:root and 0600 with one WARN, and reads both back" {
    local img="$BATS_TEST_TMPDIR/pi.img" entry uid gid mode
    touch "$img"
    for entry in '1000 1000 644' '0 0 644' '0 100 600' '1000 0 600' '0 0 4600' '0 0 0'; do
        read -r uid gid mode <<< "$entry"
        rm -f "$SCRIPT_LOG"
        : > "$STUB_LOG"
        seed_stat "$img" "$uid" "$gid" "$mode"
        run secure_image_recording_chmod "$img"
        if [[ "$status" -ne 0 ]] \
            || [[ "$(normalized_script_log)" != "[WARN]  [TS] Image <TMP>/pi.img has owner uid $uid, group gid $gid and mode $mode; setting it to root:root and 0600" ]] \
            || [[ "$(normalized_stub_log)" != $'stat -c %u:%g:%a -- <TMP>/pi.img\nchown root:root -- <TMP>/pi.img\nchmod 0600 -- <TMP>/pi.img\nstat -c %u:%g:%a -- <TMP>/pi.img' ]]; then
            printf 'case %s: status %s, log:\n%s\ntrace:\n%s\n' "$entry" "$status" \
                "$(normalized_script_log)" "$(normalized_stub_log)" >&2
            return 1
        fi
    done
}

@test "secure_image leaves an image that root owns with mode 600 as it is and logs nothing" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    run secure_image_recording_chmod "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "stat -c %u:%g:%a -- <TMP>/pi.img"
    [ ! -e "$SCRIPT_LOG" ]
}

@test "secure_image exits 1 with one error when stat cannot read the image, and before chmod when chown fails" {
    run secure_image_recording_chmod "$BATS_TEST_TMPDIR/missing.img"
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Cannot read the owner and mode of <TMP>/missing.img"
    rm "$SCRIPT_LOG"
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_stat "$BATS_TEST_TMPDIR/pi.img" 1000 1000 644
    mkstub chown 1
    : > "$STUB_LOG"
    run secure_image_recording_chmod "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 1 ]
    assert_log ERROR "Could not change the owner of $BATS_TEST_TMPDIR/pi.img to root:root"
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_text_equal "$(normalized_stub_log)" "stat -c %u:%g:%a -- <TMP>/pi.img
chown root:root -- <TMP>/pi.img"
}

# chown changes nothing here, and the real chmod leaves the stat stub's answer as it was, as on
# a vfat disk mounted with the default options.
@test "secure_image exits 75 with one error naming the filesystem when the image keeps its owner or mode after chown and chmod" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_stat "$BATS_TEST_TMPDIR/pi.img" 0 0 755
    seed_fstype msdos
    mkdispatch chown <<'EOF'
    'root:root -- '*) ;;
EOF
    IMGFILE="$BATS_TEST_TMPDIR/pi.img" run secure_image
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] Image <TMP>/pi.img has owner uid 0, group gid 0 and mode 755; setting it to root:root and 0600
[ERROR] [TS] Image <TMP>/pi.img still has owner uid 0, group gid 0 and mode 755 after chown root:root and chmod 0600, so its msdos filesystem or that filesystem's mount options do not keep them; use a disk that stores Unix owners and modes, or mount this one with uid=0,gid=0 and fmask=0177,dmask=0077 for vfat or exFAT, or file_mode=0600,dir_mode=0700 for CIFS"
    assert_text_equal "$(normalized_stub_log)" "stat -c %u:%g:%a -- <TMP>/pi.img
chown root:root -- <TMP>/pi.img
stat -c %u:%g:%a -- <TMP>/pi.img
stat -f -c %T -- <TMP>/pi.img"
}

# Run parse_args on the arguments, then print what it set, one '|'-terminated field
# each: IMGFILE, IMGSIZE, CREATE, RESERVE, KEEP, VERIFY and every entry of OPTIONS.
parsed() {
    parse_args "$@"
    printf '%s|' "$IMGFILE" "$IMGSIZE" "$CREATE" "$RESERVE" "$KEEP" "$VERIFY" "${OPTIONS[@]}"
}

# 007 is read as decimal 7, as -g reads 08 as 8.
@test "parse_args accepts the crontab argv, -i with and without a size, -k from 0 to 99, --verify with an image path, and reads numbers as decimal" {
    local -a cases=(
        "-g 10240 -o --exclude=/srv/app/data.img /mnt/backup/pi.img|/mnt/backup/pi.img||FALSE|10240|3|FALSE|--exclude=/srv/app/data.img|"
        "-i /x,08|/x|8|TRUE|4096|3|FALSE|"
        "-i /x|/x||TRUE|4096|3|FALSE|"
        "--initial /x,16777216 --grow 1048576|/x|16777216|TRUE|1048576|3|FALSE|"
        "-g 08 /x.img|/x.img||FALSE|8|3|FALSE|"
        "-g 0 -o --exclude-from=/etc/excludes /x.img|/x.img||FALSE|0|3|FALSE|--exclude-from=/etc/excludes|"
        "-o --exclude=+x -o --exclude=!x /x.img|/x.img||FALSE|4096|3|FALSE|--exclude=+x|--exclude=!x|"
        "--keep 0 /x.img|/x.img||FALSE|4096|0|FALSE|"
        "-k 3 /x.img|/x.img||FALSE|4096|3|FALSE|"
        "-k 99 -g 5 /x.img|/x.img||FALSE|5|99|FALSE|"
        "/x.img -k 007|/x.img||FALSE|4096|7|FALSE|"
        "--verify /mnt/backup/pi.img|/mnt/backup/pi.img||FALSE|4096|3|TRUE|"
        "/x.img --verify|/x.img||FALSE|4096|3|TRUE|"
    )
    local entry
    local -a words
    for entry in "${cases[@]}"; do
        read -r -a words <<< "${entry%%|*}"
        run --separate-stderr parsed "${words[@]}"
        if [[ "$status" -ne 0 || "$output" != "${entry#*|}" ]]; then
            printf 'parse_args %s: status %s, parsed %s\n' "${entry%%|*}" "$status" "$output" >&2
            return 1
        fi
    done
    [ ! -e "$SCRIPT_LOG" ]
    [ ! -s "$STUB_LOG" ]
}

@test "parse_args prints image-backup and VERSION and exits 0 wherever the parse reaches --version" {
    local spec
    local -a args
    for spec in '--version' '/x.img --version' '-g 5 -o --exclude=/x --version /x.img'; do
        read -r -a args <<< "$spec"
        run --separate-stderr parse_args "${args[@]}"
        if [[ "$status" -ne 0 || "$output" != "image-backup $VERSION" || -n "$stderr" ]]; then
            printf 'parse_args %s: status %s, stdout %s, stderr %s\n' "$spec" "$status" "$output" "$stderr" >&2
            return 1
        fi
    done
    [ ! -e "$SCRIPT_LOG" ]
    [ ! -s "$STUB_LOG" ]
}

# Each case is the argument list as bash words, a tab, then the one ERROR it must log.
@test "parse_args refuses each malformed command line with one error, the usage on stderr and no command run" {
    local spec message
    local -a argv
    while IFS=$'\t' read -r spec message; do
        eval "argv=($spec)"
        rm -f "$SCRIPT_LOG"
        run --separate-stderr parse_args "${argv[@]}"
        if [[ "$status" -ne 64 || "$(normalized_script_log)" != "[ERROR] [TS] $message" \
            || "${stderr_lines[0]}" != "Usage: "*" [options] IMGFILE" ]]; then
            printf 'parse_args %s: status %s, log:\n%s\n' "$spec" "$status" "$(normalized_script_log)" >&2
            return 1
        fi
    done <<'EOF'
-i /x,,1024	Option -i expects PATH[,SIZE_MB], got '/x,,1024'
-i /x,1G	Option -i expects a size of 1 to 16777216 MB, got '1G'
-i /x,-5	Option -i expects a size of 1 to 16777216 MB, got '-5'
-i /x,0	Option -i expects a size of 1 to 16777216 MB, got '0'
-i /x,16777217	Option -i expects a size of 1 to 16777216 MB, got '16777217'
-i /x,0000000008	Option -i expects a size of 1 to 16777216 MB, got '0000000008'
-i /x,	Option -i expects PATH[,SIZE_MB], got '/x,'
-i ,8	Option -i expects PATH[,SIZE_MB], got ',8'
-i /x,8,9	Option -i expects PATH[,SIZE_MB], got '/x,8,9'
-i $'/x\n/y,8'	An argument contains a newline; each must be one line
$'/x\n.img'	An argument contains a newline; each must be one line
-g $'5\n' /x.img	An argument contains a newline; each must be one line
-o $'--exclude=a\nb' /x.img	An argument contains a newline; each must be one line
-i -g 10240 /x.img	Option -i requires an argument, not '-g'
-i ''	Option -i requires an argument
-g -o --exclude=/x /x.img	Option -g requires an argument, not '-o'
-g --version /x.img	Option -g requires an argument, not '--version'
/x.img -g	Option -g requires an argument
-g 2000000 /x.img	Option -g expects at most 1048576 MB, got '2000000'
-g 1e3 /x.img	Option -g expects a non-negative number of MB, got '1e3'
-g 18446744073709551616 /x.img	Option -g expects a non-negative number of MB, got '18446744073709551616'
-g 0000000000 /x.img	Option -g expects a non-negative number of MB, got '0000000000'
-k -1 /x.img	Option -k requires an argument, not '-1'
-k --version /x.img	Option -k requires an argument, not '--version'
/x.img -k	Option -k requires an argument
--keep '' /x.img	Option --keep requires an argument
-k x /x.img	Option -k expects a number of copies from 0 to 99, got 'x'
-k 1e3 /x.img	Option -k expects a number of copies from 0 to 99, got '1e3'
-k 100 /x.img	Option -k expects a number of copies from 0 to 99, got '100'
--keep 0000000000 /x.img	Option --keep expects a number of copies from 0 to 99, got '0000000000'
-k 18446744073709551616 /x.img	Option -k expects a number of copies from 0 to 99, got '18446744073709551616'
/a.img /b.img	More than one image path: '/a.img' and '/b.img'
-i /x /y.img	More than one image path: '/x' and '/y.img'
/y.img -i /x	More than one image path: '/y.img' and '/x'
''	The image path is empty
-o --remove-source-files /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '--remove-source-files'
-o -n /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '-n'
-o --dry-run /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '--dry-run'
-o --include=x /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '--include=x'
-o --filter=x /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '--filter=x'
-o --exclude-from=relative /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '--exclude-from=relative'
-o --exclude= /x.img	Option -o accepts only --exclude=PATTERN or --exclude-from=/FILE, got '--exclude='
-o '--exclude=!' /x.img	Option -o accepts a plain PATTERN, not a '+ ' or '- ' rule or '!', got '--exclude=!'
-o '--exclude=+ /etc' /x.img	Option -o accepts a plain PATTERN, not a '+ ' or '- ' rule or '!', got '--exclude=+ /etc'
-o '--exclude=- /srv' /x.img	Option -o accepts a plain PATTERN, not a '+ ' or '- ' rule or '!', got '--exclude=- /srv'
-x /x.img	Unknown option: -x
-n /x.img	Unknown option: -n
-u /x.img	Unknown option: -u
--extract /x.img	Unknown option: --extract
--verify=yes /x.img	Unknown option: --verify=yes
--verify -i /x	Option --verify cannot be combined with -i
--initial /x --verify	Option --verify cannot be combined with --initial
-g 0 --verify /x.img	Option --verify cannot be combined with -g
--verify -o --exclude=/x /x.img	Option --verify cannot be combined with -o
/x.img -k 3 --verify	Option --verify cannot be combined with -k
--verify --keep 0 -g 5 /x.img	Option --verify cannot be combined with --keep
--verify -g 5	Option --verify cannot be combined with -g
--verify --freeze-copy /a.img /x.img	Option --verify cannot be combined with --freeze-copy
--freeze-copy /a.img --freeze-copy /a.img /x.img	Option --freeze-copy names '/a.img' twice
/x.img --freeze-copy	Option --freeze-copy requires an argument
--freeze-copy -g 5 /x.img	Option --freeze-copy requires an argument, not '-g'
--freeze-copy $'/a\n.img' /x.img	An argument contains a newline; each must be one line
--verify	No image file specified
EOF
    [ ! -s "$STUB_LOG" ]
}

@test "on_signal logs the INT, TERM or HUP message and exits 128 plus the signal number" {
    run on_signal INT 2
    [ "$status" -eq 130 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Backup aborted: received SIGINT (interrupted)."
    rm "$SCRIPT_LOG"
    run on_signal TERM 15
    [ "$status" -eq 143 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop)."
    rm "$SCRIPT_LOG"
    run on_signal HUP 1
    [ "$status" -eq 129 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Backup aborted: received SIGHUP (hangup -- the session that started the run went away)."
    [ ! -s "$STUB_LOG" ]
}

# Attach both partitions of the image read-write, partition 1 to /dev/loop0 and partition 2 to
# /dev/loop1, and mount them as mntimg does, setting IMGFILE, PART_LOOPS, BOOTMNT and MNTED, then
# clear the stub log and the script log.
mount_image_stubs() {
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    BOOTMNT="$SCRIPT_MNT/boot"
    mkdir -p "$BOOTMNT"
    # An existing log is left as it is, so the log lines below run no chgrp, which fails here.
    : > "$SCRIPT_LOG"
    attach_part 1 rw
    attach_part 2 rw
    mount "${PART_LOOPS[1]}" "$SCRIPT_MNT"
    mount "${PART_LOOPS[0]}" "$BOOTMNT"
    # Read by umount_safe in the sourced script, which ShellCheck does not follow here.
    # shellcheck disable=SC2034
    MNTED=TRUE
    : > "$STUB_LOG"
    rm -f "$SCRIPT_LOG"
}

# Call cleanup twice after a command that succeeded, as a second EXIT trap would.
cleanup_twice() {
    true
    cleanup
    cleanup
}

@test "cleanup tears down a mounted image once and a second call is a no-op" {
    mount_image_stubs
    run cleanup_twice
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "sleep 2
mountpoint -q <TMP>/run/mnt/boot
umount <TMP>/run/mnt/boot
mountpoint -q <TMP>/run/mnt
umount <TMP>/run/mnt
mountpoint -q <TMP>/run/mnt
mountpoint -q <TMP>/run/mnt/boot
losetup -d /dev/loop0
losetup -d /dev/loop1
udevadm settle --timeout=10
losetup -j <TMP>/pi.img"
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Unmounted BOOT
[INFO]  [TS] Unmounted ROOT
[INFO]  [TS] Unmounted image and cleaned mount points
[INFO]  [TS] Loop device /dev/loop0 removed
[INFO]  [TS] Loop device /dev/loop1 removed"
    assert_loops_detached
    [ ! -e "$SCRIPT_MNT" ]
}

# Without the CLEANING guard the second call would retry the unmounts and log each
# failure again, because the first call leaves the image mounted and attached.
@test "cleanup called twice after a failed teardown tries it once and logs each failure once" {
    mount_image_stubs
    mkstub umount 32
    run cleanup_twice
    [ "$status" -eq 0 ]
    [ "$(grep -c '^umount ' "$STUB_LOG")" -eq 2 ]
    [ "$(grep -c '^sleep 2$' "$STUB_LOG")" -eq 1 ]
    [ "$(grep -c '^losetup -d ' "$STUB_LOG")" -eq 2 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Could not unmount BOOT at <TMP>/run/mnt/boot
[ERROR] [TS] Could not unmount ROOT at <TMP>/run/mnt
[ERROR] [TS] Still mounted at <TMP>/run/mnt; leaving the mount points rather than deleting through them
[ERROR] [TS] Teardown at exit left the image mounted at <TMP>/run/mnt
[ERROR] [TS] Loop device /dev/loop0 still attached to <TMP>/pi.img after detaching it
[ERROR] [TS] Loop device /dev/loop1 still attached to <TMP>/pi.img after detaching it
[ERROR] [TS] Teardown at exit left loop device(s) /dev/loop0 /dev/loop1 attached to <TMP>/pi.img"
}

# Run umount_safe, then print PART_LOOPS and MNTED, so `run` captures the status and the
# state it leaves.
umount_safe_then_print() {
    umount_safe
    local rc=$?
    printf '%s\n' "${PART_LOOPS[*]}" "$MNTED"
    return "$rc"
}

@test "umount_safe returns 1 and keeps MNTED, the mount points and the loop devices when an unmount fails" {
    mount_image_stubs
    mkstub umount 32
    run umount_safe_then_print
    [ "$status" -eq 1 ]
    assert_text_equal "$output" $'/dev/loop0 /dev/loop1\nTRUE'
    [ -d "$SCRIPT_MNT/boot" ]
    [ "$(grep -c '^losetup ' "$STUB_LOG")" -eq 0 ]
    assert_log ERROR "Still mounted at $SCRIPT_MNT; leaving the mount points rather than deleting through them"
}

# A log that cannot be written loses its lines, not the run: an unmount that worked is a success
# whatever log() returns.
@test "umount_safe returns 0 after a clean unmount when the log file cannot be written" {
    mount_image_stubs
    LOGFILE="$BATS_TEST_TMPDIR/missing/image-backup.log"
    run umount_safe_then_print
    [ "$status" -eq 0 ]
    [[ "$output" == *$'\nFALSE' ]]
    [ ! -e "$SCRIPT_MNT" ]
}

@test "cleanup, umount_safe and detach_part_loops run no command and log nothing when nothing is mounted or attached" {
    run umount_safe
    [ "$status" -eq 0 ]
    run detach_part_loops
    [ "$status" -eq 0 ]
    run cleanup_twice
    [ "$status" -eq 0 ]
    [ ! -s "$STUB_LOG" ]
    [ ! -e "$SCRIPT_LOG" ]
}

# Run a fresh bash that sources the script with the stubs first on PATH, sets ERRCOUNT
# to $1, installs cleanup and the TERM handler as main does, then evaluates the shell
# code in $2.
exit_probe() {
    PATH="$STUB_BIN:$PATH" "$BASH" -c "source \"\$1\"; ERRCOUNT=\$2; trap cleanup EXIT
        trap 'on_signal TERM 15' TERM; eval \"\$3\"" exit-probe "$REPO_DIR/image-backup" "$1" "$2"
}

@test "The exit status survives the EXIT trap, which logs it only for a non-zero exit that logged no error" {
    run exit_probe 0 'exit 3'
    [ "$status" -eq 3 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] image-backup exited with status 3"
    rm "$SCRIPT_LOG"
    run exit_probe 1 'exit 3'
    [ "$status" -eq 3 ]
    [ ! -e "$SCRIPT_LOG" ]
    run exit_probe 0 'exit 0'
    [ "$status" -eq 0 ]
    [ ! -e "$SCRIPT_LOG" ]
    run exit_probe 0 'err_exit "Step failed" 7'
    [ "$status" -eq 7 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Step failed"
    rm "$SCRIPT_LOG"
    run exit_probe 0 "kill -TERM \$\$; exit 9"
    [ "$status" -eq 143 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop)."
    [ ! -s "$STUB_LOG" ]
}

@test "assert_image_detached is a no-op while the image is absent and err_exits when losetup -j fails" {
    mkdispatch losetup <<'EOF'
    '-j '*) exit 1 ;;
EOF
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    run assert_image_detached
    [ "$status" -eq 0 ]
    [ ! -s "$STUB_LOG" ]
    touch "$IMGFILE"
    run assert_image_detached
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Cannot list the loop devices backed by <TMP>/pi.img"
    assert_text_equal "$(normalized_stub_log)" "losetup -j <TMP>/pi.img"
}

# Run require_tools, on STUBS_ONLY_PATH when make_stubs_only_path has set it.
require_tools_on_path() {
    [[ -z "${STUBS_ONLY_PATH:-}" ]] || PATH="$STUBS_ONLY_PATH"
    require_tools
}

@test "require_tools logs the first line of each version query in one INFO line and runs nothing else" {
    run require_tools_on_path
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Tool versions: rsync  version 3.2.7  protocol version 31; e2fsck 1.47.0 (5-Feb-2023); GPT fdisk (sgdisk) version 1.0.9; sfdisk from util-linux 2.38.1"
    assert_text_equal "$(normalized_stub_log)" "rsync --version
e2fsck -V
sgdisk --version
sfdisk --version"
}

@test "require_tools shows a failing or silent version query as unknown without an error" {
    mkstub rsync 1 rsync-version.txt
    mkstub sgdisk 0
    run require_tools_on_path
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Tool versions: unknown; e2fsck 1.47.0 (5-Feb-2023); unknown; sfdisk from util-linux 2.38.1"
}

# Only the stubs are on PATH, so the two removed tools are missing on any host.
@test "require_tools exits 75 with one error naming every missing tool, before any version query" {
    make_stubs_only_path
    rm "$STUB_BIN/findmnt" "$STUB_BIN/mkfs.vfat"
    : > "$STUB_LOG"
    run require_tools_on_path
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Required tool(s) missing from PATH: findmnt mkfs.vfat"
    [ ! -s "$STUB_LOG" ]
}

# With every stub removed nothing the list names is on PATH, so the error spells out the
# whole list, and a tool dropped from it shows.
@test "require_tools checks every external tool the run calls, in a fixed order" {
    make_stubs_only_path
    rm "$STUB_BIN"/*
    run require_tools_on_path
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Required tool(s) missing from PATH: rsync sgdisk sfdisk partx losetup blockdev blkid findmnt lsblk e2fsck fsck.fat resize2fs tune2fs mkfs.ext4 mkfs.vfat fatlabel e2label mount umount mountpoint udevadm fstrim truncate df realpath"
}

# Run measure_image and log_run_summary as main runs them at the end of a backup of pi.img that
# grew it by 8192 MB, once the rsync has left 12950 MB free and fstrim has given back 1024 MB, with
# the durations 1 to 5 for the grow, the copy, the trim, the check and the weekly copy.
summary_of_run() {
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    measure_image
    GROWN_MB=8192
    FREE_MB=12950
    TRIMMED_MB=1024
    RSYNC_S=2
    TRIM_S=3
    log_run_summary 1 4 5
}

# The second du and df answer nothing, an error, a size in GB and a header alone.
@test "measure_image and log_run_summary log one INFO line, keys in a fixed order, with the steps' seconds and the MB that du and df report, and '-' for a size it cannot read" {
    local re='^\[INFO\]  \[[^]]+\] Run summary: total_s=[0-9]+ grow_s=1 rsync_s=2 trim_s=3 verify_s=4 generation_s=5 grown_mb=8192 free_mb=12950 trimmed_mb=1024 alloc_mb=4096 apparent_mb=31746 disk_free_mb=393216 freeze_s=0 unfrozen=0$'
    run summary_of_run
    [ "$status" -eq 0 ]
    [ "$(script_log_lines)" -eq 1 ]
    [[ "$(< "$SCRIPT_LOG")" =~ $re ]]
    assert_text_equal "$(normalized_stub_log)" "du -BM -- <TMP>/pi.img
du -BM --apparent-size -- <TMP>/pi.img
df --output=avail -BM -- <TMP>"
    mkdispatch du <<'EOF'
    '-BM -- '*) echo 'du: cannot access' >&2; exit 1 ;;
    '-BM --apparent-size -- '*) printf '%s\t%s\n' 2G "$4" ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -BM -- '*) printf '%s\n' ' Avail' ;;
EOF
    rm "$SCRIPT_LOG"
    run --separate-stderr summary_of_run
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Run summary: total_s=<S> grow_s=<S> rsync_s=<S> trim_s=<S> verify_s=<S> generation_s=<S> grown_mb=8192 free_mb=12950 trimmed_mb=1024 alloc_mb=- apparent_mb=- disk_free_mb=- freeze_s=<S> unfrozen=0"
}

# The ext4 filesystem has 5% reserved for root, which df's avail leaves out and the grow counts.
@test "free_mb_of counts root's reserved blocks as free, as the grow does, and prints '-' for numbers it cannot read" {
    mkdispatch df <<'EOF'
    '--output=size,used -B1 -- /m') printf '%s\n' '   1B-blocks        Used' '104857600000 96468992000' ;;
    '--output=size,used -B1 -- /header') printf '%s\n' '   1B-blocks        Used' ;;
    '--output=size,used -B1 -- /words') printf '%s\n' '   1B-blocks        Used' 'a b' ;;
    '--output=size,used -B1 -- /over') printf '%s\n' '   1B-blocks        Used' '1048576 2097152' ;;
    '--output=size,used -B1 -- /fail') echo 'df: /fail: No such file or directory' >&2; exit 1 ;;
EOF
    [ "$(free_mb_of /m)" = 8000 ]
    [ "$(free_mb_of /header)" = - ]
    [ "$(free_mb_of /words)" = - ]
    [ "$(free_mb_of /over)" = - ]
    [ "$(free_mb_of /fail 2> /dev/null)" = - ]
}

@test "assert_image_detached refuses an image that a loop device already holds" {
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    touch "$IMGFILE"
    losetup -f --show -r --offset 0 --sizelimit 512 "$IMGFILE" > /dev/null
    : > "$STUB_LOG"
    run assert_image_detached
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Loop device(s) /dev/loop0 still attached to <TMP>/pi.img; refusing to attach or resize it"
    assert_text_equal "$(normalized_stub_log)" "losetup -j <TMP>/pi.img"
}

# Run detach_part_loops, then print PART_LOOPS, so `run` captures both the status and the
# devices it still holds.
detach_then_print() {
    detach_part_loops
    local rc=$?
    printf '%s\n' "${PART_LOOPS[*]}"
    return "$rc"
}

# This losetup leaves /dev/loop3 listed after its detach, as the kernel does for a device that is
# still mounted.
@test "detach_part_loops returns 1 with an error naming the device, and keeps it in PART_LOOPS, when it is still listed after 5 s" {
    mkdispatch losetup <<'EOF'
    '-d /dev/loop3') ;;
    '-j '*) printf '/dev/loop3: []: (%s)\n' "$2" ;;
EOF
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    PART_LOOPS=(/dev/loop3)
    run detach_then_print
    [ "$status" -eq 1 ]
    [ "$output" = /dev/loop3 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Loop device /dev/loop3 still attached to <TMP>/pi.img after detaching it"
    local -a trace
    mapfile -t trace < <(normalized_stub_log)
    [ "${trace[0]}" = "losetup -d /dev/loop3" ]
    [ "${trace[1]}" = "udevadm settle --timeout=10" ]
    [ "$(grep -c '^losetup -j ' "$STUB_LOG")" -eq 25 ]
    [ "$(grep -c '^sleep 0.2$' "$STUB_LOG")" -eq 25 ]
}

# Create the directory $BATS_TEST_TMPDIR/backup, set GEN_DIR to it and IMGFILE to the image
# pi.img in it, which holds the line "image", and create an empty weekly copy pi.DATE.img there
# for each DATE given. export_seams makes today 2000-01-08.
make_generations() {
    local date
    GEN_DIR="$BATS_TEST_TMPDIR/backup"
    mkdir -p "$GEN_DIR"
    printf 'image\n' > "$GEN_DIR/pi.img"
    for date in "$@"; do
        : > "$GEN_DIR/pi.$date.img"
    done
    IMGFILE="$GEN_DIR/pi.img"
}

# Print the names in $GEN_DIR, one per line, in byte order.
generation_dir_names() {
    LC_ALL=C ls -A "$GEN_DIR"
}

# Run rotate_generations with an mv and an rm that append their quoted argv to the stub log, as a
# stub does, before the real ones run.
rotate_recording() {
    mv() {
        local args
        printf -v args ' %q' "$@"
        printf 'mv%s\n' "$args" >> "$STUB_LOG"
        command mv "$@"
    }
    rm() {
        local args
        printf -v args ' %q' "$@"
        printf 'rm%s\n' "$args" >> "$STUB_LOG"
        command rm "$@"
    }
    rotate_generations
}

@test "rotate_generations copies the image to a .tmp, syncs it, renames it and syncs the directory when it has no weekly copy, and once a day" {
    make_generations
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "df --output=avail -B1 -- <TMP>/backup
du -B1 -- <TMP>/backup/pi.img
cp --sparse=always -- <TMP>/backup/pi.img <TMP>/backup/pi.2000-01-08.img.tmp
sync -- <TMP>/backup/pi.2000-01-08.img.tmp
mv -T -- <TMP>/backup/pi.2000-01-08.img.tmp <TMP>/backup/pi.2000-01-08.img
sync -- <TMP>/backup
stat -c %u -- <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Wrote weekly copy <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(generation_dir_names)" $'pi.2000-01-08.img\npi.img'
    [ "$(< "$GEN_DIR/pi.2000-01-08.img")" = image ]
    : > "$STUB_LOG"
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_log INFO "No weekly copy due: the newest, $GEN_DIR/pi.2000-01-08.img, is less than 7 days old"
    [ "$(grep -cE '^(df|du|cp|mv|sync) ' "$STUB_LOG")" -eq 0 ]
    assert_text_equal "$(generation_dir_names)" $'pi.2000-01-08.img\npi.img'
}

# Today is 2000-01-08, so 2000-01-02 is 6 days back and 2000-01-01 is 7.
@test "rotate_generations copies when the newest weekly copy is 7 days old and not when it is 6" {
    make_generations 1999-12-25 2000-01-02
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" \
        "[INFO]  [TS] No weekly copy due: the newest, <TMP>/backup/pi.2000-01-02.img, is less than 7 days old"
    assert_text_equal "$(normalized_stub_log)" "stat -c %u -- <TMP>/backup/pi.1999-12-25.img
stat -c %u -- <TMP>/backup/pi.2000-01-02.img
stat -c %u -- <TMP>/backup/pi.1999-12-25.img
stat -c %u -- <TMP>/backup/pi.2000-01-02.img"
    rm "$GEN_DIR/pi.2000-01-02.img" "$SCRIPT_LOG"
    : > "$GEN_DIR/pi.2000-01-01.img"
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Wrote weekly copy <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(generation_dir_names)" $'pi.1999-12-25.img\npi.2000-01-01.img\npi.2000-01-08.img\npi.img'
}

# A copy dated after today, as a wrong clock leaves, would otherwise hold off every copy until 7
# days after its date with no more than an INFO line.
@test "rotate_generations logs one ERROR and makes no copy, but still prunes, when the newest weekly copy is dated after today" {
    make_generations 1999-12-11 1999-12-18 1999-12-25 2000-01-01 2001-06-01
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Weekly copy <TMP>/backup/pi.2001-06-01.img is dated after today, 2000-01-08, so no weekly copy is made while it is the newest; check the clock, then rename or remove it
[INFO]  [TS] Removed weekly copy <TMP>/backup/pi.1999-12-11.img, keeping the newest 3
[INFO]  [TS] Removed weekly copy <TMP>/backup/pi.1999-12-18.img, keeping the newest 3"
    [ "$(grep -cE '^(df|du|cp|sync) ' "$STUB_LOG")" -eq 0 ]
    assert_text_equal "$(generation_dir_names)" $'pi.1999-12-25.img\npi.2000-01-01.img\npi.2001-06-01.img\npi.img'
}

# The directory, the symlink and the copy of uid 1000 are older than every copy root owns, so a
# prune that counted them would remove them first. A glob that took any name between pi. and
# .img would count pi.0-manual.img as the oldest copy and pi.old.img as the newest. The symlink
# is made as in gates.bats, so that Git Bash's [[ -L ]] sees it.
@test "rotate_generations removes all but the newest -k weekly copies that root owns, nothing else, and none while -k is 0" {
    local name
    make_generations 1999-12-05 1999-12-12 1999-12-19 1999-12-26 2000-01-02
    mkdir "$GEN_DIR/pi.1999-11-21.img"
    : > "$GEN_DIR/pi.1999-11-28.img"
    seed_stat "$GEN_DIR/pi.1999-11-28.img" 1000 1000 600
    MSYS=winsymlinks:sys ln -s pi.img "$GEN_DIR/pi.1999-11-07.img"
    [ -L "$GEN_DIR/pi.1999-11-07.img" ]
    touch "$GEN_DIR/pi.img.tmp" "$GEN_DIR/pi.1999-12-01.img.tmp" "$GEN_DIR/other.1999-11-14.img" \
        "$GEN_DIR/pi.2000-01-02.img.sha256" "$GEN_DIR/notes.txt" "$GEN_DIR/pi.old.img" \
        "$GEN_DIR/pi.0-manual.img" "$GEN_DIR/pi.2000-1-1.img"
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] No weekly copy due: the newest, <TMP>/backup/pi.2000-01-02.img, is less than 7 days old
[INFO]  [TS] Removed weekly copy <TMP>/backup/pi.1999-12-05.img, keeping the newest 3
[INFO]  [TS] Removed weekly copy <TMP>/backup/pi.1999-12-12.img, keeping the newest 3"
    assert_text_equal "$(normalized_stub_log | grep '^rm ')" "rm -f -- <TMP>/backup/pi.1999-12-05.img
rm -f -- <TMP>/backup/pi.1999-12-12.img"
    assert_text_equal "$(generation_dir_names)" "notes.txt
other.1999-11-14.img
pi.0-manual.img
pi.1999-11-07.img
pi.1999-11-21.img
pi.1999-11-28.img
pi.1999-12-01.img.tmp
pi.1999-12-19.img
pi.1999-12-26.img
pi.2000-01-02.img
pi.2000-01-02.img.sha256
pi.2000-1-1.img
pi.img
pi.img.tmp
pi.old.img"
    rm "$SCRIPT_LOG"
    KEEP=1 run rotate_recording
    [ "$status" -eq 0 ]
    assert_log INFO "Removed weekly copy $GEN_DIR/pi.1999-12-19.img, keeping the newest 1"
    assert_log INFO "Removed weekly copy $GEN_DIR/pi.1999-12-26.img, keeping the newest 1"
    [ "$(script_log_lines)" -eq 3 ]
    [ -f "$GEN_DIR/pi.2000-01-02.img" ]
    [ -d "$GEN_DIR/pi.1999-11-21.img" ]
    [ -f "$GEN_DIR/pi.1999-11-28.img" ]
    KEEP=0 run rotate_recording
    [ "$status" -eq 0 ]
    [ "$(grep -c '^rm ' "$STUB_LOG")" -eq 4 ]
    [ -f "$GEN_DIR/pi.2000-01-02.img" ]
    [ -L "$GEN_DIR/pi.1999-11-07.img" ]
    for name in pi.old.img pi.0-manual.img pi.2000-1-1.img pi.img; do
        [ -f "$GEN_DIR/$name" ]
    done
}

@test "rotate_generations removes the .tmp files that root owns and an interrupted copy left, and no other, before it copies" {
    make_generations
    printf 'part\n' > "$GEN_DIR/pi.2000-01-01.img.tmp"
    printf 'part\n' > "$GEN_DIR/pi.2000-01-08.img.tmp"
    printf 'mine\n' > "$GEN_DIR/pi.1999-12-31.img.tmp"
    seed_stat "$GEN_DIR/pi.1999-12-31.img.tmp" 1000 1000 600
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "stat -c %u -- <TMP>/backup/pi.1999-12-31.img.tmp
stat -c %u -- <TMP>/backup/pi.2000-01-01.img.tmp
stat -c %u -- <TMP>/backup/pi.2000-01-08.img.tmp
rm -f -- <TMP>/backup/pi.2000-01-01.img.tmp
rm -f -- <TMP>/backup/pi.2000-01-08.img.tmp
df --output=avail -B1 -- <TMP>/backup
du -B1 -- <TMP>/backup/pi.img
cp --sparse=always -- <TMP>/backup/pi.img <TMP>/backup/pi.2000-01-08.img.tmp
sync -- <TMP>/backup/pi.2000-01-08.img.tmp
mv -T -- <TMP>/backup/pi.2000-01-08.img.tmp <TMP>/backup/pi.2000-01-08.img
sync -- <TMP>/backup
stat -c %u -- <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] Removing <TMP>/backup/pi.2000-01-01.img.tmp, a weekly copy an earlier run left unfinished
[WARN]  [TS] Removing <TMP>/backup/pi.2000-01-08.img.tmp, a weekly copy an earlier run left unfinished
[INFO]  [TS] Wrote weekly copy <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(generation_dir_names)" $'pi.1999-12-31.img.tmp\npi.2000-01-08.img\npi.img'
    [ "$(< "$GEN_DIR/pi.1999-12-31.img.tmp")" = mine ]
    [ "$(< "$GEN_DIR/pi.2000-01-08.img")" = image ]
}

@test "rotate_generations copies only when the directory has 105% of the space the image occupies free" {
    make_generations
    mkdispatch du <<'EOF'
    '-B1 -- '*) printf '4000000000\t%s\n' "$3" ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 4199999999 ;;
EOF
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] No room for a weekly copy: <TMP>/backup has 4199999999 bytes free, less than 105% of the 4000000000 bytes <TMP>/backup/pi.img occupies"
    [ "$(grep -cE '^(cp|mv|sync) ' "$STUB_LOG")" -eq 0 ]
    assert_text_equal "$(generation_dir_names)" pi.img
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 4200000000 ;;
EOF
    rm "$SCRIPT_LOG"
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Wrote weekly copy <TMP>/backup/pi.2000-01-08.img"
}

@test "rotate_generations makes no copy, with one ERROR, when df or du gives no number" {
    make_generations
    mkdispatch du <<'EOF'
    '-B1 -- '*) printf 'du: cannot access %s\n' "$3" >&2; exit 1 ;;
EOF
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Cannot read the free space in <TMP>/backup or the space <TMP>/backup/pi.img occupies; no weekly copy made"
    stub_host
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' Avail - ;;
EOF
    rm "$SCRIPT_LOG"
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Cannot read the free space in <TMP>/backup or the space <TMP>/backup/pi.img occupies; no weekly copy made"
    [ "$(grep -cE '^(cp|mv|sync) ' "$STUB_LOG")" -eq 0 ]
    assert_text_equal "$(generation_dir_names)" pi.img
}

# Each failing cp writes part of the .tmp first, as an interrupted copy does.
@test "rotate_generations removes the .tmp and logs one ERROR, leaving no weekly copy, when the copy or its sync fails" {
    make_generations
    mkdispatch cp <<'EOF'
    '--sparse=always -- '*) printf 'part' > "$4"; exit 1 ;;
EOF
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Could not copy <TMP>/backup/pi.img to <TMP>/backup/pi.2000-01-08.img.tmp for the weekly copy <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(normalized_stub_log | grep -E '^(cp|sync|mv|rm) ')" \
        "cp --sparse=always -- <TMP>/backup/pi.img <TMP>/backup/pi.2000-01-08.img.tmp
rm -f -- <TMP>/backup/pi.2000-01-08.img.tmp"
    assert_text_equal "$(generation_dir_names)" pi.img
    stub_host
    mkdispatch sync <<'EOF'
    '-- '*.tmp) exit 1 ;;
    *) ;;
EOF
    rm "$SCRIPT_LOG"
    : > "$STUB_LOG"
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Could not sync <TMP>/backup/pi.2000-01-08.img.tmp for the weekly copy <TMP>/backup/pi.2000-01-08.img"
    assert_text_equal "$(normalized_stub_log | grep -E '^(cp|sync|mv|rm) ')" \
        "cp --sparse=always -- <TMP>/backup/pi.img <TMP>/backup/pi.2000-01-08.img.tmp
sync -- <TMP>/backup/pi.2000-01-08.img.tmp
rm -f -- <TMP>/backup/pi.2000-01-08.img.tmp"
    assert_text_equal "$(generation_dir_names)" pi.img
}

# A dangling symlink fails [[ -e ]], yet cp would write through it. It is made as in gates.bats,
# so that Git Bash's [[ -L ]] sees it.
@test "rotate_generations makes no copy, with one ERROR, where another user's file, a directory or a dangling symlink holds today's name or its .tmp" {
    make_generations
    printf 'theirs\n' > "$GEN_DIR/pi.2000-01-08.img"
    seed_stat "$GEN_DIR/pi.2000-01-08.img" 1000 1000 644
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] <TMP>/backup/pi.2000-01-08.img exists but is not a regular file that root owns; no weekly copy made"
    [ "$(< "$GEN_DIR/pi.2000-01-08.img")" = theirs ]
    rm "$GEN_DIR/pi.2000-01-08.img" "$SCRIPT_LOG"
    mkdir "$GEN_DIR/pi.2000-01-08.img.tmp"
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] <TMP>/backup/pi.2000-01-08.img.tmp exists but is not a regular file that root owns; no weekly copy made"
    [ -d "$GEN_DIR/pi.2000-01-08.img.tmp" ]
    rmdir "$GEN_DIR/pi.2000-01-08.img.tmp"
    rm "$SCRIPT_LOG"
    MSYS=winsymlinks:sys ln -s nowhere "$GEN_DIR/pi.2000-01-08.img.tmp"
    [ -L "$GEN_DIR/pi.2000-01-08.img.tmp" ]
    run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] <TMP>/backup/pi.2000-01-08.img.tmp exists but is not a regular file that root owns; no weekly copy made"
    [ -L "$GEN_DIR/pi.2000-01-08.img.tmp" ]
    [ ! -e "$GEN_DIR/nowhere" ]
    [ "$(grep -cE '^(df|du|cp|mv|sync|rm) ' "$STUB_LOG")" -eq 0 ]
}

# The copies of pi.img would count for pi.raw if BASE dropped any suffix, and for p[i].img if
# the glob took the brackets as a pattern; either way -k 1 would then remove the older one.
@test "rotate_generations takes the whole name of an image without .img as BASE and matches BASE literally" {
    make_generations 1999-12-25 2000-01-02
    printf 'image\n' > "$GEN_DIR/pi.raw"
    IMGFILE="$GEN_DIR/pi.raw"
    KEEP=1 run rotate_recording
    [ "$status" -eq 0 ]
    assert_log INFO "Wrote weekly copy $GEN_DIR/pi.raw.2000-01-08.img"
    printf 'image\n' > "$GEN_DIR/p[i].img"
    IMGFILE="$GEN_DIR/p[i].img"
    KEEP=1 run rotate_recording
    [ "$status" -eq 0 ]
    assert_log INFO "Wrote weekly copy $GEN_DIR/p[i].2000-01-08.img"
    [ "$(script_log_lines)" -eq 2 ]
    assert_text_equal "$(generation_dir_names)" "p[i].2000-01-08.img
p[i].img
pi.1999-12-25.img
pi.2000-01-02.img
pi.img
pi.raw
pi.raw.2000-01-08.img"
}

@test "rotate_generations names the copy for today's date without IB_TODAY, and refuses a malformed date" {
    local before after
    make_generations
    before="$(date +%F)"
    TODAY='' run rotate_recording
    after="$(date +%F)"
    [ "$status" -eq 0 ]
    [ -f "$GEN_DIR/pi.$before.img" ] || [ -f "$GEN_DIR/pi.$after.img" ]
    rm "$SCRIPT_LOG"
    : > "$STUB_LOG"
    TODAY=2000-13-45 run rotate_recording
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" \
        "[ERROR] [TS] Cannot tell the date 7 days before '2000-13-45'; no weekly copy made or removed"
    [ ! -s "$STUB_LOG" ]
}

# With -k copies there, the image itself becomes the new copy by a hard link, and the oldest
# copy is renamed over the image's name; nothing is copied, so no room is needed for a copy.
@test "rotate_generations with -k weekly copies there keeps the image as the new one by a link and renames the oldest over the image, copying nothing" {
    make_generations 1999-12-18 1999-12-25 2000-01-01
    printf 'old\n' > "$GEN_DIR/pi.1999-12-18.img"
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Kept the finished image as weekly copy <TMP>/backup/pi.2000-01-08.img; the oldest, <TMP>/backup/pi.1999-12-18.img, is now <TMP>/backup/pi.img, which the next run brings up to date"
    assert_text_equal "$(normalized_stub_log | grep -E '^(mv|sync|cp|df|du) ')" "mv -T -- <TMP>/backup/pi.1999-12-18.img <TMP>/backup/pi.img
sync -- <TMP>/backup"
    assert_text_equal "$(generation_dir_names)" $'pi.1999-12-25.img\npi.2000-01-01.img\npi.2000-01-08.img\npi.img'
    [ "$(< "$GEN_DIR/pi.2000-01-08.img")" = image ]
    [ "$(< "$GEN_DIR/pi.img")" = old ]
    [ "$(stat -c %h -- "$GEN_DIR/pi.img")" -eq 1 ]
    [ "$(stat -c %h -- "$GEN_DIR/pi.2000-01-08.img")" -eq 1 ]
}

# vfat and exFAT have no hard links, so ln fails there before anything changed.
@test "rotate_generations with -k weekly copies copies the image instead, with an INFO, when the backup disk refuses the hard link, and prunes the oldest" {
    make_generations 1999-12-18 1999-12-25 2000-01-01
    printf 'old\n' > "$GEN_DIR/pi.1999-12-18.img"
    ln() { echo "ln: failed to create hard link '$4': Operation not permitted" >&2; return 1; }
    run rotate_recording
    [ "$status" -eq 0 ]
    assert_log INFO "Could not link $GEN_DIR/pi.img to the weekly copy $GEN_DIR/pi.2000-01-08.img (ln: failed to create hard link '$GEN_DIR/pi.2000-01-08.img': Operation not permitted), as on a disk without hard links; copying it instead"
    assert_log INFO "Wrote weekly copy $GEN_DIR/pi.2000-01-08.img"
    [ "$(script_log_count WARN)" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    [ "$(grep -c '^cp --sparse=always ' "$STUB_LOG")" -eq 1 ]
    assert_text_equal "$(generation_dir_names)" $'pi.1999-12-25.img\npi.2000-01-01.img\npi.2000-01-08.img\npi.img'
    [ "$(< "$GEN_DIR/pi.2000-01-08.img")" = image ]
    [ "$(< "$GEN_DIR/pi.img")" = image ]
}

@test "finish_rotation does nothing to an image with one name" {
    make_generations 1999-12-25 2000-01-01
    run finish_rotation
    [ "$status" -eq 0 ]
    [ ! -e "$SCRIPT_LOG" ]
    assert_text_equal "$(normalized_stub_log)" "stat -c %h -- <TMP>/backup/pi.img"
}

# A run cut off between the link and the rename leaves the image also named as today's copy.
@test "finish_rotation completes a rotation cut off after its link, with one WARN: the oldest other copy becomes the image" {
    make_generations 1999-12-25 2000-01-01
    printf 'old\n' > "$GEN_DIR/pi.1999-12-25.img"
    ln -T -- "$GEN_DIR/pi.img" "$GEN_DIR/pi.2000-01-08.img"
    run finish_rotation
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] An earlier run stopped while it rotated the weekly copies; finishing it: <TMP>/backup/pi.1999-12-25.img becomes <TMP>/backup/pi.img"
    assert_text_equal "$(generation_dir_names)" $'pi.2000-01-01.img\npi.2000-01-08.img\npi.img'
    [ "$(< "$GEN_DIR/pi.img")" = old ]
    [ "$(< "$GEN_DIR/pi.2000-01-08.img")" = image ]
    [ "$(stat -c %h -- "$GEN_DIR/pi.img")" -eq 1 ]
}

@test "finish_rotation refuses an image whose second name is no weekly copy, or whose only weekly copy is itself" {
    make_generations 2000-01-01
    ln -T -- "$GEN_DIR/pi.img" "$GEN_DIR/elsewhere.img"
    run finish_rotation
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] <TMP>/backup/pi.img has 2 names, and a backup through it would also change the other files of that name; remove the other links, then run again"
    rm "$GEN_DIR/elsewhere.img" "$GEN_DIR/pi.2000-01-01.img" "$SCRIPT_LOG"
    ln -T -- "$GEN_DIR/pi.img" "$GEN_DIR/pi.2000-01-08.img"
    run finish_rotation
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] <TMP>/backup/pi.img is also the weekly copy <TMP>/backup/pi.2000-01-08.img, and no other weekly copy can take its place; copy <TMP>/backup/pi.img to a new name, rename that over it, then run again"
    [ -f "$GEN_DIR/pi.img" ]
}
