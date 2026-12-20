#!/usr/bin/env bats
# -------------------------------------------------------
# Container test of several nights on one image
#
# Runs in a privileged bookworm container of its own, because it changes the container's files:
# /etc/fstab, /boot/firmware, /srv/nights and a tmpfs at /backup. Each test is one night: the
# real main, run as root's crontab line would run it, with the date stepped through IB_TODAY and
# -k 1, so that the weekly copy is made in full once and then recycled. The nights depend on each
# other and run in file order: a first backup, an incremental one, a real grow, the recycling
# night and the night after it, a run killed with SIGKILL during its root copy, the night that
# recovers from it, a night on a backup disk too full for the copy, and the night after it. Only
# the host check is replaced, with a sparse loop device as the host's disk, and rsync is wrapped
# so that a test can read its arguments and slow the root copy of the killed night. The real
# host check, real disks and cron's PATH are left to a run on a real Pi.
# -------------------------------------------------------

load container

BATS_TEST_TIMEOUT=300

# The backup target, on a tmpfs, which the location check takes for a disk of its own. A grow
# needs room there; tmpfs takes memory only for what is written.
TARGET=/backup
DIR=$TARGET/img
IMAGE=$DIR/pi.img
LOG=/var/log/image-backup.log
LIST=/var/log/image-backup.rsync.log
# Files on the container's root that the nights change; the root copy takes them along.
SRC=/srv/nights

setup_file() {
    container_only
    privileged_only
    ensure_loop_nodes
    local stubs="$BATS_FILE_TMPDIR/bin" disk

    mkdir -p "$TARGET"
    mount -t tmpfs -o size=8g,mode=0755 tmpfs "$TARGET"
    install -d -m 0700 "$DIR"
    make_bootable_image 1536
    chmod 0600 "$IMAGE"
    make_host_files

    # A grow refuses to make the image larger than the host's disk, so the host needs one.
    truncate --size 16G "$BATS_FILE_TMPDIR/hostdisk"
    disk="$(losetup --find --show "$BATS_FILE_TMPDIR/hostdisk")"
    printf '%s\n' "$disk" > "$BATS_FILE_TMPDIR/hostdisk.dev"

    write_udevadm_stub "$stubs"
    write_rsync_wrapper "$stubs/rsync" "$BATS_FILE_TMPDIR/rsync-calls"
    write_driver "$BATS_FILE_TMPDIR/driver" "$disk"

    mkdir -p "$SRC"
    printf 'steady\n' > "$SRC/steady"
    head -c 4096 /dev/zero | tr '\0' a > "$SRC/samesize"
}

# Ends a killed run that a failed test left, then releases every mount and loop device under the
# target and the host's disk. Reads them from the system and returns 1 when one stays.
teardown_file() {
    local rc=0 dev mp file pgid
    in_test_container || return 0
    if [[ -s $BATS_FILE_TMPDIR/cut.pid ]]; then
        pgid="$(< "$BATS_FILE_TMPDIR/cut.pid")"
        kill -KILL -- "-$pgid" 2> /dev/null || true
    fi
    for mp in $(awk '$2 ~ "^/run/image-backup" {print $2}' /proc/mounts | sort -r); do
        umount "$mp" || rc=1
    done
    for file in "$DIR"/*.img; do
        for dev in $(losetup --list --noheadings --output NAME --associated "$file" 2> /dev/null); do
            losetup --detach "$dev" || rc=1
        done
    done
    if [[ -s $BATS_FILE_TMPDIR/hostdisk.dev ]]; then
        losetup --detach "$(< "$BATS_FILE_TMPDIR/hostdisk.dev")" || rc=1
    fi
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

# Write $1, an rsync that appends its arguments as one line to $2 and runs the real rsync. With
# NIGHTS_BWLIMIT set it slows the root copy, the only call with --log-file, to that many KiB/s.
write_rsync_wrapper() {
    cat > "$1" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$2"
limit=()
if [[ -n "\${NIGHTS_BWLIMIT:-}" && " \$* " == *" --log-file="* ]]; then
    limit=(--bwlimit="\$NIGHTS_BWLIMIT")
fi
exec /usr/bin/rsync "\${limit[@]}" "\$@"
EOF
    chmod +x "$1"
}

# Return 0 while process $1 exists and has not ended: a zombie counts as ended.
running() {
    local state
    state="$(awk '{print $3}' "/proc/$1/stat" 2> /dev/null)" || return 1
    [[ -n $state && $state != Z ]]
}

# Print the date $1 days after a made-up first night.
day() {
    date -u -d "2000-01-01 + $1 days" +%F
}

# Run night $1 on day $2 with the options $3 and after, as bats' run, and keep its slice of the
# log in nightN.log, its rsync list in nightN.list and its rsync calls in nightN.calls. The run's
# own time limit is below the test's, so a hung night ends before the next test starts.
run_night() {
    local n=$1 offset=$2 before=0 start
    shift 2
    [[ -e $LOG ]] && before="$(wc -l < "$LOG")"
    : > "$BATS_FILE_TMPDIR/rsync-calls"
    start=$SECONDS
    run env PATH="$BATS_FILE_TMPDIR/bin:$PATH" IB_TODAY="$(day "$offset")" \
        timeout 240 bash "$BATS_FILE_TMPDIR/driver" "$@" "$IMAGE" 3>&-
    keep_night "$n" "$before"
    printf '# measured: night %s took %s s\n' "$n" "$(( SECONDS - start ))" >&3
}

# Keep night $1's log lines after line $2, its rsync list and its rsync calls.
keep_night() {
    tail -n +"$(( $2 + 1 ))" "$LOG" > "$BATS_FILE_TMPDIR/night$1.log"
    cp "$LIST" "$BATS_FILE_TMPDIR/night$1.list" 2> /dev/null || : > "$BATS_FILE_TMPDIR/night$1.list"
    cp "$BATS_FILE_TMPDIR/rsync-calls" "$BATS_FILE_TMPDIR/night$1.calls"
}

# Fail unless night $1 exited 0, ended with the success line after a passed verification, and
# logged no ERROR and no WARN. Prints the run's output and log slice on a failure.
assert_good_night() {
    local log="$BATS_FILE_TMPDIR/night$1.log"
    if [[ "$status" != 0 ]] || ! grep -qF "Image $IMAGE passed verification" "$log" \
        || [[ "$(tail -n 1 "$log")" != *'[INFO]'*'Backup finished successfully' ]] \
        || grep -qE '^\[(ERROR|WARN)\]' "$log"; then
        printf 'night %s: exit %s\n%s\n' "$1" "$status" "$output" >&2
        cat "$log" >&2
        return 1
    fi
}

# Print the value of key $2 in night $1's run summary.
summary_value() {
    sed -n "s/.*Run summary: .* $2=\([^ ]*\).*/\1/p" "$BATS_FILE_TMPDIR/night$1.log"
}

# Fail unless image file $1 still has the disk and partition ids it was made with and its root
# filesystem passes e2fsck -fn.
assert_image_sound() {
    local id
    id="$(sfdisk --disk-id "$1")"
    [ "${id^^}" = "$PTUUID" ]
    id="$(sfdisk --part-uuid "$1" 1)"
    [ "${id^^}" = "$PARTUUID_B" ]
    id="$(sfdisk --part-uuid "$1" 2)"
    [ "${id^^}" = "$PARTUUID_R" ]
    part_range "$1" 2
    attach_loop "$1" "$PART_OFFSET" "$PART_SIZE" ro
    e2fsck -fn "$LOOP"
    detach_attached
}

# Fail unless no loop device is backed by IMAGE and nothing is mounted below the run folder.
assert_nothing_left() {
    [ -z "$(losetup --list --noheadings --output NAME --associated "$IMAGE")" ]
    run grep -F ' /run/image-backup' /proc/mounts
    [ "$status" -eq 1 ]
}

# Mount the root filesystem of image file $1 read-only at LOOK; teardown or close_image
# releases it.
open_image() {
    LOOK="$BATS_TEST_TMPDIR/look"
    part_range "$1" 2
    attach_loop "$1" "$PART_OFFSET" "$PART_SIZE" ro
    mount_tracked "$LOOP" "$LOOK" -o ro,noload
}

close_image() {
    unmount_mounted
    detach_attached
}

# Fail unless the copy of $SRC/night in image file $1 holds $2.
assert_night_in() {
    open_image "$1"
    [ "$(< "$LOOK$SRC/night")" = "$2" ]
    close_image
}

@test "Night 1 (day 0, -k 1): the first backup succeeds and writes the first weekly copy in full" {
    local gen
    gen="$DIR/pi.$(day 0).img"
    printf '1\n' > "$SRC/night"
    run_night 1 0 -g 0 -k 1
    assert_good_night 1
    grep -qF "Wrote weekly copy $gen" "$BATS_FILE_TMPDIR/night1.log"
    [ "$(stat --format %i "$gen")" != "$(stat --format %i "$IMAGE")" ]
    cmp "$IMAGE" "$gen"
    grep -q ' srv/nights/steady$' "$BATS_FILE_TMPDIR/night1.list"
    assert_nothing_left
    assert_image_sound "$IMAGE"
    assert_night_in "$IMAGE" 1
    stat --format %s "$IMAGE" > "$BATS_FILE_TMPDIR/size1"
}

@test "Night 2 (day 1): an incremental copy writes only what changed, with no grow and no weekly copy" {
    local first second
    printf '2\n' > "$SRC/night"
    run_night 2 1 -g 0 -k 1
    assert_good_night 2
    grep -qF "No weekly copy due: the newest, $DIR/pi.$(day 0).img, is less than 7 days old" \
        "$BATS_FILE_TMPDIR/night2.log"
    [ "$(summary_value 2 grown_mb)" = 0 ]
    grep -q ' srv/nights/night$' "$BATS_FILE_TMPDIR/night2.list"
    run grep ' srv/nights/steady$' "$BATS_FILE_TMPDIR/night2.list"
    [ "$status" -eq 1 ]
    first="$(wc -l < "$BATS_FILE_TMPDIR/night1.list")"
    second="$(wc -l < "$BATS_FILE_TMPDIR/night2.list")"
    printf '# measured: the rsync list held %s lines on night 1 and %s on night 2\n' "$first" "$second" >&3
    (( second * 10 < first ))
    assert_nothing_left
    assert_image_sound "$IMAGE"
    assert_night_in "$IMAGE" 2
    assert_night_in "$DIR/pi.$(day 0).img" 1
}

# -g above the image's free space makes the run grow it to twice that reserve, in whole GiB.
@test "Night 3 (day 2, -g above the free space): the image grows, keeps its ids and the copy fits" {
    local free reserve before grown last_lba p2_end
    free="$(summary_value 2 free_mb)"
    reserve=$(( free + 512 ))
    before="$(stat --format %s "$IMAGE")"
    printf '3\n' > "$SRC/night"
    printf 'new since night 3\n' > "$SRC/since-night-3"
    run_night 3 2 -g "$reserve" -k 1
    assert_good_night 3
    grep -qE "The copy will write up to [0-9]+ MB into $IMAGE \(measured in [0-9]+ s\)" \
        "$BATS_FILE_TMPDIR/night3.log"
    grown="$(summary_value 3 grown_mb)"
    printf '# measured: free %s MB, reserve %s MB, grown %s MB\n' "$free" "$reserve" "$grown" >&3
    (( grown > 0 && grown % 1024 == 0 ))
    grep -qF "Grew $IMAGE by $grown MB" "$BATS_FILE_TMPDIR/night3.log"
    [ "$(stat --format %s "$IMAGE")" -eq $(( before + grown * 1048576 )) ]
    (( $(summary_value 3 free_mb) >= reserve ))
    # Partition 2 reaches the end of the grown image.
    last_lba="$(sfdisk --dump "$IMAGE" | sed -n 's/^last-lba: *//p')"
    part_range "$IMAGE" 2
    p2_end=$(( (PART_OFFSET + PART_SIZE) / 512 - 1 ))
    [ "$p2_end" -eq "$last_lba" ]
    assert_nothing_left
    assert_image_sound "$IMAGE"
    assert_night_in "$IMAGE" 3
}

# The run summary measures the image the run backed up, now the weekly copy, not the older copy
# renamed to the image's name.
@test "Night 4 (day 7): the finished image becomes the weekly copy and the oldest copy becomes the image" {
    local gen old inode apparent
    gen="$DIR/pi.$(day 7).img"
    old="$DIR/pi.$(day 0).img"
    inode="$(stat --format %i "$IMAGE")"
    printf '4\n' > "$SRC/night"
    run_night 4 7 -g 0 -k 1
    assert_good_night 4
    grep -qF "Kept the finished image as weekly copy $gen; the oldest, $old, is now $IMAGE, which the next run brings up to date" \
        "$BATS_FILE_TMPDIR/night4.log"
    [ ! -e "$old" ]
    [ "$(stat --format %i "$gen")" = "$inode" ]
    [ "$(stat --format %i "$IMAGE")" != "$inode" ]
    [ "$(stat --format %h "$gen")" -eq 1 ]
    [ "$(stat --format %h "$IMAGE")" -eq 1 ]
    [ "$(stat --format %s "$IMAGE")" = "$(< "$BATS_FILE_TMPDIR/size1")" ]
    apparent="$(du -BM --apparent-size "$gen")"
    [ "$(summary_value 4 apparent_mb)" = "${apparent%%M*}" ]
    apparent="$(du -BM --apparent-size "$IMAGE")"
    [ "$(summary_value 4 apparent_mb)" != "${apparent%%M*}" ]
    assert_nothing_left
    assert_image_sound "$gen"
    assert_image_sound "$IMAGE"
    assert_night_in "$gen" 4
    assert_night_in "$IMAGE" 1
}

@test "Night 5 (day 8): the run brings the recycled older image up to date and leaves the weekly copy alone" {
    local gen
    gen="$DIR/pi.$(day 7).img"
    printf '5\n' > "$SRC/night"
    run_night 5 8 -g 0 -k 1
    assert_good_night 5
    grep -qF "No weekly copy due: the newest, $gen, is less than 7 days old" "$BATS_FILE_TMPDIR/night5.log"
    [ "$(summary_value 5 grown_mb)" = 0 ]
    # The recycled image held night 1's files, so the copy also brings what changed since then.
    grep -q ' srv/nights/since-night-3$' "$BATS_FILE_TMPDIR/night5.list"
    run grep -e '--checksum' "$BATS_FILE_TMPDIR/night5.calls"
    [ "$status" -eq 1 ]
    assert_nothing_left
    assert_image_sound "$IMAGE"
    open_image "$IMAGE"
    [ "$(< "$LOOK$SRC/night")" = 5 ]
    [ "$(< "$LOOK$SRC/since-night-3")" = 'new since night 3' ]
    close_image
    assert_night_in "$gen" 4
}

# The run is started in a session of its own, so that SIGKILL reaches it and every rsync it
# started at once, and no cleanup runs. The root copy is slowed, so that it is still running when
# its list reaches the new bulk folder; a run that ends first fails the test.
@test "Night 6 (day 9): a run killed during its root copy leaves its marker, mounts and loop devices" {
    local i pid rc=0 before=0 ref="$BATS_TEST_TMPDIR/mtime"
    mkdir -p "$SRC/bulk"
    for i in $(seq -w 1 16); do
        head -c 2M /dev/urandom > "$SRC/bulk/$i"
    done
    # New contents of the same size and date, which rsync's quick check takes as unchanged.
    touch -r "$SRC/samesize" "$ref"
    head -c 4096 /dev/zero | tr '\0' b > "$SRC/samesize"
    touch -r "$ref" "$SRC/samesize"
    printf '6\n' > "$SRC/night"

    before="$(wc -l < "$LOG")"
    : > "$BATS_FILE_TMPDIR/rsync-calls"
    setsid env PATH="$BATS_FILE_TMPDIR/bin:$PATH" IB_TODAY="$(day 9)" NIGHTS_BWLIMIT=1024 \
        bash "$BATS_FILE_TMPDIR/driver" -g 0 -k 1 "$IMAGE" > "$BATS_TEST_TMPDIR/output" 2>&1 3>&- &
    pid=$!
    printf '%s\n' "$pid" > "$BATS_FILE_TMPDIR/cut.pid"
    for (( i = 0; i < 600; i++ )); do
        # An ended run stays this shell's zombie until wait, which kill -0 would take as running.
        if ! running "$pid"; then
            printf 'the run ended before its root copy reached %s/bulk\n' "$SRC" >&2
            cat "$BATS_TEST_TMPDIR/output" >&2
            return 1
        fi
        grep -q ' srv/nights/bulk/' "$LIST" 2> /dev/null && break
        sleep 0.2
    done
    if (( i == 600 )) || [[ "$(awk '{print $5}' "/proc/$pid/stat")" != "$pid" ]]; then
        printf 'the copy did not reach %s/bulk in 120 s, or the run leads no process group of its own\n' "$SRC" >&2
        kill -KILL "$pid" 2> /dev/null || true
        return 1
    fi
    kill -KILL -- "-$pid"
    wait "$pid" || rc=$?
    [ "$rc" -eq 137 ]
    for (( i = 0; i < 50; i++ )); do
        pgrep -g "$pid" > /dev/null || break
        sleep 0.1
    done
    run pgrep -g "$pid"
    [ "$status" -eq 1 ]
    : > "$BATS_FILE_TMPDIR/cut.pid"
    keep_night 6 "$before"

    # The copy was cut before its end, and the run logged nothing after it.
    run grep ' srv/nights/bulk/16$' "$BATS_FILE_TMPDIR/night6.list"
    [ "$status" -eq 1 ]
    run grep -E 'Image written|passed verification|Backup finished successfully|^\[ERROR\]' \
        "$BATS_FILE_TMPDIR/night6.log"
    [ "$status" -eq 1 ]
    grep -qF 'Starting backup' "$BATS_FILE_TMPDIR/night6.log"
    # What it left: the marker, both mounts and both loop devices.
    [ -f "$IMAGE.inprogress" ]
    grep -qF ' /run/image-backup/mnt ' /proc/mounts
    grep -qF ' /run/image-backup/mnt/boot/firmware ' /proc/mounts
    [ "$(losetup --list --noheadings --output NAME --associated "$IMAGE" | wc -l)" -eq 2 ]
}

@test "Night 7 (day 10): the next run releases what the killed run left, checks the filesystem, compares contents and succeeds" {
    local log="$BATS_FILE_TMPDIR/night7.log" file
    run_night 7 10 -g 0 -k 1
    if [[ "$status" != 0 ]] || [[ "$(tail -n 1 "$log")" != *'[INFO]'*'Backup finished successfully' ]]; then
        printf 'night 7: exit %s\n%s\n' "$status" "$output" >&2
        cat "$log" >&2
        return 1
    fi
    grep -qF "Image $IMAGE passed verification" "$log"
    run grep -F '[ERROR]' "$log"
    [ "$status" -eq 1 ]
    # The only WARN lines are the release of the leftovers and the marker's.
    grep -qF '[WARN]  [' "$log"
    grep -qF 'Releasing stale mount at /run/image-backup/mnt/boot/firmware left by an earlier run' "$log"
    grep -qF 'Releasing stale mount at /run/image-backup/mnt left by an earlier run' "$log"
    [ "$(grep -c 'Detaching stale loop device /dev/loop[0-9]* backed by' "$log")" -eq 2 ]
    grep -qF "$IMAGE.inprogress shows that an earlier run stopped before it finished" "$log"
    [ -z "$(grep -E '^\[WARN\]' "$log" \
        | grep -vE 'Releasing stale mount at |Detaching stale loop device |\.inprogress shows that an earlier run stopped')" ]
    # The full filesystem check ran before the copy, and the root copy compared contents.
    grep -qF '[E2FSCK] Pass 5' "$log"
    [ "$(grep -c -e ' --checksum .*--log-file=' "$BATS_FILE_TMPDIR/night7.calls")" -eq 1 ]
    [ ! -e "$IMAGE.inprogress" ]
    assert_nothing_left
    assert_image_sound "$IMAGE"
    open_image "$IMAGE"
    [ "$(< "$LOOK$SRC/night")" = 6 ]
    for file in "$SRC"/bulk/*; do
        cmp "$file" "$LOOK$file"
    done
    cmp "$SRC/samesize" "$LOOK$SRC/samesize"
    close_image
}

# The target is shrunk to 16 MiB free, and a new file of 128 MiB on the host is more than that. The
# image's root filesystem has far more free, all of it holes in the sparse image, so the copy
# would take new room on the target. -g 1 has the run measure the copy, as any -g above 0 does.
@test "Night 8 (day 11, a full backup disk): the run stops before the copy and leaves the image and its marker as they were" {
    local log="$BATS_FILE_TMPDIR/night8.log" used before after
    head -c 128M /dev/urandom > "$SRC/big"
    printf '8\n' > "$SRC/night"
    used="$(df --output=used -k "$TARGET" | tail -n 1)"
    mount -o remount,size=$(( used + 16384 ))k "$TARGET"
    before="$(sha256sum < "$IMAGE")"
    run_night 8 11 -g 1 -k 1
    mount -o remount,size=8g "$TARGET"
    after="$(sha256sum < "$IMAGE")"
    if [[ "$status" != 1 ]]; then
        printf 'night 8: exit %s\n%s\n' "$status" "$output" >&2
        cat "$log" >&2
        return 1
    fi
    grep -qE "^\[ERROR\] +\[[^]]+\] $TARGET/img has only [0-9]+ MB free, less than the [0-9]+ MB the copy into $IMAGE may newly take there; stopping before the copy$" "$log"
    run grep -E 'Starting backup|Run summary|Backup finished successfully' "$log"
    [ "$status" -eq 1 ]
    [ "$before" = "$after" ]
    [ ! -e "$IMAGE.inprogress" ]
    assert_nothing_left
}

@test "Night 9 (day 12): with room again, the next run is an ordinary one, with no recovery" {
    rm -f "$SRC/big"
    printf '9\n' > "$SRC/night"
    run_night 9 12 -g 0 -k 1
    assert_good_night 9
    run grep -e '--checksum' "$BATS_FILE_TMPDIR/night9.calls"
    [ "$status" -eq 1 ]
    assert_nothing_left
    assert_image_sound "$IMAGE"
    assert_night_in "$IMAGE" 9
}
