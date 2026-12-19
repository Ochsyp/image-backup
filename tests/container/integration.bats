#!/usr/bin/env bats
# -------------------------------------------------------
# Container tests with loop devices
#
# Runs in the privileged bookworm container of ci/bookworm. Attaches loop devices at an offset of
# a small image, as image-backup does, mounts ext4 and vfat filesystems from them and has
# fsfreeze hold a writer. Then runs the script's own attach, detach and verify functions on real
# loops: verify_image must pass a good image without changing it and fail an unfinished grow and
# a damaged ext4, each with an ERROR and a full teardown; copy_frozen must copy a clean file image
# from under a writer, and its watchdog must thaw on time even when the run is killed. Each test starts from its own image and
# touches only the devices it attached.
# -------------------------------------------------------

load container

BATS_TEST_TIMEOUT=120

setup() {
    container_only
    privileged_only
    ensure_loop_nodes
    IMAGE="$BATS_TEST_TMPDIR/disk.img"
    MNT="$BATS_TEST_TMPDIR/mnt"
    make_gpt "$IMAGE" 64 32
}

# Thaw first: a frozen filesystem blocks the writer and the unmount. Bats runs teardown without
# errexit, so each step's failure is collected and returned; outside the container, where setup
# skipped or failed, it touches nothing.
teardown() {
    local rc=0
    in_test_container || return 0
    unmount_mounted || rc=1
    detach_attached || rc=1
    release_script_leftovers || rc=1
    return "$rc"
}

# Wait up to 5 s for the size of file $1 to pass $2 bytes.
wait_for_size_above() {
    local i
    for (( i = 0; i < 50; i++ )); do
        if (( $(stat --format %s "$1") > $2 )); then return 0; fi
        sleep 0.1
    done
    return 1
}

@test "A read-only and a read-write loop attach at an offset of the image" {
    local rw ro offset size ro_flag
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    rw=$LOOP
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" ro
    ro=$LOOP
    [ "$rw" != "$ro" ]
    read -r offset size ro_flag < <(losetup --list --noheadings --output OFFSET,SIZELIMIT,RO "$rw")
    [ "$offset" -eq "$PART_OFFSET" ]
    [ "$size" -eq "$PART_SIZE" ]
    [ "$ro_flag" = 0 ]
    read -r offset size ro_flag < <(losetup --list --noheadings --output OFFSET,SIZELIMIT,RO "$ro")
    [ "$offset" -eq "$PART_OFFSET" ]
    [ "$size" -eq "$PART_SIZE" ]
    [ "$ro_flag" = 1 ]
    [ "$(blockdev --getsize64 "$rw")" -eq "$PART_SIZE" ]
    printf 'ib-5ca1ab1e' | dd of="$rw" bs=1 conv=notrunc status=none
    sync "$rw"
    # udev may have read the read-only device when it appeared; drop that stale cache first.
    blockdev --flushbufs "$ro"
    [ "$(dd if="$ro" bs=1 count=11 status=none)" = ib-5ca1ab1e ]
    [ "$(dd if="$IMAGE" bs=1 skip="$PART_OFFSET" count=11 status=none)" = ib-5ca1ab1e ]
    run dd if=/dev/zero of="$ro" bs=512 count=1 status=none
    [ "$status" -ne 0 ]
}

@test "An ext4 filesystem on a read-write offset loop mounts, and mounts read-only from another loop" {
    local rw ro
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    rw=$LOOP
    mkfs.ext4 -q -F -L rootfs "$rw"
    mount_tracked "$rw" "$MNT"
    printf 'ext4 5ca1ab1e\n' > "$MNT/file"
    unmount_mounted
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" ro
    ro=$LOOP
    mount_tracked "$ro" "$MNT" -o ro
    [ "$(< "$MNT/file")" = 'ext4 5ca1ab1e' ]
    run touch "$MNT/other"
    [ "$status" -ne 0 ]
    [ "$(findmnt --noheadings --output FSTYPE "$MNT")" = ext4 ]
}

@test "A vfat filesystem on a read-write offset loop mounts, and mounts read-only from another loop" {
    local rw ro
    part_range "$IMAGE" 1
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    rw=$LOOP
    mkfs.vfat -F 32 -n BOOTFS -i 5CA1AB1E "$rw" > /dev/null
    mount_tracked "$rw" "$MNT"
    printf 'vfat 5ca1ab1e\n' > "$MNT/file"
    unmount_mounted
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" ro
    ro=$LOOP
    mount_tracked "$ro" "$MNT" -o ro
    [ "$(< "$MNT/file")" = 'vfat 5ca1ab1e' ]
    run touch "$MNT/other"
    [ "$status" -ne 0 ]
    [ "$(findmnt --noheadings --output FSTYPE "$MNT")" = vfat ]
    fsck.fat -n "$rw" > /dev/null
}

# The writer appends to a file on another filesystem after each write to the frozen one, so a
# growing progress file means the writer runs. Its fd 3 is closed so that bats does not wait
# for it, and timeout ends it when a test fails before teardown.
@test "fsfreeze holds a writer until it thaws" {
    local rw progress="$BATS_TEST_TMPDIR/progress" held
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    rw=$LOOP
    mkfs.ext4 -q -F "$rw"
    mount_tracked "$rw" "$MNT"
    : > "$progress"
    timeout 60 bash -c 'while :; do printf x > "$1/file"; printf x >> "$2"; sleep 0.05; done' \
        _ "$MNT" "$progress" > /dev/null 2>&1 3>&- &
    WRITER_PID=$!
    wait_for_size_above "$progress" 3
    fsfreeze --freeze "$MNT"
    sleep 0.5
    held=$(stat --format %s "$progress")
    sleep 1.5
    [ "$(stat --format %s "$progress")" -eq "$held" ]
    fsfreeze --unfreeze "$MNT"
    wait_for_size_above "$progress" "$held"
}

# Make APP, a 16 MiB ext4 file image such as an app keeps its data in, attach it whole, mount it
# read-write on MNT and start a writer on it, as in the test above; set APPLOOP to its device.
# Then source the script with its image mounted at an empty folder that holds APP's directory.
start_app_writer() {
    APP="$BATS_TEST_TMPDIR/srv/app/app.img"
    PROGRESS="$BATS_TEST_TMPDIR/progress"
    mkdir -p "${APP%/*}"
    truncate --size 16M "$APP"
    mkfs.ext4 -q -F -L appdata -U 5ca1ab1e-0000-4000-8000-000000000010 "$APP"
    attach_loop "$APP" 0 "$(stat --format %s "$APP")" rw
    APPLOOP=$LOOP
    mount_tracked "$APPLOOP" "$MNT"
    : > "$PROGRESS"
    timeout 60 bash -c 'while :; do printf x >> "$1/file"; printf x >> "$2"; sleep 0.05; done' \
        _ "$MNT" "$PROGRESS" > /dev/null 2>&1 3>&- &
    WRITER_PID=$!
    wait_for_size_above "$PROGRESS" 3
    source_script
    MNTPATH="$BATS_TEST_TMPDIR/image"
    mkdir -p "$MNTPATH${APP%/*}"
}

# The copy must be a clean ext4: a copy taken while the writer ran could hold a half-written
# block, which the freeze rules out.
@test "copy_frozen freezes a loop-mounted file image under a writer, copies a clean filesystem and thaws it" {
    local copy held
    start_app_writer
    copy_frozen "$APP" 3>&-
    [ "$ERRCOUNT" -eq 0 ]
    grep -qF "Froze $MNT for the copy of $APP" "$IB_LOGFILE"
    grep -qE "Thawed $MNT after [0-9]+ s" "$IB_LOGFILE"
    [ -z "$WATCHDOG_PID" ]
    copy="$MNTPATH$APP"
    [ "$(stat --format %s "$copy")" -eq "$(stat --format %s "$APP")" ]
    e2fsck -fn "$copy"
    held=$(stat --format %s "$PROGRESS")
    wait_for_size_above "$PROGRESS" "$held"
    # The watchdog and its sleep are gone.
    run pgrep -f freeze-watchdog.fired
    [ "$status" -eq 1 ]
}

# rsync waits 3 s before it copies, so the watchdog's 1 s runs out first.
@test "copy_frozen logs an ERROR when the watchdog thaws the filesystem before the copy ends" {
    local held
    export IB_FREEZE_MAX=1
    start_app_writer
    rsync() { sleep 3; command rsync "$@"; }
    copy_frozen "$APP" 3>&-
    [ "$ERRCOUNT" -eq 1 ]
    grep -qF "The freeze watchdog thawed $MNT after 1 s, before the copy of $APP ended" "$IB_LOGFILE"
    [ ! -e "$IB_RUNDIR/freeze-watchdog.fired" ]
    held=$(stat --format %s "$PROGRESS")
    wait_for_size_above "$PROGRESS" "$held"
}

# The run is killed with SIGKILL mid-copy, so no trap of its own thaws; the watchdog, in a session
# of its own, outlives the kill of the run's process group and thaws after its 2 s.
@test "The watchdog thaws a frozen filesystem after FREEZE_MAX when the run is killed outright" {
    local run_pid held i
    export IB_FREEZE_MAX=2
    start_app_writer
    setsid bash -c 'source "$1/image-backup"; MNTPATH="$2"; rsync() { sleep 30; }; copy_frozen "$3"' \
        _ "$REPO_DIR" "$MNTPATH" "$APP" > /dev/null 2>&1 3>&- &
    run_pid=$!
    for (( i = 0; i < 50; i++ )); do
        grep -qF "Froze $MNT" "$IB_LOGFILE" 2> /dev/null && break
        sleep 0.1
    done
    grep -qF "Froze $MNT" "$IB_LOGFILE"
    held=$(stat --format %s "$PROGRESS")
    sleep 0.5
    [ "$(stat --format %s "$PROGRESS")" -eq "$held" ]
    kill -KILL -- "-$run_pid" 2> /dev/null || kill -KILL "$run_pid"
    wait "$run_pid" 2> /dev/null || true
    wait_for_size_above "$PROGRESS" "$held"
}

# The script's own attach: read-only, at the partition's offset and size, listed by loop_devices,
# and gone after detach_part_loops.
@test "The script's attach_part, loop_devices and detach_part_loops work on real offset loops" {
    local dev offset size ro_flag
    verify_setup
    attach_part 1
    part_range "$IMAGE" 1
    read -r offset size ro_flag < <(losetup --list --noheadings --output OFFSET,SIZELIMIT,RO "$PART_DEV")
    [ "$offset" -eq "$PART_OFFSET" ]
    [ "$size" -eq "$PART_SIZE" ]
    [ "$ro_flag" = 1 ]
    attach_part 2
    [ "${#PART_LOOPS[@]}" -eq 2 ]
    for dev in "${PART_LOOPS[@]}"; do
        [[ " $(loop_devices "$IMAGE") " == *" $dev "* ]]
    done
    # run, because udevadm is not in the image and the script ignores its status.
    run detach_part_loops
    [ "$status" -eq 0 ]
    [ -z "$(loop_devices "$IMAGE")" ]
}

@test "attach_part refuses a partition that the file ends inside, and nothing stays attached" {
    verify_setup
    part_range "$IMAGE" 2
    truncate --size $(( PART_OFFSET + PART_SIZE / 2 )) "$IMAGE"
    local rc=0
    attach_part 2 || rc=$?
    [ "$rc" -eq 1 ]
    [ -z "$PART_DEV" ]
    # Which step refuses it, the table read or the size check, is measured, not asserted.
    grep -q 'ERROR.*partition 2' "$IB_LOGFILE"
    printf '# measured: %s\n' "$(grep -m 1 'ERROR' "$IB_LOGFILE" | sed "s|$IMAGE|IMGFILE|g")" >&3
    run detach_part_loops
    [ "$status" -eq 0 ]
    assert_torn_down
}

# The tools and options the verification uses, typed out here; the verify_image tests below run
# the script's own.
@test "fsck.fat -n and -a, e2fsck -fn and a ro,noload,nosuid,nodev,noexec mount work on offset loops" {
    local boot root dirty opts
    make_bootable_image
    part_range "$IMAGE" 1
    # FAT32 keeps its dirty bit in bit 0 of byte 65 of the boot sector.
    dirty=$(od -A n -t u1 -j $(( PART_OFFSET + 65 )) -N 1 "$IMAGE" | tr -d ' ')
    # shellcheck disable=SC2059 # the format is the one byte to write
    printf "$(printf '\\%03o' $(( dirty | 1 )))" \
        | dd of="$IMAGE" bs=1 seek=$(( PART_OFFSET + 65 )) conv=notrunc status=none
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    boot=$LOOP
    run fsck.fat -n "$boot"
    [ "$status" -eq 1 ]
    run fsck.fat -a "$boot"
    [ "$status" -eq 1 ]
    fsck.fat -n "$boot" > /dev/null
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" ro
    root=$LOOP
    e2fsck -fn -E no_optimize_extents "$root" > /dev/null
    mount_tracked "$root" "$MNT" -o ro,noload,nosuid,nodev,noexec
    opts="$(findmnt --noheadings --output OPTIONS "$MNT")"
    [[ ",$opts," == *,ro,* && ",$opts," == *,nosuid,* && ",$opts," == *,nodev,* && ",$opts," == *,noexec,* ]]
    [ -f "$MNT/etc/fstab" ]
}

@test "verify_image passes a good image, changes nothing in it and leaves nothing attached" {
    local before
    make_bootable_image
    before="$(sha256sum < "$IMAGE")"
    verify_setup
    run verify_image
    [ "$status" -eq 0 ]
    grep -q "Image $IMAGE passed verification" "$IB_LOGFILE"
    run grep -E '\[(ERROR|WARN)\]' "$IB_LOGFILE"
    [ "$status" -eq 1 ]
    [ "$(sha256sum < "$IMAGE")" = "$before" ]
    assert_torn_down
}

# A grow stopped after its truncate leaves the backup GPT short of the end of the file.
@test "verify_image fails an unfinished grow with an ERROR and tears down" {
    make_bootable_image
    truncate --size +16M "$IMAGE"
    verify_setup
    run verify_image
    [ "$status" -eq 1 ]
    grep -q "ERROR.*sgdisk -v did not report 'No problems found'" "$IB_LOGFILE"
    assert_torn_down
}

@test "verify_image fails a damaged ext4 with an ERROR and tears down" {
    make_bootable_image
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    debugfs -w -R 'set_inode_field /etc/fstab links_count 5' "$LOOP" > /dev/null 2>&1
    detach_attached
    verify_setup
    run verify_image
    [ "$status" -eq 1 ]
    grep -q 'ERROR.*e2fsck -n on partition 2' "$IB_LOGFILE"
    assert_torn_down
}

# The backup trims both filesystems through their offset loops, so what a delete frees reaches the
# image file. Whether the loop passes the discard on is up to the kernel and the file's
# filesystem: trim_fs either logs fstrim's line and adds its bytes, or logs one WARN and changes
# nothing. Which one happened here, and how many blocks the file has before and after, is measured.
@test "trim_fs on an ext4 mounted from a read-write offset loop logs fstrim's line or one WARN, and returns 0" {
    local before after
    make_bootable_image
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    mount_tracked "$LOOP" "$MNT"
    head -c 8M /dev/urandom > "$MNT/scratch"
    sync
    rm "$MNT/scratch"
    sync
    before=$(stat --format %b "$IMAGE")
    verify_setup
    TRIMMED_BYTES=0
    trim_fs "$MNT"
    after=$(stat --format %b "$IMAGE")
    grep -qE '\[(INFO|WARN)\].*(\[FSTRIM\]|fstrim on )' "$IB_LOGFILE"
    [[ "$TRIMMED_BYTES" =~ ^[0-9]+$ ]]
    printf '# measured: trimmed %s bytes, image blocks %s before and %s after: %s\n' \
        "$TRIMMED_BYTES" "$before" "$after" "$(grep -m 1 -E 'FSTRIM|fstrim on' "$IB_LOGFILE" | sed "s|$BATS_TEST_TMPDIR|TMP|g")" >&3
}
