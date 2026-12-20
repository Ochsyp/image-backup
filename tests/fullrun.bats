#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup full-run tests
#
# Drives whole runs, --verify runs among them, through the grow, the backup, the read-only
# verification, the run summary and the success gate, and through the exits a signal or a
# failed teardown forces, against golden traces. Stubs stand in for every tool that touches a
# disk; a test that needs to change a step of the script runs it through a driver that sources
# it and redefines that step.
# -------------------------------------------------------

load helpers

# Generous, because process start-up under Git Bash is slow and uneven.
export BATS_TEST_TIMEOUT=180

# Stub the host as a Raspberry Pi OS host, /boot/firmware and its 512 MB boot partition
# included, add the answers a whole run needs, and seed the image's filesystems as a good backup
# leaves them for the verification to read.
setup() {
    stub_init
    stub_host
    export_seams
    assert_stubs_win
    export IB_BOOTSRC=/boot/firmware
    stub_rsync 0
    seed_image_fs
}

teardown() {
    assert_clean_run
}

# Write an rsync stub for the version query and the two passes of a run. The root pass appends
# the file list fixture to the file its --log-file names, prints its --stats summary and exits
# ROOT_RC, adding rsync's code 23 complaint on stderr when ROOT_RC is 23; the boot pass prints
# the summary of a one-file copy, and a dry run the root pass's summary alone.
stub_rsync() {
    local rc="$1" root boot list complaint=':'
    printf -v root '%q' "$FIXTURE_DIR/rsync-root.txt"
    printf -v boot '%q' "$FIXTURE_DIR/rsync-boot.txt"
    printf -v list '%q' "$FIXTURE_DIR/rsync-list.txt"
    if (( rc == 23 )); then
        printf -v complaint 'cat %q >&2' "$FIXTURE_DIR/rsync-code23.txt"
    fi
    mkdispatch rsync <<EOF
$RSYNC_VERSION_ARM
    *--dry-run*) cat $root ;;
    '-aHAX '*)
        for arg; do [[ "\$arg" != --log-file=* ]] || cat $list >> "\${arg#--log-file=}"; done
        cat $root; $complaint; exit $rc ;;
    '-rt --delete --modify-window=2 --stats '*) cat $boot ;;
EOF
}

# Run the script with the argv of the README's nightly example, the image placed in the test's
# temp directory instead of /mnt/backup.
nightly_run() {
    run_script -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
}

# Run the script with the nightly argv, except that -i names the image in place of the
# positional path, so the run creates the image before the backup.
create_run() {
    run_script -o "--exclude=/srv/app/data.img" -i "$BATS_TEST_TMPDIR/pi.img"
}

# Run the script with no option but the image's path, the shortest whole backup.
plain_run() {
    run_script "$BATS_TEST_TMPDIR/pi.img"
}

# Print the normalized stub log from rsync's dry run, where image creation starts, up to and
# including the first line naming mv.
creation_trace() {
    local line keep=0
    while IFS= read -r line; do
        [[ "$line" == "rsync -aHAX --one-file-system --dry-run "* ]] && keep=1
        (( keep )) && printf '%s\n' "$line"
        [[ "$line" == "mv "* ]] && break
    done < <(normalized_stub_log)
}

# Print the normalized stub log up to the first line starting with FIRST, without that line.
trace_before() {
    local line
    while IFS= read -r line; do
        [[ "$line" == "$1"* ]] && break
        printf '%s\n' "$line"
    done < <(normalized_stub_log)
}

# Write a driver like setup's whose mkdir, chmod and touch also append their quoted argv to the
# stub log, as a stub does, before the real command runs, so the trace shows the modes the run
# asks for and any time it sets. chmod also has the stat stub report the mode it sets, as the
# real stat would. The function definitions in $1, if any, follow.
use_recording_driver() {
    local defs
    IFS= read -r -d '' defs <<'EOF' || true
mkdir() { local args; printf -v args ' %q' "$@"; printf 'mkdir%s\n' "$args" >> "$STUB_LOG"; command mkdir "$@"; }
chmod() { local args; printf -v args ' %q' "$@"; printf 'chmod%s\n' "$args" >> "$STUB_LOG"; printf -- '- - %s %s\n' "$1" "${@: -1}" >> "$STUB_STATE/stat"; command chmod "$@"; }
touch() { local args; printf -v args ' %q' "$@"; printf 'touch%s\n' "$args" >> "$STUB_LOG"; command touch "$@"; }
EOF
    use_driver <<< "$defs${1:-}"
}

# Create five empty weekly copies of the image, a week apart up to 2000-01-01, which is 7 days
# before the day export_seams makes today, so a copy is due.
seed_weekly_copies() {
    local date
    for date in 1999-12-04 1999-12-11 1999-12-18 1999-12-25 2000-01-01; do
        : > "$BATS_TEST_TMPDIR/pi.$date.img"
    done
}

# Print the names of the weekly copies beside the image, one per line, in name order.
weekly_copies() {
    local path
    for path in "$BATS_TEST_TMPDIR"/pi.[0-9]*.img; do
        [[ -e "$path" ]] && printf '%s\n' "${path##*/}"
    done
    return 0
}

# Print driver definitions that rename mntimg to real_mntimg and define a mntimg that appends
# what the rsync file list holds to the stub log before it runs real_mntimg, so the trace shows
# the list as the backup is about to attach and mount the image.
mntimg_list_probe() {
    cat <<'EOF'
_mntimg_body="$(declare -f mntimg)"
eval "${_mntimg_body/mntimg/real_mntimg}"
mntimg() { printf 'mntimg with list %q\n' "$(< "$RSYNC_LIST")" >> "$STUB_LOG"; real_mntimg; }
EOF
}

# Fail unless the run left nothing behind: no loop device attached, no stub mount
# under the mount point and no mount point directory.
assert_torn_down() {
    local entry
    assert_loops_detached || return 1
    while IFS= read -r entry; do
        if [[ "$entry" == *" on $SCRIPT_MNT"* ]]; then
            printf 'still mounted: %s\n' "$entry" >&2
            return 1
        fi
    done < "$STUB_STATE/mounts"
    [ ! -e "$SCRIPT_MNT" ]
}

# Inside a condition errexit is off, so a bare assert_loops_detached would not end the function.
@test "assert_torn_down fails in a condition while a loop device is still attached" {
    "$STUB_BIN/losetup" -f --show -r --offset 0 --sizelimit 512 "$BATS_TEST_TMPDIR/pi.img" > /dev/null
    if assert_torn_down 2> /dev/null; then
        printf 'assert_torn_down passed with a loop device attached\n' >&2
        return 1
    fi
    "$STUB_BIN/losetup" -d /dev/loop0
    : > "$STUB_LOG"
}

# Fail unless the run unmounted each mount point exactly as often as it mounted it and
# detached exactly as many loop devices as it attached, with at least one of each, so
# no teardown step was skipped or repeated.
assert_teardown_once() {
    local line dir n attached=0 detached=0 rc=0
    local -A mounts=()
    while IFS= read -r line; do
        case "$line" in
            'mount '*' '*) dir="${line##* }"; mounts[$dir]=$(( ${mounts[$dir]:-0} + 1 )) ;;
            'umount '*) dir="${line#umount }"; mounts[$dir]=$(( ${mounts[$dir]:-0} - 1 )) ;;
            'losetup -f '*) attached=$((attached + 1)) ;;
            'losetup -d '*) detached=$((detached + 1)) ;;
        esac
    done < "$STUB_LOG"
    if (( attached == 0 || ${#mounts[@]} == 0 )); then
        printf 'the run mounted or attached nothing\n' >&2
        return 1
    fi
    if (( attached != detached )); then
        printf '%d loop devices attached, %d detached\n' "$attached" "$detached" >&2
        rc=1
    fi
    for dir in "${!mounts[@]}"; do
        n="${mounts[$dir]}"
        if (( n != 0 )); then
            printf '%s: mounts minus unmounts is %d\n' "$dir" "$n" >&2
            rc=1
        fi
    done
    return "$rc"
}

# Fail unless the stub log holds a line starting with FIRST, and fail if any later line
# runs one of the commands CMD..., each a command name or a name and its first argument.
refute_run_after() {
    refute_run_after_nth 1 "$@"
}

# refute_run_after counted from the Nth line starting with FIRST rather than the first.
refute_run_after_nth() {
    local nth="$1" first="$2" line cmd seen=0 rc=0
    shift 2
    while IFS= read -r line; do
        if (( seen >= nth )); then
            for cmd in "$@"; do
                if [[ "$line" == "$cmd" || "$line" == "$cmd "* ]]; then
                    printf 'ran after %s #%d: %s\n' "$first" "$nth" "$line" >&2
                    rc=1
                fi
            done
        elif [[ "$line" == "$first"* ]]; then
            seen=$((seen + 1))
        fi
    done < "$STUB_LOG"
    if (( seen < nth )); then
        printf 'fewer than %d lines starting with %s in the stub log\n' "$nth" "$first" >&2
        return 1
    fi
    return "$rc"
}

# Run the nightly command line against an existing image with a root rsync that sends
# signal $1 to its parent, the shell running main, as a host shutdown or a closed
# session would mid-copy. bash runs the trap once the rsync pipeline has finished.
signal_during_rsync() {
    mkdispatch rsync <<EOF
$RSYNC_VERSION_ARM
    *--dry-run*) printf '%s\\n' 'Total file size: 10,737,418,240 bytes' 'Total transferred file size: 9,904 bytes' ;;
    '-aHAX '*) kill -$1 "\$PPID" ;;
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
}

# stdin holds "y", so any read of it moves the offset assert_stdin_unread checks; nothing
# in a whole run may read it.
@test "The nightly command line checks the size of an existing image, backs it up, trims and verifies it, and logs the success line last" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    open_y_stdin
    nightly_run <&"$STDIN_FD"
    assert_stdin_unread
    [ "$status" -eq 0 ]
    assert_log INFO "Checking the size of $BATS_TEST_TMPDIR/pi.img"
    assert_log INFO "Image written and unmounted"
    assert_log INFO "[FSTRIM] $SCRIPT_MNT: 1 GiB (1073741824 bytes) trimmed"
    assert_log INFO "[RSYNC] total size is 3,912,447,018  speedup is 79,079.27"
    assert_log INFO "[RSYNC-BOOT] Number of regular files transferred: 1"
    assert_log INFO "Image $BATS_TEST_TMPDIR/pi.img passed verification"
    assert_log INFO "Wrote weekly copy $BATS_TEST_TMPDIR/pi.2000-01-08.img"
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
    [ -f "$BATS_TEST_TMPDIR/pi.2000-01-08.img" ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img.inprogress" ]
    refute_log "growing the image"
    assert_torn_down
    assert_teardown_once
    [ -e "$IB_LOCKFILE" ]
    assert_golden nightly-full
    assert_golden_log nightly-full
}

# The dry run counts the fixture's 3,912,447,018 bytes, 3732 MB, so partition 2 holds that, a tenth
# more (373 MB) and twice the reserve (8192 MB).
@test "-i creates the image at .partial, sized from what the copy will hold, and renames it into place, then backs it up to success" {
    create_run
    [ "$status" -eq 0 ]
    assert_log INFO "Creating initial image $BATS_TEST_TMPDIR/pi.img"
    assert_log INFO "Measuring what the root copy will hold"
    assert_log INFO "Root partition of the new image: 12297 MB"
    assert_log INFO "Initial image created successfully"
    refute_log "growing the image"
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
    [ -f "$BATS_TEST_TMPDIR/pi.img" ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img.partial" ]
    assert_torn_down
    assert_teardown_once
    assert_golden create-full
    assert_golden_log create-full
}

# The driver's mv records its call in the trace before the real mv runs, so the trace shows
# where the rename falls. The stale .partial holds text the truncate stub, which only creates a
# missing file, would leave in place. The table sfdisk writes is the host's, partition 2 without
# its size, and the new boot filesystem records partition 1's start.
@test "-i replaces a stale .partial, lays it out like the host's disk and renames it into place only after mkfs.ext4 and the loop detach" {
    use_driver <<'EOF'
mv() { local args; printf -v args ' %q' "$@"; printf 'mv%s\n' "$args" >> "$STUB_LOG"; command mv "$@"; }
EOF
    printf 'stale\n' > "$BATS_TEST_TMPDIR/pi.img.partial"
    create_run
    [ "$status" -eq 0 ]
    assert_text_equal "$(creation_trace)" "rsync -aHAX --one-file-system --dry-run --stats --exclude <TMP>/run/mnt --exclude /boot/firmware --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log --exclude=/srv/app/data.img / <TMP>/run/mnt/
df --output=used -B1 -- <ABOVE-TMP>
blockdev --getsize64 /dev/nvme0n1
losetup -j <TMP>/pi.img.partial
truncate -s 13433307136 <TMP>/pi.img.partial
chown root:root -- <TMP>/pi.img.partial
stat -c %u:%g:%a -- <TMP>/pi.img.partial
sfdisk --quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never <TMP>/pi.img.partial
partx -g -o START\\,SECTORS -n 1 <TMP>/pi.img.partial
losetup -f --show --offset 1048576 --sizelimit 536870912 <TMP>/pi.img.partial
blockdev --getsize64 /dev/loop0
mkfs.vfat -F32 -h 2048 -n bootfs /dev/loop0
partx -g -o START\\,SECTORS -n 2 <TMP>/pi.img.partial
losetup -f --show --offset 537919488 --sizelimit 12895370752 <TMP>/pi.img.partial
blockdev --getsize64 /dev/loop1
mkfs.ext4 -L rootfs /dev/loop1
losetup -d /dev/loop0
losetup -d /dev/loop1
udevadm settle --timeout=10
losetup -j <TMP>/pi.img.partial
mv -T -- <TMP>/pi.img.partial <TMP>/pi.img"
    assert_text_equal "$(< "$STUB_STATE/sfdisk-script")" "label: gpt
label-id: 5CA1AB1E-0000-4000-8000-000000000001
unit: sectors
first-lba: 34
sector-size: 512
start=        2048, size=     1048576, type=5CA1AB1E-0000-4000-8000-00000000000A, uuid=5CA1AB1E-0000-4000-8000-000000000002
start=     1050624, type=5CA1AB1E-0000-4000-8000-00000000000B, uuid=5CA1AB1E-0000-4000-8000-000000000003"
    [ -f "$BATS_TEST_TMPDIR/pi.img" ]
    [ ! -s "$BATS_TEST_TMPDIR/pi.img" ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img.partial" ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
}

@test "A failure inside -i's creation exits 1, detaches both loop devices and leaves only the .partial" {
    mkstub mkfs.ext4 1
    create_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Failed to create ROOT filesystem"
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_log INFO "Loop device /dev/loop0 removed"
    assert_log INFO "Loop device /dev/loop1 removed"
    refute_log "Initial image created successfully"
    [ ! -e "$BATS_TEST_TMPDIR/pi.img" ]
    [ -f "$BATS_TEST_TMPDIR/pi.img.partial" ]
    assert_loops_detached
    refute_run_after mkfs.ext4 truncate sfdisk 'losetup -f' mount rsync
}

@test "-i exits 1 before the truncate when a loop device still holds a .partial from an earlier run" {
    touch "$BATS_TEST_TMPDIR/pi.img.partial"
    "$STUB_BIN/losetup" -f --show -r --offset 0 --sizelimit 512 "$BATS_TEST_TMPDIR/pi.img.partial" > /dev/null
    : > "$STUB_LOG"
    create_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Loop device(s) /dev/loop0 still attached to $BATS_TEST_TMPDIR/pi.img.partial; refusing to attach or resize it"
    [ "$(script_log_count ERROR)" -eq 1 ]
    refute_run_after 'losetup -j' truncate 'sfdisk --quiet' 'losetup -f' 'losetup -d' mkfs.vfat mkfs.ext4 mount 'rsync -aHAX --numeric-ids'
    [ -e "$BATS_TEST_TMPDIR/pi.img.partial" ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img" ]
}

# The driver's cleanup appends a marker to the stub log before the real one runs, so
# the trace shows where the EXIT trap ran and anything it ran after. The verification's
# teardown, the image's sizes, the weekly copy and the free space on its disk are the run's last
# commands.
@test "On a good run cleanup runs once at exit and adds no command or log line after the run summary" {
    use_cleanup_marker
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 0 ]
    local -a trace
    mapfile -t trace < <(normalized_stub_log)
    assert_text_equal "$(printf '%s\n' "${trace[@]: -12}")" "udevadm settle --timeout=10
losetup -j <TMP>/pi.img
du -BM -- <TMP>/pi.img
du -BM --apparent-size -- <TMP>/pi.img
df --output=avail -B1 -- <TMP>
du -B1 -- <TMP>/pi.img
cp --sparse=always -- <TMP>/pi.img <TMP>/pi.2000-01-08.img.tmp
sync -- <TMP>/pi.2000-01-08.img.tmp
sync -- <TMP>
stat -c %u -- <TMP>/pi.2000-01-08.img
df --output=avail -BM -- <TMP>
cleanup"
    [ "$(grep -c '^cleanup$' "$STUB_LOG")" -eq 1 ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Image <TMP>/pi.img passed verification\n[INFO]  [TS] Wrote weekly copy <TMP>/pi.2000-01-08.img\n[INFO]  [TS] Run summary: total_s=<S> grow_s=<S> rsync_s=<S> trim_s=<S> verify_s=<S> generation_s=<S> grown_mb=0 free_mb=12950 trimmed_mb=2048 alloc_mb=4096 apparent_mb=31746 disk_free_mb=393216 freeze_s=<S> unfrozen=0\n[INFO]  [TS] Backup finished successfully' ]]
}

# The verification mounts the image again, read-only, and makes no mount point inside it.
@test "A run makes its run directory root's 0700 before anything mounts, mounts nosuid,nodev,noexec, gives the image's mount points 0755 and tmp 1777, and verifies read-only" {
    use_recording_driver
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log | grep -E '^(install|mkdir|chmod|mount) ')" "install -d -m 0700 -o root -g root <TMP>/run
mkdir -p <TMP>/run/mnt
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt
chmod 0600 -- <TMP>/image-backup.rsync.log
mkdir -p <TMP>/run/mnt
mount -o nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mkdir -p -m 0755 <TMP>/run/mnt/boot/firmware
mount -o nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot/firmware
mkdir -p -m 0755 <TMP>/run/mnt/dev <TMP>/run/mnt/lost+found <TMP>/run/mnt/media <TMP>/run/mnt/mnt <TMP>/run/mnt/proc <TMP>/run/mnt/run <TMP>/run/mnt/sys <TMP>/run/mnt/tmp
chmod 1777 <TMP>/run/mnt/tmp
mkdir -p <TMP>/run/mnt
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o ro\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot/firmware"
    [ -d "$IB_RUNDIR" ]
    assert_torn_down
}

# The stale list stands for one an earlier run left. The driver's mntimg records what the list
# holds as the backup is about to mount the image. A touch, or an rsync after the boot pass,
# would be a pass that copies directory times onto the image; only the verification's read-only
# mounts follow.
@test "A backup empties the rsync file list and makes it 0600 before it mounts, then runs one quiet root rsync with the script's excludes before the -o excludes, one quiet boot rsync and no rsync or touch after them" {
    use_recording_driver "$(mntimg_list_probe)"
    printf 'stale\n' > "$IB_RSYNC_LIST"
    touch "$BATS_TEST_TMPDIR/pi.img"
    run_script -o "--exclude=/srv/app/data.img" -o "--exclude=/srv/app/cache" \
        "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log | grep -E '^(chmod|mntimg|mount|rsync|touch) ')" "rsync --version
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt
rsync -aHAX --numeric-ids --one-file-system --dry-run --stats --exclude <TMP>/run/mnt --exclude /boot/firmware --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log --exclude=/srv/app/data.img --exclude=/srv/app/cache / <TMP>/run/mnt/
chmod 0600 -- <TMP>/image-backup.rsync.log
mntimg with list ''
mount -o nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot/firmware
rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --one-file-system --delete-delay --stats --log-file=<TMP>/image-backup.rsync.log --exclude <TMP>/run/mnt --exclude /boot/firmware --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log --exclude=/srv/app/data.img --exclude=/srv/app/cache / <TMP>/run/mnt/
chmod 1777 <TMP>/run/mnt/tmp
rsync -rt --delete --modify-window=2 --stats /boot/firmware/ <TMP>/run/mnt/boot/firmware/
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o ro\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot/firmware"
    assert_text_equal "$(< "$IB_RSYNC_LIST")" "$(< "$FIXTURE_DIR/rsync-list.txt")"
    assert_log INFO "[RSYNC] Number of regular files transferred: 3"
    assert_log INFO "[RSYNC-BOOT] Number of regular files transferred: 1"
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
}

# A missing directory keeps the list from being created; the driver's chmod then fails on the
# list alone, as on a filesystem that refuses the change. Only the size check's read-only mount
# and dry run come before.
@test "A backup that cannot empty the rsync file list or set it 0600 exits 1 with one error before anything mounts or copies" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    export IB_RSYNC_LIST="$BATS_TEST_TMPDIR/missing/image-backup.rsync.log"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Could not empty the rsync file list $IB_RSYNC_LIST"
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_log INFO "Checking the size of $BATS_TEST_TMPDIR/pi.img"
    refute_log "Backup finished successfully"
    [ "$(grep -E '^(mount -o|rsync -a)' "$STUB_LOG" | grep -cvE 'noload.* /dev/loop0 |--dry-run')" -eq 0 ]
    assert_loops_detached
    use_driver <<'EOF'
chmod() { if [[ "${@: -1}" == "$RSYNC_LIST" ]]; then return 1; fi; command chmod "$@"; }
EOF
    export IB_RSYNC_LIST="$BATS_TEST_TMPDIR/image-backup.rsync.log"
    rm "$SCRIPT_LOG"
    : > "$STUB_LOG"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Could not change the mode of $IB_RSYNC_LIST to 0600"
    [ "$(script_log_count ERROR)" -eq 1 ]
    refute_log "Backup finished successfully"
    [ "$(grep -E '^(mount -o|rsync -a)' "$STUB_LOG" | grep -cvE 'noload.* /dev/loop0 |--dry-run')" -eq 0 ]
    assert_loops_detached
}

# Print driver definitions that keep the dirty bit of the image's boot filesystem, the file
# $STUB_STATE/fat-dirty, as Linux does: a read-write mount of it at $BOOTMNT sets the bit, and its
# unmount clears it only when the mount found it clear.
dirty_bit_mounts() {
    cat <<'EOF'
mount() {
    command mount "$@" || return
    [[ "${*: -1}" == "$BOOTMNT" && ",$2," != *,ro,* ]] || return 0
    if [[ -e "$STUB_STATE/fat-dirty" ]]; then echo 1; else echo 0; fi > "$STUB_STATE/fat-found-dirty"
    : > "$STUB_STATE/fat-dirty"
}
umount() {
    command umount "$@" || return
    [[ "$1" == "$BOOTMNT" && -e "$STUB_STATE/fat-found-dirty" ]] || return 0
    [[ "$(< "$STUB_STATE/fat-found-dirty")" == 1 ]] || rm -f "$STUB_STATE/fat-dirty"
    rm -f "$STUB_STATE/fat-found-dirty"
}
EOF
}

# Write an fsck.fat stub that reads the dirty bit from $STUB_STATE/fat-dirty as dosfstools does:
# while it is set, -a clears it and exits 1, and -n exits 1 and changes nothing.
stub_dirty_fsck_fat() {
    mkdispatch fsck.fat <<'EOF'
    '-a /dev/loop'*|'-n /dev/loop'*)
        echo 'fsck.fat 4.2 (2021-01-31)'
        rc=0
        if [[ -e "$STUB_STATE/fat-dirty" ]]; then
            echo '0x41: Dirty bit is set. Fs was not properly unmounted and some data may be corrupt.'
            echo ' Automatically removing dirty bit.'
            if [[ "$1" == -a ]]; then
                rm -f "$STUB_STATE/fat-dirty"
                echo 'Performing changes.'
            else
                echo 'Leaving filesystem unchanged.'
            fi
            rc=1
        fi
        echo "$2: 41 files, 20000/130812 clusters"
        exit "$rc" ;;
EOF
}

# The bit is set before the first run, as a crash while a backup has the image mounted leaves it.
# Without the repair, the backup's own mount would keep the bit, and the verification would fail
# every run.
@test "A backup repairs the boot filesystem before its read-write mount: a dirty bit a crash left gives one WARN and a good run, and the next run is clean" {
    use_driver <<< "$(dirty_bit_mounts)"
    stub_dirty_fsck_fat
    : > "$STUB_STATE/fat-dirty"
    touch "$BATS_TEST_TMPDIR/pi.img"
    plain_run
    [ "$status" -eq 0 ]
    assert_log WARN "fsck.fat -a on partition 1 of $BATS_TEST_TMPDIR/pi.img returned 1 (errors found and corrected, or a fatal error)"
    [ "$(script_log_count WARN)" -eq 1 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    assert_log INFO "[FSCK-FAT] Performing changes."
    assert_text_equal "$(normalized_stub_log | grep -E '^(losetup -f|fsck\.fat|mount) ')" "losetup -f --show --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt
losetup -f --show --offset 1048576 --sizelimit 536870912 <TMP>/pi.img
losetup -f --show --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
fsck.fat -a /dev/loop0
mount -o nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot/firmware
losetup -f --show -r --offset 1048576 --sizelimit 536870912 <TMP>/pi.img
losetup -f --show -r --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
fsck.fat -n /dev/loop0
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o ro\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot/firmware"
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
    assert_text_equal "$(weekly_copies)" "pi.2000-01-08.img"
    [ ! -e "$STUB_STATE/fat-dirty" ]
    rm "$SCRIPT_LOG"
    plain_run
    [ "$status" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 0 ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
}

# Status 2 is a usage error, and 6 a device that fsck.fat cannot open.
@test "A boot repair that exits 2 or more ends the run with status 1 before anything mounts or copies, with the loop device detached and no weekly copy or success line" {
    local rc
    touch "$BATS_TEST_TMPDIR/pi.img"
    for rc in 2 6; do
        mkdispatch fsck.fat <<EOF
    '-a /dev/loop'*) exit $rc ;;
EOF
        rm -f "$SCRIPT_LOG"
        : > "$STUB_LOG"
        plain_run
        [ "$status" -eq 1 ]
        assert_log ERROR "fsck.fat -a on partition 1 of $BATS_TEST_TMPDIR/pi.img failed (exit $rc)"
        [ "$(script_log_count ERROR)" -eq 1 ]
        assert_log INFO "Loop device /dev/loop0 removed"
        assert_log INFO "Loop device /dev/loop1 removed"
        refute_log "Backup finished successfully"
        refute_run_after 'fsck.fat -a' mount rsync truncate sfdisk 'losetup -f'
        assert_torn_down
        assert_text_equal "$(weekly_copies)" ""
    done
}

# Each fails as for a caller that may not change the priority. A good run writes nothing to
# stderr, where their messages would otherwise show.
@test "A renice and an ionice that fail change nothing: the run logs and runs what the nightly golden holds and writes nothing to stdout or stderr" {
    mkdispatch renice <<'EOF'
    "-n 10 -p $PPID") echo "renice: failed to set priority for $PPID (process ID): Permission denied" >&2; exit 1 ;;
EOF
    mkdispatch ionice <<'EOF'
    "-c 2 -n 7 -p $PPID") echo 'ionice: ioprio_set failed: Operation not permitted' >&2; exit 1 ;;
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -z "$stderr" ]
    assert_text_equal "$(normalized_script_log)" "$(< "$GOLDEN_DIR/nightly-full.messages")"
    assert_text_equal "$(normalized_stub_log)" "$(< "$GOLDEN_DIR/nightly-full.trace")"
}

@test "An image of another owner or mode becomes root:root 0600 with one WARN before it is attached, and the run succeeds" {
    use_recording_driver
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_stat "$BATS_TEST_TMPDIR/pi.img" 1000 1000 644
    nightly_run
    [ "$status" -eq 0 ]
    assert_log WARN "Image $BATS_TEST_TMPDIR/pi.img has owner uid 1000, group gid 1000 and mode 644; setting it to root:root and 0600"
    [ "$(script_log_count WARN)" -eq 1 ]
    assert_text_equal "$(trace_before 'losetup -f' | grep -E '^(stat|chown|chmod) ')" "stat -c %u\ %a -- <TMP>
stat -c %u\ %a -- <ABOVE-TMP>
stat -c %h -- <TMP>/pi.img
stat -c %u:%g:%a -- <TMP>/pi.img
chown root:root -- <TMP>/pi.img
chmod 0600 -- <TMP>/pi.img
stat -c %u:%g:%a -- <TMP>/pi.img
stat -c %s -- <TMP>/pi.img"
    [ "$(grep -c '^chown ' "$STUB_LOG")" -eq 1 ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
}

# The no-op chown and the real chmod, which the stat stub does not see, behave as on a vfat disk
# mounted with the default options, which shows every file as root's with mode 755.
@test "An image whose filesystem keeps it from becoming root:root 0600 exits 75 before it is attached, with no weekly copy or success line" {
    mkdispatch chown <<'EOF'
    'root:root -- '*) ;;
EOF
    seed_fstype msdos
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_stat "$BATS_TEST_TMPDIR/pi.img" 0 0 755
    nightly_run
    [ "$status" -eq 75 ]
    assert_log ERROR "Image $BATS_TEST_TMPDIR/pi.img still has owner uid 0, group gid 0 and mode 755 after chown root:root and chmod 0600, so its msdos filesystem or that filesystem's mount options do not keep them; use a disk that stores Unix owners and modes, or mount this one with uid=0,gid=0 and fmask=0177,dmask=0077 for vfat or exFAT, or file_mode=0600,dir_mode=0700 for CIFS"
    [ "$(script_log_count ERROR)" -eq 1 ]
    refute_log "Backup finished successfully"
    refute_run_after chown truncate sfdisk 'losetup -f' mount rsync e2fsck cp
    assert_text_equal "$(weekly_copies)" ""
}

@test "-i exits 75 and leaves only the .partial when its filesystem keeps it from becoming root:root 0600" {
    mkdispatch chown <<'EOF'
    'root:root -- '*) ;;
EOF
    seed_fstype msdos
    seed_stat "$BATS_TEST_TMPDIR/pi.img.partial" 0 0 755
    create_run
    [ "$status" -eq 75 ]
    assert_log ERROR "Image $BATS_TEST_TMPDIR/pi.img.partial still has owner uid 0, group gid 0 and mode 755 after chown root:root and chmod 0600, so its msdos filesystem or that filesystem's mount options do not keep them; use a disk that stores Unix owners and modes, or mount this one with uid=0,gid=0 and fmask=0177,dmask=0077 for vfat or exFAT, or file_mode=0600,dir_mode=0700 for CIFS"
    [ "$(script_log_count ERROR)" -eq 1 ]
    refute_log "Backup finished successfully"
    refute_run_after chown sfdisk 'losetup -f' mkfs.vfat mkfs.ext4 mount rsync cp
    [ -f "$BATS_TEST_TMPDIR/pi.img.partial" ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img" ]
    assert_text_equal "$(weekly_copies)" ""
}

# In a setgid directory a new file takes the directory's group, here gid 100, which the chown
# replaces with root's.
@test "-i in a setgid image directory that root owns sets the .partial to root:root 0600 and the run succeeds" {
    seed_stat "$BATS_TEST_TMPDIR" 0 100 2750
    seed_stat "$BATS_TEST_TMPDIR/pi.img.partial" 0 100 600
    create_run
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log | grep -m 1 -A 2 '^truncate ')" "truncate -s 13433307136 <TMP>/pi.img.partial
chown root:root -- <TMP>/pi.img.partial
stat -c %u:%g:%a -- <TMP>/pi.img.partial"
    [ "$(script_log_count WARN)" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
}

# With -k copies already there, the finished image itself becomes the new weekly copy, by a hard
# link, and the oldest copy takes the image's name, so nothing is copied. The image holds "new"
# and the oldest copy "old".
@test "A run 7 days after the newest weekly copy with -k copies there keeps the image as the new one, makes the oldest the image, then removes all but the newest -k" {
    printf 'new\n' > "$BATS_TEST_TMPDIR/pi.img"
    seed_weekly_copies
    printf 'old\n' > "$BATS_TEST_TMPDIR/pi.1999-12-04.img"
    run_script -k 2 -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log | tail -n 6)" "[INFO]  [TS] Kept the finished image as weekly copy <TMP>/pi.2000-01-08.img; the oldest, <TMP>/pi.1999-12-04.img, is now <TMP>/pi.img, which the next run brings up to date
[INFO]  [TS] Removed weekly copy <TMP>/pi.1999-12-11.img, keeping the newest 2
[INFO]  [TS] Removed weekly copy <TMP>/pi.1999-12-18.img, keeping the newest 2
[INFO]  [TS] Removed weekly copy <TMP>/pi.1999-12-25.img, keeping the newest 2
[INFO]  [TS] Run summary: total_s=<S> grow_s=<S> rsync_s=<S> trim_s=<S> verify_s=<S> generation_s=<S> grown_mb=0 free_mb=12950 trimmed_mb=2048 alloc_mb=4096 apparent_mb=31746 disk_free_mb=393216 freeze_s=<S> unfrozen=0
[INFO]  [TS] Backup finished successfully"
    assert_text_equal "$(weekly_copies)" $'pi.2000-01-01.img\npi.2000-01-08.img'
    [ "$(< "$BATS_TEST_TMPDIR/pi.2000-01-08.img")" = new ]
    [ "$(< "$BATS_TEST_TMPDIR/pi.img")" = old ]
    [ "$(stat -c %h -- "$BATS_TEST_TMPDIR/pi.img")" -eq 1 ]
    [ "$(grep -c '^cp ' "$STUB_LOG")" -eq 0 ]
}

# On the same recycle night the run summary's sizes are those of the image the run backed up, now
# the weekly copy, not of the oldest copy that took its name. du reports 5120 MB and 40960 MB for
# a file holding "new" and 1024 MB and 9216 MB for any other.
@test "On a night that recycles the oldest weekly copy, the run summary's alloc_mb and apparent_mb are the backed-up image's" {
    printf 'new\n' > "$BATS_TEST_TMPDIR/pi.img"
    seed_weekly_copies
    printf 'old\n' > "$BATS_TEST_TMPDIR/pi.1999-12-04.img"
    mkdispatch du <<'EOF'
    '-B1 -- '*) printf '%s\t%s\n' 4294967296 "$3" ;;
    '-BM -- '*) if [[ "$(< "$3")" == new ]]; then printf '%s\t%s\n' 5120M "$3"; else printf '%s\t%s\n' 1024M "$3"; fi ;;
    '-BM --apparent-size -- '*) if [[ "$(< "$4")" == new ]]; then printf '%s\t%s\n' 40960M "$4"; else printf '%s\t%s\n' 9216M "$4"; fi ;;
EOF
    run_script -k 2 -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    [ "$(< "$BATS_TEST_TMPDIR/pi.img")" = old ]
    [[ "$(normalized_script_log)" == *" alloc_mb=5120 apparent_mb=40960 disk_free_mb=393216 freeze_s=<S> unfrozen=0"$'\n[INFO]  [TS] Backup finished successfully' ]]
}

@test "A weekly copy that does not fit logs an ERROR, copies nothing and withholds the success line" {
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '  Avail' 1048576 ;;
    '--output=avail -BM -- '*) printf '%s\n' '  Avail' 1M ;;
    '--output=size,used -B1 -- '*) printf '%s\n' '   1B-blocks        Used' '2097152 1048576' ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "No room for a weekly copy: $BATS_TEST_TMPDIR has 1048576 bytes free, less than 105% of the 4294967296 bytes $BATS_TEST_TMPDIR/pi.img occupies"
    assert_log ERROR "Backup completed with 1 error(s); withholding the success line"
    [ "$(script_log_count ERROR)" -eq 2 ]
    refute_log "Backup finished successfully"
    [ "$(grep -c '^cp ' "$STUB_LOG")" -eq 0 ]
    assert_text_equal "$(weekly_copies)" ""
    assert_torn_down
}

# The first driver's size_image only logs an error, as a step that fails without stopping the
# run does. The five copies are more than the default -k 3 keeps. after_trim counts the rotation's
# commands, not the df and du of the size check before the copy or of the run summary.
@test "A run that logged an error, or one with -k 0, makes and removes no weekly copy" {
    local copies rotation='^(df --output=avail -B1 |du -B1 |cp |stat -c %u -- )'
    after_trim() { awk '/^fstrim /{ seen = 1 } seen' "$STUB_LOG"; }
    use_driver <<'EOF'
size_image() { error "Size check failed under test"; }
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_weekly_copies
    copies="$(weekly_copies)"
    nightly_run
    [ "$status" -eq 1 ]
    grep -q '^fstrim ' "$STUB_LOG"
    assert_log ERROR "Backup completed with 1 error(s); withholding the success line"
    refute_log "Backup finished successfully"
    [ "$(after_trim | grep -cE "$rotation")" -eq 0 ]
    assert_text_equal "$(weekly_copies)" "$copies"
    # Kept, because the image did not pass its check without an error.
    [ -e "$BATS_TEST_TMPDIR/pi.img.inprogress" ]
    export SCRIPT="$REPO_DIR/image-backup"
    rm "$SCRIPT_LOG" "$BATS_TEST_TMPDIR/pi.img.inprogress"
    : > "$STUB_LOG"
    run_script -k 0 -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    grep -q '^fstrim ' "$STUB_LOG"
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Image <TMP>/pi.img passed verification\n[INFO]  [TS] Run summary: '*$'\n[INFO]  [TS] Backup finished successfully' ]]
    [ "$(after_trim | grep -cE "$rotation")" -eq 0 ]
    assert_text_equal "$(weekly_copies)" "$copies"
}

# A reserve as large as -g allows makes the grow pass the host's 500 GB disk. The refused grow
# changes nothing, so the next run has nothing to recover.
@test "A grow refused at the host's disk is one ERROR that withholds the success line, and the run's marker still goes once the image passes its check" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    run_script -g 1048576 -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 1 ]
    assert_log ERROR "The root filesystem of $BATS_TEST_TMPDIR/pi.img has 8192 MB free, less than the reserve of 1048576 MB, but growing the image by 2088960 MB would make it larger than the host's disk /dev/nvme0n1 (500107862016 bytes), which it could then not be restored to; not growing it"
    assert_log ERROR "Backup completed with 1 error(s); withholding the success line"
    [ "$(script_log_count ERROR)" -eq 2 ]
    assert_log INFO "Image $BATS_TEST_TMPDIR/pi.img passed verification"
    refute_log "Backup finished successfully"
    [ "$(grep -c '^truncate ' "$STUB_LOG")" -eq 0 ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img.inprogress" ]
    assert_torn_down
}

@test "A root rsync that exits 23 err_exits, tears the image down once, exits 1 and withholds the success line" {
    stub_rsync 23
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log WARN "[RSYNC] rsync error: some files/attrs were not transferred (see previous errors) (code 23) at main.c(1338) [sender=3.2.7]"
    assert_log ERROR "Rsync backup failed (exit 23)"
    assert_log INFO "Unmounted image and cleaned mount points"
    refute_log "[FSTRIM]"
    refute_log "Backup finished successfully"
    assert_torn_down
    assert_teardown_once
    [ -e "$IB_LOCKFILE" ]
    assert_golden rsync23
    assert_golden_log rsync23
}

@test "A SIGTERM during the root rsync exits 143 with one SIGTERM error and tears the image down once" {
    signal_during_rsync TERM
    [ "$status" -eq 143 ]
    assert_log ERROR "Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop)."
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_log INFO "Unmounted image and cleaned mount points"
    refute_log "Image written and unmounted"
    refute_log "Backup finished successfully"
    assert_torn_down
    assert_teardown_once
    [ -e "$IB_LOCKFILE" ]
}

# The sleep that opens umount_safe, here run by cleanup, sends both signals to the shell
# running main; ignored, they leave the err_exit's status and the teardown untouched.
@test "A TERM and a HUP that arrive while cleanup tears down change neither the exit status nor the teardown" {
    stub_rsync 23
    mkdispatch sleep <<'EOF'
    2) kill -TERM "$PPID"; kill -HUP "$PPID" ;;
    0.2) ;;
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Rsync backup failed (exit 23)"
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_log INFO "Unmounted image and cleaned mount points"
    [ "$(grep -c '^sleep 2$' "$STUB_LOG")" -eq 1 ]
    assert_torn_down
    assert_teardown_once
}

@test "A SIGHUP during the root rsync exits 129 with one SIGHUP error and tears the image down once" {
    signal_during_rsync HUP
    [ "$status" -eq 129 ]
    assert_log ERROR "Backup aborted: received SIGHUP (hangup -- the session that started the run went away)."
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_log INFO "Unmounted image and cleaned mount points"
    refute_log "Image written and unmounted"
    refute_log "Backup finished successfully"
    assert_torn_down
    assert_teardown_once
}

# The losetup stub, like the kernel, keeps a device listed after -d while it is mounted, so
# cleanup's detach also fails. The size check's own unmount, the first, succeeds.
@test "An unmount that fails after the backup exits 1 before the verification, keeping the marker" {
    mv -- "$STUB_BIN/umount" "$STUB_BIN/umount-first"
    _stub_write umount <<'EOF'
[[ -e "$STUB_STATE/umount-first" ]] || { : > "$STUB_STATE/umount-first"; STUB_LOG=/dev/null exec "$STUB_BIN/umount-first" "$@"; }
exit 32
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Could not unmount BOOT at $SCRIPT_MNT/boot/firmware"
    assert_log ERROR "Still mounted at $SCRIPT_MNT; leaving the mount points rather than deleting through them"
    assert_log ERROR "Could not unmount the image after the backup"
    assert_log ERROR "Teardown at exit left the image mounted at $SCRIPT_MNT"
    assert_log ERROR "Loop device /dev/loop0 still attached to $BATS_TEST_TMPDIR/pi.img after detaching it"
    assert_log ERROR "Loop device /dev/loop1 still attached to $BATS_TEST_TMPDIR/pi.img after detaching it"
    assert_log ERROR "Teardown at exit left loop device(s) /dev/loop0 /dev/loop1 attached to $BATS_TEST_TMPDIR/pi.img"
    refute_log "Image written and unmounted"
    refute_log "Backup finished successfully"
    refute_run_after_nth 2 'umount ' 'losetup -f' e2fsck resize2fs truncate sfdisk sgdisk
    [ -d "$SCRIPT_MNT" ]
    [ -e "$BATS_TEST_TMPDIR/pi.img.inprogress" ]
}

# The size check attaches partition 2 alone, and its detach is the first.
@test "A loop device still listed after the size check's detach exits 1 before the backup attaches, mounts or copies" {
    seed_sticky_detach 1
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Loop device /dev/loop0 still attached to $BATS_TEST_TMPDIR/pi.img after detaching it"
    assert_log ERROR "Could not detach partition 2 of $BATS_TEST_TMPDIR/pi.img after checking its size"
    assert_log ERROR "Teardown at exit left loop device(s) /dev/loop0 attached to $BATS_TEST_TMPDIR/pi.img"
    refute_log "Starting backup to $BATS_TEST_TMPDIR/pi.img"
    refute_run_after 'losetup -d' 'losetup -f' mount rsync truncate sfdisk e2fsck resize2fs
}

# The backup's detaches are the second and third; the unmount itself succeeds, so the run must
# blame the loop devices rather than report the image as still mounted.
@test "A loop device still listed after the backup's unmount exits 1 as a detach failure before the verification" {
    seed_sticky_detach 2
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log INFO "Unmounted image and cleaned mount points"
    assert_log ERROR "Loop device /dev/loop0 still attached to $BATS_TEST_TMPDIR/pi.img after detaching it"
    assert_log ERROR "Loop device /dev/loop1 still attached to $BATS_TEST_TMPDIR/pi.img after detaching it"
    assert_log ERROR "Could not detach the loop devices after the backup"
    assert_log ERROR "Teardown at exit left loop device(s) /dev/loop0 /dev/loop1 attached to $BATS_TEST_TMPDIR/pi.img"
    refute_log "Could not unmount the image after the backup"
    refute_log "Teardown at exit left the image mounted at $SCRIPT_MNT"
    refute_log "Image written and unmounted"
    refute_run_after_nth 2 'losetup -d' 'losetup -f' mount truncate sfdisk e2fsck resize2fs
}

@test "A stale mount that survives umount exits 1 before the size check" {
    mkdir -p "$SCRIPT_MNT"
    seed_mount /dev/loop5p2 "$SCRIPT_MNT" ext4
    mkstub umount 32
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Could not release stale mount at $SCRIPT_MNT"
    assert_log ERROR "Mounts remain under $SCRIPT_MNT; leaving the directory rather than deleting through them"
    assert_log ERROR "Could not release what an earlier run left mounted or attached; refusing to touch $BATS_TEST_TMPDIR/pi.img"
    refute_log "Checking the size of $BATS_TEST_TMPDIR/pi.img"
    refute_run_after 'sfdisk --disk-id' truncate 'sfdisk --quiet' 'losetup -f'
    [ -d "$SCRIPT_MNT" ]
}

# losetup -d on a device whose partition is still mounted sets autoclear and exits 0,
# leaving the device listed; this losetup behaves that way for /dev/loop7.
@test "A stale loop device still listed after its detach exits 1 before the size check" {
    mkdispatch losetup <<'EOF'
    '-j '*) printf '/dev/loop7: []: (%s)\n' "$2" ;;
    '-d /dev/loop7') ;;
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 1 ]
    assert_log WARN "Detaching stale loop device /dev/loop7 backed by $BATS_TEST_TMPDIR/pi.img"
    assert_log ERROR "Stale loop device(s) /dev/loop7 still attached to $BATS_TEST_TMPDIR/pi.img after detach"
    assert_log ERROR "Could not release what an earlier run left mounted or attached; refusing to touch $BATS_TEST_TMPDIR/pi.img"
    refute_log "Checking the size of $BATS_TEST_TMPDIR/pi.img"
    refute_run_after 'sfdisk --disk-id' truncate 'sfdisk --quiet' 'losetup -f'
    [ "$(grep -c '^losetup -d /dev/loop7$' "$STUB_LOG")" -eq 1 ]
}

# Fail, naming each offender, if the stub log holds an rsync, chown, truncate, cp, sgdisk, e2fsck
# or fsck.fat other than a version query, sgdisk -v or a check with -n, or an attach or mount that
# is not read-only.
refute_verify_writes() {
    local line rc=0
    while IFS= read -r line; do
        case "$line" in
            'rsync --version'|'sgdisk --version'|'sgdisk -v '*|'e2fsck -V'|'e2fsck -fn '*|'fsck.fat -n '*) ;;
            'losetup -f --show -r --offset '*|'mount -o ro\,'*) ;;
            rsync*|chown*|truncate*|cp*|sgdisk*|e2fsck*|fsck.fat*|'losetup -f'*|'mount '*)
                printf 'a --verify run ran: %s\n' "$line" >&2
                rc=1 ;;
        esac
    done < "$STUB_LOG"
    return "$rc"
}

# Start a table case for a backup whose verification is to fail: fresh stubs and stub state as
# setup makes them, the image's filesystems seeded as a good backup leaves them, an existing image
# and no log or weekly copy. The case then breaks one thing before expect_verify_failure.
new_verify_case() {
    CASE_N=$(( ${CASE_N:-0} + 1 ))
    stub_init
    stub_host
    stub_rsync 0
    seed_image_fs
    rm -f "$SCRIPT_LOG" "$BATS_TEST_TMPDIR"/pi.*
    touch "$BATS_TEST_TMPDIR/pi.img"
}

# Run a backup with no option but the image's path, and fail, naming the case, unless it exits 1
# with MESSAGE as one of exactly two ERRORs, the error gate's the other and last, and the summary
# line just before it; makes no weekly copy; leaves nothing attached or mounted; and keeps the
# stubs and the log contract clean.
expect_verify_failure() {
    local message="$1"
    plain_run
    if [[ "$status" -ne 1 ]] || ! assert_log ERROR "$message" \
        || [[ "$(script_log_count ERROR)" -ne 2 ]] \
        || [[ "$(normalized_script_log | tail -n 2)" != "[INFO]  [TS] Run summary: "*$'\n[ERROR] [TS] Backup completed with 1 error(s); withholding the success line' ]] \
        || [[ -n "$(weekly_copies)" ]] || ! assert_torn_down || ! assert_clean_run; then
        printf 'case %d (%s): exit status %s\n' "$CASE_N" "$message" "$status" >&2
        return 1
    fi
}

# The image belongs to another user and the rsync file list holds what an earlier backup wrote;
# a backup would change both.
@test "--verify checks an existing image read-only after the same gates as a backup, logs Verify finished successfully last and changes nothing" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    seed_stat "$BATS_TEST_TMPDIR/pi.img" 1000 1000 644
    printf 'earlier\n' > "$IB_RSYNC_LIST"
    run_script --verify "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Image <TMP>/pi.img passed verification\n[INFO]  [TS] Verify finished successfully' ]]
    refute_log "Backup finished successfully"
    [ "$(grep -c 'Run summary:' "$SCRIPT_LOG")" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 0 ]
    [ "$(< "$IB_RSYNC_LIST")" = earlier ]
    [ "$(grep -c '^stat -c %u:%g:%a -- ' "$STUB_LOG")" -eq 0 ]
    refute_verify_writes
    assert_torn_down
    assert_teardown_once
    [ -e "$IB_LOCKFILE" ]
    assert_golden verify
    assert_golden_log verify
}

# The fstab names / by the UUID of the host's root filesystem, which the image does not share.
# The driver records every mkdir, chmod and touch.
@test "--verify exits 1 with its own error line when a check fails, and makes no change but its mount point" {
    use_recording_driver
    touch "$BATS_TEST_TMPDIR/pi.img"
    image_fs 2
    printf '%s\n' 'UUID=5ca1ab1e-0000-4000-8000-000000000004 / ext4 defaults 0 1' \
        'PARTUUID=5ca1ab1e-0000-4000-8000-000000000002 /boot/firmware vfat defaults 0 2' \
        > "$IMAGE_FS/etc/fstab"
    run_script --verify "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 1 ]
    assert_log ERROR "The image's /etc/fstab mounts / from UUID=5ca1ab1e-0000-4000-8000-000000000004, which is not its partition 2"
    [ "$(script_log_count ERROR)" -eq 2 ]
    [[ "$(normalized_script_log)" == *$'\n[ERROR] [TS] Verify completed with 1 error(s)' ]]
    refute_log "Verify finished successfully"
    refute_log "Backup finished successfully"
    [ "$(grep -c 'Run summary:' "$SCRIPT_LOG")" -eq 0 ]
    assert_text_equal "$(normalized_stub_log | grep -E '^(mkdir|chmod|touch) ')" "mkdir -p <TMP>/run/mnt"
    refute_verify_writes
    assert_torn_down
}

@test "A backup whose verification finds a bad partition table, PARTUUID, filesystem or loop device size exits 1 after the summary line, with no weekly copy or success line" {
    local version
    printf -v version '%q' "$FIXTURE_DIR/sgdisk-version.txt"
    new_verify_case
    mkdispatch sgdisk <<EOF
    --version) cat $version ;;
    '-v '*) echo 'Identified 1 problems!' ;;
    *) echo 'The operation has completed successfully.' ;;
EOF
    expect_verify_failure "sgdisk -v did not report 'No problems found' for $BATS_TEST_TMPDIR/pi.img (status 0)"

    new_verify_case
    stub_sfdisk "'--part-uuid '*'/pi.img 2') echo 5ca1ab1e-0000-4000-8000-000000000007 ;;"
    expect_verify_failure "Partition 2 of $BATS_TEST_TMPDIR/pi.img has PARTUUID '5ca1ab1e-0000-4000-8000-000000000007', not the host's root PARTUUID 5ca1ab1e-0000-4000-8000-000000000003"

    new_verify_case
    printf -v version '%q' "$FIXTURE_DIR/e2fsck-version.txt"
    mkdispatch e2fsck <<EOF
    -V) cat $version >&2 ;;
    '-fn -E no_optimize_extents '*) exit 4 ;;
    *) ;;
EOF
    expect_verify_failure "e2fsck -n on partition 2 of $BATS_TEST_TMPDIR/pi.img returned 4 (errors found, or an operational failure)"

    # The backup's repair finds nothing to change.
    new_verify_case
    mkdispatch fsck.fat <<'EOF'
    '-a /dev/loop'*) ;;
    '-n /dev/loop'*) exit 1 ;;
EOF
    expect_verify_failure "fsck.fat -n on partition 1 of $BATS_TEST_TMPDIR/pi.img returned 1 (errors found, or an operational failure)"

    new_verify_case
    # Right for the size check's and the backup's attaches; the verification's partition 2 is
    # one sector short.
    mkdispatch blockdev <<'EOF'
    '--getsize64 /dev/loop0')
        if [[ -e "$STUB_STATE/attached-once" ]]; then echo 536870912; else : > "$STUB_STATE/attached-once"; echo 45634027520; fi ;;
    '--getsize64 /dev/loop1')
        if [[ -e "$STUB_STATE/verify-attach" ]]; then echo 45634027008; else : > "$STUB_STATE/verify-attach"; echo 45634027520; fi ;;
EOF
    expect_verify_failure "Loop device /dev/loop1 for partition 2 of $BATS_TEST_TMPDIR/pi.img has size '45634027008', not the partition's 45634027520 bytes"
}

@test "A backup whose verification finds a boot file or kernel missing or empty, or a cmdline.txt without the image's root, exits 1 after the summary line, with no weekly copy or success line" {
    new_verify_case
    image_fs 1
    : > "$IMAGE_FS/config.txt"
    expect_verify_failure "The image's boot partition has no config.txt, or an empty one"

    new_verify_case
    image_fs 1
    : > "$IMAGE_FS/cmdline.txt"
    expect_verify_failure "The image's boot partition has no cmdline.txt, or an empty one"

    new_verify_case
    image_fs 1
    rm "$IMAGE_FS/kernel8.img"
    expect_verify_failure "The image's boot partition has no kernel*.img"

    new_verify_case
    image_fs 1
    printf '%s\n' 'console=tty1 root=PARTUUID=5ca1ab1e-0000-4000-8000-000000000002 rootwait' > "$IMAGE_FS/cmdline.txt"
    expect_verify_failure "The image's cmdline.txt gives root=PARTUUID=5ca1ab1e-0000-4000-8000-000000000002, which is not its partition 2"

    new_verify_case
    image_fs 1
    printf '%s\n' 'console=tty1 rootwait' > "$IMAGE_FS/cmdline.txt"
    expect_verify_failure "The image's cmdline.txt has no root= parameter"
}

# -i gives the image's filesystems new UUIDs, so a host whose fstab mounts / by UUID gets an
# image that cannot boot.
@test "A backup whose verification finds the image's fstab mounting / or the boot partition from another filesystem, or no line for /, exits 1 after the summary line, with no weekly copy or success line" {
    new_verify_case
    image_fs 2
    printf '%s\n' 'UUID=5ca1ab1e-0000-4000-8000-000000000004 / ext4 defaults 0 1' \
        'PARTUUID=5ca1ab1e-0000-4000-8000-000000000002 /boot/firmware vfat defaults 0 2' > "$IMAGE_FS/etc/fstab"
    expect_verify_failure "The image's /etc/fstab mounts / from UUID=5ca1ab1e-0000-4000-8000-000000000004, which is not its partition 2"

    new_verify_case
    image_fs 2
    printf '%s\n' 'PARTUUID=5ca1ab1e-0000-4000-8000-000000000003 / ext4 defaults 0 1' \
        'PARTUUID=5ca1ab1e-0000-4000-8000-000000000003 /boot/firmware vfat defaults 0 2' > "$IMAGE_FS/etc/fstab"
    expect_verify_failure "The image's /etc/fstab mounts /boot/firmware from PARTUUID=5ca1ab1e-0000-4000-8000-000000000003, which is not its partition 1"

    new_verify_case
    image_fs 2
    printf '%s\n' 'PARTUUID=5ca1ab1e-0000-4000-8000-000000000002 /boot/firmware vfat defaults 0 2' > "$IMAGE_FS/etc/fstab"
    expect_verify_failure "The image's /etc/fstab has no line for /"
}

# A WARN alone leaves the run good.
@test "A backup whose image lacks the running kernel's modules logs one WARN and succeeds with its weekly copy" {
    image_fs 2
    rm -r "$IMAGE_FS/lib/modules/6.1.0-rpi7-rpi-v8"
    touch "$BATS_TEST_TMPDIR/pi.img"
    plain_run
    [ "$status" -eq 0 ]
    assert_log WARN "The image has no /lib/modules/6.1.0-rpi7-rpi-v8 for the running kernel"
    [ "$(script_log_count WARN)" -eq 1 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    assert_text_equal "$(weekly_copies)" "pi.2000-01-08.img"
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
}

# The driver's check_fstab ends the run while both partitions are attached and mounted read-only:
# first through err_exit, then with a TERM to the shell running main, as a host shutdown sends.
@test "An err_exit or a SIGTERM during the verification tears down both read-only mounts and loop devices through cleanup, with no summary, weekly copy or success line" {
    use_driver <<'EOF'
check_fstab() { err_exit "Stopped under test"; }
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    plain_run
    [ "$status" -eq 1 ]
    assert_log ERROR "Stopped under test"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Unmounted image and cleaned mount points\n[INFO]  [TS] Loop device /dev/loop0 removed\n[INFO]  [TS] Loop device /dev/loop1 removed' ]]
    [ "$(grep -c 'Run summary:' "$SCRIPT_LOG")" -eq 0 ]
    assert_text_equal "$(weekly_copies)" ""
    assert_torn_down
    assert_teardown_once
    use_driver <<'EOF'
check_fstab() { kill -TERM "$$"; }
EOF
    rm "$SCRIPT_LOG"
    : > "$STUB_LOG"
    plain_run
    [ "$status" -eq 143 ]
    assert_log ERROR "Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop)."
    [ "$(script_log_count ERROR)" -eq 1 ]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Unmounted image and cleaned mount points\n[INFO]  [TS] Loop device /dev/loop0 removed\n[INFO]  [TS] Loop device /dev/loop1 removed' ]]
    [ "$(grep -c 'Run summary:' "$SCRIPT_LOG")" -eq 0 ]
    assert_text_equal "$(weekly_copies)" ""
    assert_torn_down
    assert_teardown_once
}

# Each step of the driver moves $SECONDS on by a known amount once the real step has run, so
# each duration on the summary line is that amount plus the seconds the step itself took, far
# fewer than 1000. With -k 0 no weekly copy is made, so its step takes 0.
# The root rsync runs through run_logged, and the trim is two calls of trim_fs.
@test "A backup logs one run summary line just before the success line, with the seconds of the run and of each step and the sizes in MB, keys in a fixed order" {
    local re='^\[INFO\]  \[[^]]+\] Run summary: total_s=([0-9]+) grow_s=([0-9]+) rsync_s=([0-9]+) trim_s=([0-9]+) verify_s=([0-9]+) generation_s=([0-9]+) grown_mb=0 free_mb=12950 trimmed_mb=2048 alloc_mb=4096 apparent_mb=31746 disk_free_mb=393216 freeze_s=0 unfrozen=0$'
    local -a log_lines seconds
    use_driver <<'EOF'
for _step in size_image run_logged trim_fs verify_image rotate_generations; do
    eval "real_$(declare -f "$_step")"
done
size_image() { real_size_image; SECONDS=$((SECONDS + 1000)); }
run_logged() { local rc; real_run_logged "$@"; rc=$?; [[ "$1" == RSYNC ]] && SECONDS=$((SECONDS + 2000)); return "$rc"; }
trim_fs() { real_trim_fs "$@"; SECONDS=$((SECONDS + 1500)); }
verify_image() { real_verify_image; SECONDS=$((SECONDS + 4000)); }
rotate_generations() { real_rotate_generations; SECONDS=$((SECONDS + 5000)); }
EOF
    touch "$BATS_TEST_TMPDIR/pi.img"
    nightly_run
    [ "$status" -eq 0 ]
    [ "$(grep -c 'Run summary:' "$SCRIPT_LOG")" -eq 1 ]
    mapfile -t log_lines < "$SCRIPT_LOG"
    [[ "${log_lines[-1]}" == *'] Backup finished successfully' ]]
    [[ "${log_lines[-2]}" =~ $re ]]
    seconds=("${BASH_REMATCH[@]:1}")
    [ "$(( seconds[0] / 1000 )) $(( seconds[1] / 1000 )) $(( seconds[2] / 1000 )) $(( seconds[3] / 1000 )) $(( seconds[4] / 1000 )) $(( seconds[5] / 1000 ))" = "15 1 2 3 4 5" ]
    (( seconds[0] >= seconds[1] + seconds[2] + seconds[3] + seconds[4] + seconds[5] ))
    rm "$SCRIPT_LOG"
    run_script -k 0 -o "--exclude=/srv/app/data.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    mapfile -t log_lines < "$SCRIPT_LOG"
    [[ "${log_lines[-2]}" =~ $re ]]
    [ "${BASH_REMATCH[6]}" = 0 ]
    [ "$(( BASH_REMATCH[5] / 1000 ))" = 4 ]
}
