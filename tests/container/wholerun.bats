#!/usr/bin/env bats
# -------------------------------------------------------
# Container test of a whole backup with --freeze-copy
#
# Runs in a privileged bookworm container of its own, because it changes the container's files:
# /etc/fstab, /boot/firmware, /srv/app and a tmpfs at /backup. setup_file runs the real main
# once, end to end, as root's crontab line would, with -g 0 -k 0 and one --freeze-copy file: an
# app's ext4 image on the container's root, loop-mounted read-write, with a writer appending to
# it. Only the host check is replaced, because the container has no disk of its own; the tests
# then check what that one run did, and the last one runs it again with the log on the app's
# filesystem, which the freeze would hold. Growing the image, weekly copies and recovery are in
# nights.bats; the real host check, real disks and cron's PATH are left to a run on a real Pi.
# -------------------------------------------------------

load container

BATS_TEST_TIMEOUT=120

# The backup target, on a tmpfs, which the location check takes for a disk of its own.
TARGET=/backup
IMAGE=$TARGET/img/pi.img
APP=/srv/app/app.img
APPMNT=/srv/app/mnt
LOG=/var/log/image-backup.log
LIST=/var/log/image-backup.rsync.log

setup_file() {
    container_only
    privileged_only
    ensure_loop_nodes
    local stubs="$BATS_FILE_TMPDIR/bin" driver="$BATS_FILE_TMPDIR/driver" start

    mkdir -p "$TARGET"
    mount -t tmpfs -o size=2g,mode=0755 tmpfs "$TARGET"
    install -d -m 0700 "$TARGET/img"
    # The root partition takes the container's own files, a few hundred MB.
    make_bootable_image 1536
    chmod 0600 "$IMAGE"
    make_host_files
    start_app

    write_udevadm_stub "$stubs"
    write_driver "$driver"

    start=$SECONDS
    PATH="$stubs:$PATH" timeout 900 bash "$driver" -g 0 -k 0 --freeze-copy "$APP" "$IMAGE" \
        > "$BATS_FILE_TMPDIR/output" 2>&1 3>&- && printf '0\n' > "$BATS_FILE_TMPDIR/status" \
        || printf '%s\n' "$?" > "$BATS_FILE_TMPDIR/status"
    printf '%s\n' "$(( SECONDS - start ))" > "$BATS_FILE_TMPDIR/seconds"

    # What the run left, read at once, before any test attaches or mounts the image.
    losetup --list --noheadings --output NAME --associated "$IMAGE" > "$BATS_FILE_TMPDIR/loops" || true
    grep -F ' /run/image-backup' /proc/mounts > "$BATS_FILE_TMPDIR/mounts" || true
    pgrep -f freeze-watchdog > "$BATS_FILE_TMPDIR/watchdog" || true
    stat --format %s "$PROGRESS" > "$BATS_FILE_TMPDIR/progress-after"
}

# Thaw first, so that the writer and the unmount cannot block. Reads every device and mount from
# the system, not from setup_file's variables, and returns 1 when one stays.
teardown_file() {
    local rc=0 dev mp pid i
    in_test_container || return 0
    fsfreeze --unfreeze "$APPMNT" 2> /dev/null || true
    # The writer holds a file open on APPMNT until it has ended, which would fail the unmount.
    if [[ -s $BATS_FILE_TMPDIR/writer ]]; then
        pid="$(< "$BATS_FILE_TMPDIR/writer")"
        kill "$pid" 2> /dev/null || true
        # Reaps it when this shell started it; a zombie would pass kill -0 below.
        wait "$pid" 2> /dev/null || true
        for (( i = 0; i < 50; i++ )); do
            kill -0 "$pid" 2> /dev/null || break
            sleep 0.1
        done
    fi
    for mp in $(awk '$2 ~ "^/run/image-backup" {print $2}' /proc/mounts | sort -r) "$APPMNT"; do
        ! mountpoint -q "$mp" || umount "$mp" || rc=1
    done
    for dev in $(losetup --list --noheadings --output NAME --associated "$APP" 2> /dev/null) \
        $(losetup --list --noheadings --output NAME --associated "$IMAGE" 2> /dev/null); do
        losetup --detach "$dev" || rc=1
    done
    ! mountpoint -q "$TARGET" || umount "$TARGET" || rc=1
    return "$rc"
}

teardown() {
    local rc=0
    in_test_container || return 0
    unmount_mounted || rc=1
    detach_attached || rc=1
    return "$rc"
}

# Make APP, a 64 MiB ext4 image on the container's root, attach it whole, mount it read-write
# on APPMNT and start a writer that appends to it and, after each write, to PROGRESS on the
# scratch disk, so a growing PROGRESS shows the app's filesystem is not frozen. The writer's
# fd 3 is closed so that bats does not wait for it; timeout ends it if teardown cannot.
start_app() {
    PROGRESS="$BATS_FILE_TMPDIR/progress"
    mkdir -p "${APP%/*}" "$APPMNT"
    truncate --size 64M "$APP"
    mkfs.ext4 -q -F -L appdata -U 5ca1ab1e-0000-4000-8000-000000000010 "$APP"
    mount -o loop "$APP" "$APPMNT"
    : > "$PROGRESS"
    timeout 1800 bash -c 'while :; do printf x >> "$1/file"; printf x >> "$2"; sleep 0.05; done' \
        _ "$APPMNT" "$PROGRESS" > /dev/null 2>&1 3>&- &
    printf '%s\n' "$!" > "$BATS_FILE_TMPDIR/writer"
    wait_for_size_above "$PROGRESS" 3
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

@test "A whole backup with --freeze-copy exits 0, passes its check, logs no ERROR or WARN and ends with the success line" {
    printf '# measured: the run took %s s\n' "$(< "$BATS_FILE_TMPDIR/seconds")" >&3
    if [[ "$(< "$BATS_FILE_TMPDIR/status")" != 0 ]]; then
        cat "$BATS_FILE_TMPDIR/output" "$LOG" >&2 || true
        return 1
    fi
    grep -qF "Image $IMAGE passed verification" "$LOG"
    [[ "$(tail -n 1 "$LOG")" == *'[INFO]'*'Backup finished successfully' ]]
    run grep -E '^\[(ERROR|WARN)\]' "$LOG"
    [ "$status" -eq 1 ]
}

# The freeze pass names the file by its base name, the root pass by its path below /.
@test "The root pass leaves the --freeze-copy file out, and the freeze pass copies it once, after it" {
    local root_pid app_line app_pid last_root
    root_pid="$(sed -n 's|^[^[]*\[\([0-9]*\)\] .* usr/bin/rsync$|\1|p' "$LIST")"
    [ -n "$root_pid" ]
    run grep -c ' srv/app/app\.img$' "$LIST"
    [ "$output" = 0 ]
    [ "$(grep -c ' app\.img$' "$LIST")" -eq 1 ]
    app_line="$(grep -n ' app\.img$' "$LIST" | cut -d: -f1)"
    app_pid="$(sed -n "${app_line}s|^[^[]*\[\([0-9]*\)\] .*|\1|p" "$LIST")"
    [ "$app_pid" != "$root_pid" ]
    last_root="$(grep -n "\[$root_pid\]" "$LIST" | tail -n 1 | cut -d: -f1)"
    [ "$app_line" -gt "$last_root" ]
}

@test "The freeze pass freezes the app's filesystem, thaws it, and the writer goes on" {
    grep -qF "Froze $APPMNT for the copy of $APP" "$LOG"
    grep -qE "Thawed $APPMNT after [0-9]+ s" "$LOG"
    run grep -F 'without a freeze' "$LOG"
    [ "$status" -eq 1 ]
    wait_for_size_above "$BATS_FILE_TMPDIR/progress" "$(< "$BATS_FILE_TMPDIR/progress-after")"
}

# A copy taken while the writer ran could hold a half-written block, which the freeze rules out.
@test "The image holds a clean ext4 copy of the app's file, the same size as the file" {
    local copy
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" ro
    mount_tracked "$LOOP" "$BATS_TEST_TMPDIR/image" -o ro,noload
    copy="$BATS_TEST_TMPDIR/image$APP"
    [ "$(stat --format %s "$copy")" -eq "$(stat --format %s "$APP")" ]
    e2fsck -fn "$copy"
    [ "$(blkid -s LABEL -o value "$copy")" = appdata ]
}

@test "The run summary ends in freeze_s with a whole number, then unfrozen=0" {
    local line
    line="$(grep -F 'Run summary:' "$LOG" | tail -n 1)"
    [[ "$line" =~ \ freeze_s=[0-9]+\ unfrozen=0$ ]]
    printf '# measured: %s\n' "${line#*Run summary: }" >&3
}

@test "Nothing of the run stays attached, mounted or frozen, and no watchdog is left" {
    [ ! -s "$BATS_FILE_TMPDIR/loops" ]
    [ ! -s "$BATS_FILE_TMPDIR/mounts" ]
    [ ! -s "$BATS_FILE_TMPDIR/watchdog" ]
    [ ! -e /run/image-backup/freeze-watchdog.fired ]
}

# A second run, with its log on the app's filesystem, which the freeze would hold: it must stop at
# the preflight, before the image is attached or the app's filesystem is frozen.
@test "A run whose log lies on the filesystem it would freeze exits 75 before anything is written" {
    local log="$APPMNT/image-backup.log" before line
    before="$(stat --format '%s %y' "$IMAGE")"
    run env PATH="$BATS_FILE_TMPDIR/bin:$PATH" IB_LOGFILE="$log" \
        timeout 300 bash "$BATS_FILE_TMPDIR/driver" -g 0 -k 0 --freeze-copy "$APP" "$IMAGE" 3>&-
    [ "$status" -eq 75 ]
    line="$(grep -F -- "--freeze-copy $APP would freeze the filesystem mounted at $APPMNT, which holds the run's log $log; move that path or the mount" "$log")"
    [[ "$line" == '[ERROR]'* ]]
    run grep -cE 'Froze|Starting backup' "$log"
    [ "$output" -eq 0 ]
    [ "$(stat --format '%s %y' "$IMAGE")" = "$before" ]
    [ ! -e "$IMAGE.inprogress" ]
    [ -z "$(losetup --list --noheadings --output NAME --associated "$IMAGE")" ]
    run grep -F ' /run/image-backup' /proc/mounts
    [ "$status" -eq 1 ]
}
