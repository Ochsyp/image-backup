#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup size, grow and recovery tests
#
# Calls the functions that keep the image at its size against the stateful stubs from
# helpers.bash: the size check and the grow, the finish of a grow an earlier run was cut off in,
# the cap at the host's disk, the check that the backup disk holds the copy, the run marker, the
# trim, and the sizing of a new image with -i.
# The stubs keep the image's size, its partition table and its root filesystem in $STUB_STATE,
# so each step sees what the one before it left. Each call runs inside bats `run`, so an
# err_exit ends that subshell, not the test.
# -------------------------------------------------------

load helpers

# Stubs, the IB_* seams and the script's functions in the test's shell, the fixture host
# detected, and the image pi.img in the test's temp directory, with empty logs.
setup() {
    stub_init
    stub_host
    export_seams
    source_script
    detect_host > /dev/null
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    touch "$IMGFILE"
    : > "$STUB_LOG"
    rm -f "$SCRIPT_LOG"
}

teardown() {
    assert_clean_run
}

# The commands of the stub log that change the image or its filesystem, one per line, with the
# loop attaches and detaches between them, so a test sees their order.
grow_trace() {
    normalized_stub_log | grep -E '^(truncate|sfdisk --quiet|sgdisk -v|e2fsck -f|resize2fs|losetup -f|losetup -d) ' || true
}

# Run size_image, then print GROWN_MB and FS_FREE_MB, so `run` captures the status and both.
size_then_print() {
    size_image
    local rc=$?
    printf '%s %s\n' "$GROWN_MB" "$FS_FREE_MB"
    return "$rc"
}

# Run measure_need on /dev/loop0, then print NEED_MB.
need_then_print() {
    measure_need /dev/loop0
    local rc=$?
    printf '%s\n' "$NEED_MB"
    return "$rc"
}

# Run size_image, then print GROWN_MB, FS_FREE_MB and SIZE_ERRORS.
size_errors_then_print() {
    size_image
    local rc=$?
    printf '%s %s %s\n' "$GROWN_MB" "$FS_FREE_MB" "$SIZE_ERRORS"
    return "$rc"
}

@test "size_image grows nothing and changes nothing when the root filesystem has the reserve free" {
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 8192" ]
    assert_text_equal "$(grow_trace)" "losetup -f --show --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
losetup -d /dev/loop0"
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Checking the size of <TMP>/pi.img
[INFO]  [TS] Created read-write loop device /dev/loop0 for partition 2
[INFO]  [TS] The copy will write up to 1 MB into <TMP>/pi.img (measured in <S> s)
[INFO]  [TS] Loop device /dev/loop0 removed"
    assert_text_equal "$(normalized_stub_log | grep -E '^(mount|umount|rsync) ')" "mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt
rsync -aHAX --numeric-ids --one-file-system --dry-run --stats --exclude <TMP>/run/mnt --exclude /boot --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log / <TMP>/run/mnt/
umount <TMP>/run/mnt"
    [ "$MNTED" = FALSE ]
    assert_loops_detached
}

# The night of a recycled copy three weeks old: 8192 MB free, above the reserve, so 3.0.0 grew
# nothing, but the copy writes 20 GB of new and changed files beside the stale ones it deletes
# only at its end. The grow makes room for that plus the reserve: 20480 + 4096 - 8192 MB, a
# whole number of GiB.
@test "size_image grows the image for what the copy will write plus the reserve when the reserve alone is free" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total file size: 40,000,000,000 bytes' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "16384 24576" ]
    [[ "$(normalized_script_log)" == *"[INFO]  [TS] The copy will write up to 20480 MB into <TMP>/pi.img (measured in <S> s)"* ]]
    assert_log INFO "The root filesystem of $IMGFILE has 8192 MB free, less than the 20480 MB the copy will write plus the reserve of 4096 MB; growing the image by 16384 MB"
    assert_log INFO "Grew $IMGFILE by 16384 MB; its root filesystem has 24576 MB free"
    [ "$(script_log_count WARN)" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    assert_loops_detached
}

# After a cut the copy runs with --checksum, but the dry run need not: a file the quick check
# takes as unchanged already has its size, and the copy rewrites it in place.
@test "size_image measures without --checksum on a night after a cut-off run" {
    RECOVER=TRUE
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$(grep -c -- '--dry-run' "$STUB_LOG")" -eq 1 ]
    [ "$(grep -c -- '--checksum' "$STUB_LOG")" -eq 0 ]
}

# Below the reserve the grow reaches the larger of twice the reserve and the need plus the reserve.
@test "size_image grows to twice the reserve when the copy writes little, and to the need plus the reserve when it writes more" {
    seed_fs "$FIXTURE_FS_BLOCKS" 256000 clean
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 5,368,709,120 bytes' ;;
EOF
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "9216 10216" ]
    assert_log INFO "The root filesystem of $IMGFILE has 1000 MB free, less than the reserve of 4096 MB; growing the image by 9216 MB"
}

# The backup disk has 4 GiB free, less than the 16384 MB the copy's grow needs: an ERROR before the
# copy. The image is fully allocated, so the copy takes no new room there and goes ahead in the
# room the image has.
@test "size_image logs an ERROR before the copy and grows nothing when the backup disk cannot hold the grow, and a fully allocated image's copy goes on" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 4294967296 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    seed_alloc "$FIXTURE_IMAGE_BYTES"
    run size_errors_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 8192 1" ]
    assert_log ERROR "The root filesystem of $IMGFILE has 8192 MB free, less than the 20480 MB the copy will write plus the reserve of 4096 MB, but $BATS_TEST_TMPDIR has only 4096 MB free, less than the 16384 MB a grow adds; not growing it"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [ "$(grep -cE '^(truncate|sfdisk --quiet|resize2fs) ' "$STUB_LOG")" -eq 0 ]
    [ "$(normalized_stub_log | grep -c '^df --output=avail')" -eq 1 ]
    assert_loops_detached
}

# Have du report that the image takes BYTES on the backup disk; the rest of its stat size is holes.
seed_alloc() {
    mkdispatch du <<EOF
    '-B1 -- '*) printf '%s\t%s\n' $1 "\$3" ;;
EOF
}

# The fixture image is sparse: about 39937 MB of its 44034 MB are holes. A copy of 20480 MB lands
# in them, and the backup disk has 4096 MB free.
@test "size_image stops the run before the copy when the backup disk has less free than the copy may newly take" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 4294967296 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    run size_image
    [ "$status" -eq 1 ]
    assert_log ERROR "$BATS_TEST_TMPDIR has only 4096 MB free, less than the 20480 MB the copy into $IMGFILE may newly take there; stopping before the copy"
    # The grow is refused first, as before; nothing changes the image.
    [ "$(script_log_count ERROR)" -eq 2 ]
    [ "$(grep -cE '^(truncate|sfdisk --quiet|e2fsck|resize2fs) ' "$STUB_LOG")" -eq 0 ]
    [ "$(normalized_stub_log | grep -c '^df --output=avail')" -eq 1 ]
    [ "$(normalized_stub_log | grep -c '^du -B1 -- <TMP>/pi.img$')" -eq 1 ]
}

# Writes into blocks the image file already has take no new room: only its holes can, so the check
# counts no more than them. Here 2048 MB are holes and the copy writes 20480 MB.
@test "size_image lets the copy go on when the backup disk holds the image's holes, though less than the copy writes" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 2147483648 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    seed_alloc $(( FIXTURE_IMAGE_BYTES - 2147483648 ))
    run size_errors_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 8192 1" ]
    [ "$(script_log_count ERROR)" -eq 1 ]

    # One byte less free than the holes stops it.
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 2147483647 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    rm -f "$SCRIPT_LOG"
    run size_image
    [ "$status" -eq 1 ]
    assert_log ERROR "$BATS_TEST_TMPDIR has only 2047 MB free, less than the 2048 MB the copy into $IMGFILE may newly take there; stopping before the copy"
}

# A grow adds holes the copy may fill, so they count once the grow will go ahead: 2048 MB of holes
# and the 16384 MB of the grow, against a copy of 20480 MB.
@test "size_image counts the room a grow adds, and stops before the grow when the backup disk cannot hold the copy" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 17179869184 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    seed_alloc $(( FIXTURE_IMAGE_BYTES - 2147483648 ))
    run size_image
    [ "$status" -eq 1 ]
    assert_log ERROR "$BATS_TEST_TMPDIR has only 16384 MB free, less than the 18432 MB the copy into $IMGFILE may newly take there; stopping before the copy"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [ "$(grep -cE '^(truncate|sfdisk --quiet|e2fsck|resize2fs) ' "$STUB_LOG")" -eq 0 ]
    run grep -F 'growing the image' "$SCRIPT_LOG"
    [ "$status" -eq 1 ]
}

# The same night with 18432 MB free: the holes and the grow fit, and the grow goes ahead.
@test "size_image grows the image when the backup disk holds the image's holes and the grow" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 19327352832 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    seed_alloc $(( FIXTURE_IMAGE_BYTES - 2147483648 ))
    run size_errors_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "16384 24576 0" ]
    assert_loops_detached
}

# Nothing has written to the image when the check stops the run, so a marker this run made goes,
# and the next run is an ordinary one; a marker an earlier, cut-off run left stays.
@test "size_image removes the marker this run made when it stops before the copy, and keeps one an earlier run left" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 4294967296 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    MARKER="$IMGFILE.inprogress"
    touch "$MARKER"
    RECOVER=FALSE
    run size_image
    [ "$status" -eq 1 ]
    assert_log ERROR "$BATS_TEST_TMPDIR has only 4096 MB free, less than the 20480 MB the copy into $IMGFILE may newly take there; stopping before the copy"
    [ ! -e "$MARKER" ]

    # The stopped run left its loop device attached, as only the run's cleanup detaches it.
    stub_init
    rm -f "$SCRIPT_LOG"
    touch "$MARKER"
    RECOVER=TRUE
    run size_image
    [ "$status" -eq 1 ]
    assert_log ERROR "$BATS_TEST_TMPDIR has only 4096 MB free, less than the 20480 MB the copy into $IMGFILE may newly take there; stopping before the copy"
    [ -f "$MARKER" ]
}

# The check needs what the copy will write: -g 0 measures nothing, and a failed measurement
# leaves NEED_MB empty. Free space or an allocation that cannot be read skips it with a WARN.
@test "size_image checks no room when nothing was measured, and warns and goes on when it cannot read the room" {
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 0 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    RESERVE=0
    run size_then_print
    [ "$status" -eq 0 ]
    run grep -E '^(du|df --output=avail) ' "$STUB_LOG"
    [ "$status" -eq 1 ]

    RESERVE=4096
    mkdispatch rsync <<'EOF'
    *--dry-run*) exit 12 ;;
EOF
    run size_then_print
    [ "$status" -eq 0 ]
    run grep -E '^(du|df --output=avail) ' "$STUB_LOG"
    [ "$status" -eq 1 ]

    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 21,474,836,480 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 412316860416 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    mkdispatch du <<'EOF'
    '-B1 -- '*) exit 1 ;;
EOF
    rm -f "$SCRIPT_LOG"
    run size_errors_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "16384 24576 0" ]
    assert_log WARN "Cannot read the free space in $BATS_TEST_TMPDIR or the space $IMGFILE takes there; not checking that the copy fits on the backup disk"
}

# A total above what / takes comes from sparse files, which --sparse keeps sparse in the image.
@test "measure_need cuts the total to what / takes, and sizes from the reserve alone with a WARN when the mount or the dry run fails" {
    mkdispatch rsync <<'EOF'
    *--dry-run*) printf '%s\n' 'Total transferred file size: 107,374,182,400 bytes' ;;
EOF
    mkdispatch df <<'EOF'
    '--output=used -B1 -- /') printf '%s\n' '      Used' 2147483648 ;;
EOF
    run need_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "2048" ]
    mkdispatch rsync <<'EOF'
    *--dry-run*) echo 'rsync: [sender] opendir "/x" failed: Permission denied (13)' >&2; exit 23 ;;
EOF
    rm -f "$SCRIPT_LOG"
    run need_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
    assert_log WARN "Could not measure what the copy will write into $IMGFILE (rsync exit 23); sizing it from the reserve alone"
    [ "$(normalized_stub_log | grep -c '^umount ')" -eq 2 ]
    mkdispatch mount <<'EOF'
    *) exit 32 ;;
EOF
    rm -f "$SCRIPT_LOG"
    run need_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
    assert_log WARN "Could not mount partition 2 of $IMGFILE read-only to measure what the copy will write; sizing it from the reserve alone"
}

# A new image is sized from the copy by -i, so the run that creates it measures nothing more.
@test "size_image measures nothing for an image -i creates, and nothing with -g 0" {
    CREATE=TRUE
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$(grep -c -- '--dry-run' "$STUB_LOG")" -eq 0 ]
    CREATE=FALSE
    RESERVE=0
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$(grep -c -- '--dry-run' "$STUB_LOG")" -eq 0 ]
}

# 1000 MB free is below the default reserve of 4096 MB, so the grow adds what is missing to twice
# that, 8192 MB, rounded up to a whole GiB: 7192 MB, which becomes 8192. The stubbed resize2fs
# frees every MB added.
@test "size_image without -g grows the image by whole GiB to twice the default reserve, detaching before the truncate and checking the filesystem before resize2fs" {
    seed_fs "$FIXTURE_FS_BLOCKS" 256000 clean
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "8192 9192" ]
    assert_text_equal "$(grow_trace)" "losetup -f --show --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
losetup -d /dev/loop0
truncate -s +8192M <TMP>/pi.img
sfdisk --quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 <TMP>/pi.img
sgdisk -v <TMP>/pi.img
losetup -f --show --offset 537919488 --sizelimit 54223962112 <TMP>/pi.img
e2fsck -f -y /dev/loop0
resize2fs /dev/loop0
losetup -d /dev/loop0"
    assert_log INFO "The root filesystem of $IMGFILE has 1000 MB free, less than the reserve of 4096 MB; growing the image by 8192 MB"
    assert_log INFO "Grew $IMGFILE by 8192 MB; its root filesystem has 9192 MB free"
    [ "$(< "$STUB_STATE/table")" = "$(( FIXTURE_LAST_LBA + 8192 * 2048 )) $(( FIXTURE_P2_SECTORS + 8192 * 2048 ))" ]
    [ "$(stat -c %s -- "$IMGFILE")" -eq $(( FIXTURE_IMAGE_BYTES + 8192 * 1048576 )) ]
    assert_loops_detached
}

@test "size_image with -g 0 never grows the image, however little is free" {
    RESERVE=0
    seed_fs "$FIXTURE_FS_BLOCKS" 0 clean
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 0" ]
    [ "$(grep -cE '^(truncate|sfdisk --quiet|resize2fs) ' "$STUB_LOG")" -eq 0 ]
}

@test "size_image logs an ERROR and grows nothing when the grow would make the image larger than the host's disk, and the run goes on" {
    RESERVE=1048576
    run size_errors_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 8192 1" ]
    assert_log ERROR "The root filesystem of $IMGFILE has 8192 MB free, less than the reserve of 1048576 MB, but growing the image by 2088960 MB would make it larger than the host's disk /dev/nvme0n1 (500107862016 bytes), which it could then not be restored to; not growing it"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [ "$(grep -cE '^(truncate|sfdisk --quiet|resize2fs) ' "$STUB_LOG")" -eq 0 ]
    assert_loops_detached
}

# The grow would add 12288 MB, and the backup disk has 4 GiB free.
@test "size_image logs an ERROR and grows nothing when the backup disk has less free than the grow adds, and the run goes on" {
    mkdispatch df <<'EOF'
    '--output=avail -B1 -- '*) printf '%s\n' '     Avail' 4294967296 ;;
    '--output=used -B1 -- /') printf '%s\n' '      Used' 42949672960 ;;
EOF
    RESERVE=10240
    run size_errors_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 8192 1" ]
    assert_log ERROR "The root filesystem of $IMGFILE has 8192 MB free, less than the reserve of 10240 MB, but $BATS_TEST_TMPDIR has only 4096 MB free, less than the 12288 MB a grow adds; not growing it"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [ "$(grep -cE '^(truncate|sfdisk --quiet|resize2fs) ' "$STUB_LOG")" -eq 0 ]
    [ "$(normalized_stub_log | grep '^df --output=avail')" = "df --output=avail -B1 -- <TMP>" ]
    assert_loops_detached
}

# The file is 8 GiB larger than its table reaches, as a run stopped right after the truncate
# leaves it.
@test "size_image finishes a grow cut off after the truncate: it extends partition 2, then the filesystem, with a WARN for each" {
    seed_size "$IMGFILE" $(( FIXTURE_IMAGE_BYTES + 8589934592 ))
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 16384" ]
    assert_log WARN "Partition 2 of $IMGFILE ends at sector $(( FIXTURE_LAST_LBA )), short of the file's end at sector $(( FIXTURE_IMAGE_BYTES / 512 + 16777216 )); finishing a grow an earlier run was cut off in"
    assert_log WARN "The root filesystem of $IMGFILE is smaller than its partition; growing it to fill the partition"
    [ "$(script_log_count WARN)" -eq 2 ]
    assert_text_equal "$(grow_trace)" "sfdisk --quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 <TMP>/pi.img
sgdisk -v <TMP>/pi.img
losetup -f --show --offset 537919488 --sizelimit 54223962112 <TMP>/pi.img
e2fsck -f -y /dev/loop0
resize2fs /dev/loop0
losetup -d /dev/loop0"
}

# The table reaches the file's end, but the filesystem is still the size it had before, as a run
# stopped between sfdisk and resize2fs leaves it.
@test "size_image finishes a grow cut off before resize2fs: it checks and grows the filesystem alone" {
    seed_size "$IMGFILE" $(( FIXTURE_IMAGE_BYTES + 8589934592 ))
    seed_table $(( FIXTURE_LAST_LBA + 16777216 )) $(( FIXTURE_P2_SECTORS + 16777216 ))
    run size_then_print
    [ "$status" -eq 0 ]
    [ "$output" = "0 16384" ]
    assert_log WARN "The root filesystem of $IMGFILE is smaller than its partition; growing it to fill the partition"
    [ "$(script_log_count WARN)" -eq 1 ]
    [ "$(grep -c '^sfdisk --quiet ' "$STUB_LOG")" -eq 0 ]
    [ "$(grep -c '^resize2fs ' "$STUB_LOG")" -eq 1 ]
}

@test "size_image warns about a root filesystem not marked clean and leaves the check to the backup" {
    seed_fs "$FIXTURE_FS_BLOCKS" 2097152 'not clean'
    run size_image
    [ "$status" -eq 0 ]
    assert_log WARN "The root filesystem of $IMGFILE is not marked clean; it is checked before the copy"
    [ "$(grep -c '^e2fsck ' "$STUB_LOG")" -eq 0 ]
}

@test "read_geometry refuses an image that ends before its partition table does" {
    seed_size "$IMGFILE" 1048576
    run read_geometry
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] <TMP>/pi.img is 1048576 bytes, which ends before its partition table does (last usable sector $FIXTURE_LAST_LBA); refusing to change it; check it with sfdisk -d"
}

# This sfdisk -N 2 leaves the table as it was, as one that failed without saying so would.
@test "finish_table refuses to go on when partition 2 still falls short of the file's end after sfdisk -N 2" {
    stub_sfdisk "    '--quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 '*) cat > /dev/null ;;"
    seed_size "$IMGFILE" $(( FIXTURE_IMAGE_BYTES + 8589934592 ))
    read_geometry
    run finish_table
    [ "$status" -eq 1 ]
    assert_log ERROR "Partition 2 of $IMGFILE still ends at sector $(( FIXTURE_P2_START + FIXTURE_P2_SECTORS - 1 )), short of the file's end, after sfdisk -N 2"
    [ "$(grep -c '^sgdisk -v ' "$STUB_LOG")" -eq 0 ]
}

# After this sfdisk -N 2, sfdisk -d also shows partition 1 at another start.
@test "finish_table refuses to go on when sfdisk -N 2 changed more than the last usable sector and partition 2's size" {
    stub_sfdisk "    '--quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 '*) : > \"\$STUB_STATE/moved\" ;;&
    '-d '*/pi.img) if [[ -e \"\$STUB_STATE/moved\" ]]; then sed -e 's/start=        2048/start=        4096/' -e \"s|@IMAGE@|\$2|\" \"$FIXTURE_DIR/sfdisk-dump.txt\"; exit 0; fi ;;&"
    seed_size "$IMGFILE" $(( FIXTURE_IMAGE_BYTES + 8589934592 ))
    read_geometry
    run finish_table
    [ "$status" -eq 1 ]
    assert_log ERROR "The partition table of $IMGFILE changed in more than partition 2's size and the last usable sector; refusing to grow its filesystem; check it with sfdisk -d"
    [ "$(grep -c '^sgdisk -v ' "$STUB_LOG")" -eq 0 ]
}

@test "finish_table refuses to go on when sgdisk -v finds a problem in the grown table" {
    mkdispatch sgdisk <<'EOF'
    '-v '*) echo 'Problem: The secondary header is not at the end of the disk.' ;;
EOF
    seed_size "$IMGFILE" $(( FIXTURE_IMAGE_BYTES + 8589934592 ))
    read_geometry
    run finish_table
    [ "$status" -eq 1 ]
    assert_log ERROR "sgdisk -v finds problems in the grown partition table of $IMGFILE; check it with sgdisk -v"
}

# sfdisk 2.38 prints the first two lines on every grow; the third stands for anything else.
@test "finish_table logs sfdisk's two routine lines about a grown file as INFO and any other sfdisk stderr as a WARN" {
    stub_sfdisk "    '--quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 '*)
        printf '%s\n' 'GPT PMBR size mismatch (180000000 != 196000000) will be corrected by write.' \\
            'The backup GPT table is not on the end of the device. This problem will be corrected by write.' \\
            'The backup GPT table is corrupt, but the primary appears OK, so that will be used.' >&2 ;;&"
    seed_size "$IMGFILE" $(( FIXTURE_IMAGE_BYTES + 8589934592 ))
    read_geometry
    run finish_table
    [ "$status" -eq 0 ]
    assert_log INFO "[SFDISK] GPT PMBR size mismatch (180000000 != 196000000) will be corrected by write."
    assert_log INFO "[SFDISK] The backup GPT table is not on the end of the device. This problem will be corrected by write."
    assert_log WARN "[SFDISK] The backup GPT table is corrupt, but the primary appears OK, so that will be used."
    [ "$(script_log_count WARN)" -eq 1 ]
}

# Run start_marker, then print RECOVER, so `run` captures the status and what it set.
marker_then_print() {
    start_marker
    local rc=$?
    printf '%s\n' "$RECOVER"
    return "$rc"
}

@test "start_marker creates IMGFILE.inprogress, sets RECOVER with a WARN when an earlier run left it, and end_marker removes it" {
    run marker_then_print
    [ "$status" -eq 0 ]
    [ "$output" = FALSE ]
    [ -f "$IMGFILE.inprogress" ]
    [ ! -e "$SCRIPT_LOG" ]
    run marker_then_print
    [ "$status" -eq 0 ]
    [ "$output" = TRUE ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] <TMP>/pi.img.inprogress shows that an earlier run stopped before it finished; this run checks the root filesystem and compares file contents"
    MARKER="$IMGFILE.inprogress"
    end_marker
    [ ! -e "$IMGFILE.inprogress" ]
    [ ! -s "$STUB_LOG" ]
}

@test "start_marker refuses a marker name that is a directory or a symlink" {
    mkdir "$IMGFILE.inprogress"
    run start_marker
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] <TMP>/pi.img.inprogress exists but is not a regular file; remove it, then run again"
    rmdir "$IMGFILE.inprogress"
    touch "$BATS_TEST_TMPDIR/elsewhere"
    MSYS=winsymlinks:sys ln -s "$BATS_TEST_TMPDIR/elsewhere" "$IMGFILE.inprogress"
    [ -L "$IMGFILE.inprogress" ]
    rm "$SCRIPT_LOG"
    run start_marker
    [ "$status" -eq 1 ]
    [ ! -s "$BATS_TEST_TMPDIR/elsewhere" ]
    rm "$IMGFILE.inprogress" "$BATS_TEST_TMPDIR/elsewhere"
}

# Run trim_fs on MOUNT, then print TRIMMED_BYTES, so `run` captures the status and the total.
trim_then_print() {
    trim_fs "$1"
    local rc=$?
    printf '%s
' "$TRIMMED_BYTES"
    return "$rc"
}

# Run trim_fs on each MOUNT, then forget_notrim, as backup does after its copy.
trims_then_forget() {
    local mount
    TRIM_WORKED=FALSE TRIM_REFUSED=FALSE
    for mount; do
        trim_fs "$mount"
    done
    forget_notrim
}

# Run copy_size, then print COPY_MB, so `run` captures the status and the size.
copy_size_then_print() {
    copy_size
    local rc=$?
    printf '%s
' "$COPY_MB"
    return "$rc"
}

# Run mntimg, then the teardown, as backup does around its copy.
mount_and_release() {
    mntimg
    umount_safe
    detach_part_loops
}

@test "mntimg checks the root filesystem with e2fsck -f -y before its mount after a cut-off run or when it is not clean, once a run, and not otherwise" {
    BOOTMNT="$MNTPATH/boot"
    run mount_and_release
    [ "$status" -eq 0 ]
    [ "$(grep -c '^e2fsck ' "$STUB_LOG")" -eq 0 ]
    : > "$STUB_LOG"
    RECOVER=TRUE
    run mount_and_release
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log | grep -E '^(e2fsck|mount) ')" "e2fsck -f -y /dev/loop1
mount -o nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot"
    : > "$STUB_LOG"
    RECOVER=FALSE FS_CLEAN=FALSE
    run mount_and_release
    [ "$status" -eq 0 ]
    [ "$(grep -c '^e2fsck -f -y ' "$STUB_LOG")" -eq 1 ]
    : > "$STUB_LOG"
    FS_CHECKED=TRUE
    run mount_and_release
    [ "$status" -eq 0 ]
    [ "$(grep -c '^e2fsck ' "$STUB_LOG")" -eq 0 ]
}

@test "trim_fs adds what fstrim gave back to TRIMMED_BYTES and logs its line, and a failed fstrim is one WARN that changes nothing" {
    mkdispatch fstrim 'printf %s "${LC_ALL-unset}" > "$STUB_STATE/fstrim-locale"' <<'EOF'
    '-v '*) printf '%s: 1 GiB (1073741824 bytes) trimmed\n' "$2" ;;
EOF
    TRIMMED_BYTES=5
    run trim_then_print /mnt/x
    # fstrim alone runs in the C locale, whose English wording tells a refusal apart.
    [ "$(cat "$STUB_STATE/fstrim-locale")" = C ]
    [ "$status" -eq 0 ]
    [ "$output" -eq 1073741829 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] [FSTRIM] /mnt/x: 1 GiB (1073741824 bytes) trimmed"
    mkdispatch fstrim <<'EOF'
    '-v '*) echo "fstrim: $2: FITRIM ioctl failed: Input/output error" >&2; exit 1 ;;
EOF
    rm "$SCRIPT_LOG"
    run trim_then_print /mnt/x
    [ "$status" -eq 0 ]
    [ "$output" -eq 5 ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] fstrim on /mnt/x failed (status 1): fstrim: /mnt/x: FITRIM ioctl failed: Input/output error; the image keeps the blocks of deleted files"
    [ ! -e "$IMGFILE.notrim" ]
    # A refusal in another language is not recognised: it stays the plain WARN, every run.
    mkdispatch fstrim <<'EOF'
    '-v '*) echo "fstrim: $2: Der Discard-Vorgang wird nicht unterstuetzt" >&2; exit 1 ;;
EOF
    rm "$SCRIPT_LOG"
    run trim_then_print /mnt/x
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] fstrim on /mnt/x failed (status 1): fstrim: /mnt/x: Der Discard-Vorgang wird nicht unterstuetzt; the image keeps the blocks of deleted files"
    [ ! -e "$IMGFILE.notrim" ]
}

# A loop device on a backing filesystem that cannot punch holes refuses every discard.
@test "trim_fs warns once that the backup disk cannot give blocks back and remembers it in IMGFILE.notrim, which forget_notrim removes only after a run whose trims worked with none refused" {
    mkdispatch fstrim <<'EOF'
    '-v '*) echo "fstrim: $2: the discard operation is not supported" >&2; exit 1 ;;
EOF
    run trim_then_print /mnt/x
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] fstrim on /mnt/x failed (status 1): fstrim: /mnt/x: the discard operation is not supported; the backup disk cannot give blocks back, so the image keeps the blocks of deleted files. This is logged once; remove <TMP>/pi.img.notrim to see it again"
    [ -f "$IMGFILE.notrim" ]
    rm "$SCRIPT_LOG"
    run trim_then_print /mnt/x/boot
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] fstrim on /mnt/x/boot failed (status 1): fstrim: /mnt/x/boot: the discard operation is not supported; <TMP>/pi.img.notrim records that the backup disk cannot give blocks back"
    [ -f "$IMGFILE.notrim" ]
    # The root filesystem trims while the boot filesystem still refuses: the file stays.
    mkdispatch fstrim <<'EOF'
    '-v /mnt/x') echo "$2: 1 GiB (1073741824 bytes) trimmed" ;;
    '-v /mnt/x/boot') echo "fstrim: $2: the discard operation is not supported" >&2; exit 1 ;;
EOF
    rm "$SCRIPT_LOG"
    run trims_then_forget /mnt/x /mnt/x/boot
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] [FSTRIM] /mnt/x: 1 GiB (1073741824 bytes) trimmed
[INFO]  [TS] fstrim on /mnt/x/boot failed (status 1): fstrim: /mnt/x/boot: the discard operation is not supported; <TMP>/pi.img.notrim records that the backup disk cannot give blocks back"
    [ -f "$IMGFILE.notrim" ]
    # Both trim: the file goes, after the trims.
    mkdispatch fstrim <<'EOF'
    '-v '*) echo "$2: 1 GiB (1073741824 bytes) trimmed" ;;
EOF
    rm "$SCRIPT_LOG"
    run trims_then_forget /mnt/x /mnt/x/boot
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] [FSTRIM] /mnt/x: 1 GiB (1073741824 bytes) trimmed
[INFO]  [TS] [FSTRIM] /mnt/x/boot: 1 GiB (1073741824 bytes) trimmed
[INFO]  [TS] fstrim works on the backup disk now; removed <TMP>/pi.img.notrim"
    [ ! -e "$IMGFILE.notrim" ]
}

@test "host_table lays out the host's label, disk id and partitions, partition 2 without a size, and refuses a host table without its root partition" {
    host_table
    assert_text_equal "$HOST_TABLE" "label: gpt
label-id: 5CA1AB1E-0000-4000-8000-000000000001
unit: sectors
first-lba: 34
sector-size: 512
start=        2048, size=     1048576, type=5CA1AB1E-0000-4000-8000-00000000000A, uuid=5CA1AB1E-0000-4000-8000-000000000002
start=     1050624, type=5CA1AB1E-0000-4000-8000-00000000000B, uuid=5CA1AB1E-0000-4000-8000-000000000003
"
    [ "$HOST_P1_START $HOST_P2_START" = "2048 1050624" ]
    PARTUUID_R=5ca1ab1e-0000-4000-8000-000000000009
    run host_table
    [ "$status" -eq 1 ]
    assert_log ERROR "The partition table of /dev/nvme0n1 lacks the boot partition 5ca1ab1e-0000-4000-8000-000000000002 or the root partition 5ca1ab1e-0000-4000-8000-000000000009"
}

@test "copy_size takes the MB the copy will hold from rsync's dry run, accepts exit 24, and refuses a failed run or one without a total" {
    run copy_size_then_print
    [ "$status" -eq 0 ]
    [ "$output" -eq 10240 ]
    assert_text_equal "$(normalized_stub_log | grep '^rsync ')" "rsync -aHAX --one-file-system --dry-run --stats --exclude <TMP>/run/mnt --exclude /boot --exclude /dev --exclude /proc --exclude /sys --exclude /run --exclude /tmp --exclude /var/swap --exclude /mnt --exclude /media --exclude /lost+found --exclude /etc/udev/rules.d/70-persistent-net.rules --exclude <TMP>/image-backup.rsync.log / <TMP>/run/mnt/"
    mkdispatch rsync <<'EOF'
    *--dry-run*) echo 'Total file size: 1,048,577 bytes'; exit 24 ;;
EOF
    run copy_size_then_print
    [ "$status" -eq 0 ]
    [ "$output" -eq 2 ]
    mkdispatch rsync <<'EOF'
    *--dry-run*) echo 'rsync: [sender] opendir "/x" failed: Permission denied (13)' >&2; exit 23 ;;
EOF
    run copy_size
    [ "$status" -eq 1 ]
    assert_log ERROR 'rsync could not measure the root copy (exit 23): rsync: [sender] opendir "/x" failed: Permission denied (13)'
    mkdispatch rsync <<'EOF'
    *--dry-run*) echo 'Number of files: 3' ;;
EOF
    run copy_size
    [ "$status" -eq 1 ]
    assert_log ERROR "rsync printed no total size for the root copy"
}

# The dry run counts 10 GiB, as a sparse file of that length would, while / takes 2 GiB.
@test "copy_size sizes from what / takes when the files to copy span more, as sparse files do, with an INFO" {
    mkdispatch df <<'EOF'
    '--output=used -B1 -- /') printf '%s\n' '      Used' 2147483648 ;;
EOF
    run copy_size_then_print
    [ "$status" -eq 0 ]
    [ "$output" -eq 2048 ]
    assert_log INFO "The files to copy span 10240 MB, more than the 2048 MB / takes, as sparse files do; sizing from what / takes"
    mkdispatch df <<'EOF'
    '--output=used -B1 -- /') printf '%s\n' '      Used' ;;
EOF
    run copy_size
    [ "$status" -eq 1 ]
    assert_log ERROR "df cannot tell how much space / takes"
}

# Partition 2 starts at sector 1050624; after it come the backup table's 33 sectors, and the
# file is rounded up to a whole MiB.
@test "create_initial_image sizes partition 2 from -i's SIZE_MB, or else from the dry run plus a tenth plus twice the reserve" {
    rm "$IMGFILE"
    IMGSIZE=5000
    run create_initial_image
    [ "$status" -eq 0 ]
    assert_log INFO "Root partition of the new image: 5000 MB"
    [ "$(grep '^truncate ' "$STUB_LOG")" = "truncate -s 5781848064 $IMGFILE.partial" ]
    [ "$(grep -c '^rsync ' "$STUB_LOG")" -eq 0 ]
    rm "$IMGFILE" "$SCRIPT_LOG"
    : > "$STUB_LOG"
    IMGSIZE=""
    RESERVE=0
    run create_initial_image
    [ "$status" -eq 0 ]
    assert_log INFO "Root partition of the new image: 11264 MB"
    [ "$(grep '^truncate ' "$STUB_LOG")" = "truncate -s 12350128128 $IMGFILE.partial" ]
    assert_text_equal "$(normalized_stub_log | grep -E '^mkfs')" "mkfs.vfat -F32 -h 2048 -n bootfs /dev/loop0
mkfs.ext4 -L rootfs /dev/loop1"
    assert_loops_detached
}

# A 16 GiB host disk holds 16384 whole MiB; partition 2 starts at MiB 513, and the backup table's
# 33 sectors need one more, so partition 2 can have 15870 MB at most.
@test "create_initial_image caps partition 2 so the image fits the host's disk, with a WARN, and refuses when the copy alone does not fit" {
    rm "$IMGFILE"
    seed_disk_bytes 17179869184
    run create_initial_image
    [ "$status" -eq 0 ]
    assert_log WARN "A root partition of 19456 MB, the copy's 10240 MB, a tenth more and twice the reserve, would make the image larger than the host's disk /dev/nvme0n1 (17179869184 bytes); making it 15870 MB, which leaves 4606 MB for the reserve"
    assert_log INFO "Root partition of the new image: 15870 MB"
    [ "$(grep '^truncate ' "$STUB_LOG")" = "truncate -s 17179869184 $IMGFILE.partial" ]
    rm "$IMGFILE" "$SCRIPT_LOG"
    : > "$STUB_LOG"
    IMGSIZE=20000
    run create_initial_image
    [ "$status" -eq 0 ]
    assert_log WARN "A root partition of 20000 MB would make the image larger than the host's disk /dev/nvme0n1 (17179869184 bytes), which it could then not be restored to; making it 15870 MB"
    [ "$(grep '^truncate ' "$STUB_LOG")" = "truncate -s 17179869184 $IMGFILE.partial" ]
    rm "$IMGFILE" "$SCRIPT_LOG"
    : > "$STUB_LOG"
    IMGSIZE=""
    seed_disk_bytes 11811160064
    run create_initial_image
    [ "$status" -eq 1 ]
    assert_log ERROR "What the root copy will hold, 10240 MB and a tenth more, does not fit the largest root partition the host's disk /dev/nvme0n1 allows, 10750 MB; exclude more with -o"
    [ "$(grep -c '^truncate ' "$STUB_LOG")" -eq 0 ]
    [ ! -e "$IMGFILE" ]
}
