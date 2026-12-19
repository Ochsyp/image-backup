#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup verification tests
#
# Calls verify_image and the functions it runs in the sourced script against the stubs, with the
# image's filesystems seeded as the files the mount stub shows, and holds each check to its ERROR
# or WARN, every attach and mount to read-only, and every way out to a full teardown.
# -------------------------------------------------------

load helpers

# Generous, because the table tests call verify_image once per case.
export BATS_TEST_TIMEOUT=300

# The UUIDs of the fixture host's own filesystems, which an image that -i made does not share.
HOST_ROOT_UUID=5ca1ab1e-0000-4000-8000-000000000004
HOST_BOOT_UUID=5ca1-ab1e

# Stubs, the IB_* seams and the script's functions in the test's shell, the image seeded as a
# good backup of the fixture host leaves it, and the globals verify_image reads.
setup() {
    stub_init
    stub_host
    export_seams
    source_script
    seed_image_fs
    prepare_verify
}

teardown() {
    assert_clean_run
}

# Set the globals verify_image reads as detect_host and preflight_target leave them for the image
# pi.img of the fixture host in the test's temp directory, make the run directory as
# prepare_rundir does, and clear the stub log.
prepare_verify() {
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    touch "$IMGFILE"
    detect_host
    mkdir -p "$IB_RUNDIR"
    : > "$STUB_LOG"
}

# Start a table case: fresh stubs and stub state, the image seeded as a good backup leaves it, and
# no log. The globals prepare_verify set stay. The case then breaks one thing before
# expect_failure.
new_case() {
    CASE_N=$(( ${CASE_N:-0} + 1 ))
    stub_init
    stub_host
    seed_image_fs
    rm -f "$SCRIPT_LOG"
}

# Replace the image's cmdline.txt with the line given.
write_cmdline() {
    image_fs 1
    printf '%s\n' "$1" > "$IMAGE_FS/cmdline.txt"
}

# Replace the image's /etc/fstab with the lines given.
write_fstab() {
    image_fs 2
    printf '%s\n' "$@" > "$IMAGE_FS/etc/fstab"
}

# Fail unless every loop device in the stub log is attached read-only at an offset with a size
# limit, with no partition scan, and every mount is read-only with the options verify_image uses.
assert_read_only() {
    local line rc=0
    while IFS= read -r line; do
        case "$line" in
            'losetup -f --show -r --offset '[0-9]*' --sizelimit '[0-9]*' '*) ;;
            'mount -o ro\,noload\,nosuid\,nodev\,noexec /dev/loop'*) ;;
            'mount -o ro\,nosuid\,nodev\,noexec /dev/loop'*) ;;
            'losetup -f'*|'mount '*)
                printf 'not read-only: %s\n' "$line" >&2
                rc=1 ;;
        esac
    done < "$STUB_LOG"
    return "$rc"
}

# Fail unless nothing is left attached or mounted: no loop device or offset the losetup stub
# holds, and no stub mount under the mount point.
assert_nothing_left() {
    local entry
    assert_loops_detached
    if [[ -n "$(ls -A "$STUB_STATE/ranges")" ]]; then
        printf 'offset loop devices still recorded: %s\n' "$(ls -A "$STUB_STATE/ranges")" >&2
        return 1
    fi
    while IFS= read -r entry; do
        if [[ "$entry" == *" on $SCRIPT_MNT"* ]]; then
            printf 'still mounted: %s\n' "$entry" >&2
            return 1
        fi
    done < "$STUB_STATE/mounts"
}

# Run verify_image and fail, naming the case, unless it returns 1 with MESSAGE as its only ERROR
# line and without its passing line, every attach and mount was read-only, nothing is left
# attached or mounted, and the stubs and the log contract stay clean.
expect_failure() {
    local message="$1"
    run verify_image
    if [[ "$status" -ne 1 ]] || ! assert_log ERROR "$message" \
        || [[ "$(script_log_count ERROR)" -ne 1 ]] || ! refute_log "Image $IMGFILE passed verification" \
        || ! assert_read_only || ! assert_nothing_left || ! assert_clean_run; then
        printf 'case %d (%s): status %s\n' "$CASE_N" "$message" "$status" >&2
        return 1
    fi
}

# Run verify_image in a fresh bash that sources the script, sets the globals as prepare_verify
# does, installs cleanup and the TERM handler as main does, then evaluates the function
# definitions in $1, which replace a step so that it ends the run midway.
verify_ended_by() {
    PATH="$STUB_BIN:$PATH" TMPDIR="$BATS_TEST_TMPDIR" "$BASH" -c "source \"\$1\"; IMGFILE=\"\$2\"
        detect_host; trap cleanup EXIT; trap 'on_signal TERM 15' TERM; eval \"\$3\"
        verify_image" verify-probe "$REPO_DIR/image-backup" "$IMGFILE" "$1"
}

# Print the normalized stub log from the last line that mounts the boot partition read-only on.
trace_after_boot_mount() {
    local line keep=0
    local -a trace
    mapfile -t trace < <(normalized_stub_log)
    for line in "${trace[@]}"; do
        (( keep )) && printf '%s\n' "$line"
        [[ "$line" == 'mount -o ro\,nosuid\,nodev\,noexec '* ]] && keep=1
    done
    return 0
}

@test "verify_image checks a good image read-only at each partition's offset, mounts both partitions read-only and tears everything down" {
    run verify_image
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log)" "sgdisk -v <TMP>/pi.img
sfdisk --disk-id <TMP>/pi.img
sfdisk --part-uuid <TMP>/pi.img 1
sfdisk --part-uuid <TMP>/pi.img 2
partx -g -o START\\,SECTORS -n 1 <TMP>/pi.img
losetup -f --show -r --offset 1048576 --sizelimit 536870912 <TMP>/pi.img
blockdev --getsize64 /dev/loop0
partx -g -o START\\,SECTORS -n 2 <TMP>/pi.img
losetup -f --show -r --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
blockdev --getsize64 /dev/loop1
e2fsck -fn -E no_optimize_extents /dev/loop1
fsck.fat -n /dev/loop0
mount -o ro\\,noload\\,nosuid\\,nodev\\,noexec /dev/loop1 <TMP>/run/mnt
mount -o ro\\,nosuid\\,nodev\\,noexec /dev/loop0 <TMP>/run/mnt/boot
uname -r
sleep 2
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
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Verifying <TMP>/pi.img read-only
[INFO]  [TS] [SGDISK] No problems found. 2014 free sectors (1007.0 KiB) available in 1
[INFO]  [TS] [SGDISK] segments, the largest of which is 2014 (1007.0 KiB) in size.
[INFO]  [TS] Created read-only loop device /dev/loop0 for partition 1
[INFO]  [TS] Created read-only loop device /dev/loop1 for partition 2
[INFO]  [TS] [E2FSCK] Pass 1: Checking inodes, blocks, and sizes
[INFO]  [TS] [E2FSCK] Pass 2: Checking directory structure
[INFO]  [TS] [E2FSCK] Pass 3: Checking directory connectivity
[INFO]  [TS] [E2FSCK] Pass 4: Checking reference counts
[INFO]  [TS] [E2FSCK] Pass 5: Checking group summary information
[INFO]  [TS] [E2FSCK] rootfs: 900000/1998848 files (0.2% non-contiguous), 7900000/7995392 blocks
[INFO]  [TS] [E2FSCK] e2fsck 1.47.0 (5-Feb-2023)
[INFO]  [TS] [FSCK-FAT] fsck.fat 4.2 (2021-01-31)
[INFO]  [TS] [FSCK-FAT] /dev/loop0: 41 files, 20000/130812 clusters
[INFO]  [TS] Mounted ROOT read-only at <TMP>/run/mnt
[INFO]  [TS] Mounted BOOT read-only at <TMP>/run/mnt/boot
[INFO]  [TS] Unmounted BOOT
[INFO]  [TS] Unmounted ROOT
[INFO]  [TS] Unmounted image and cleaned mount points
[INFO]  [TS] Loop device /dev/loop0 removed
[INFO]  [TS] Loop device /dev/loop1 removed
[INFO]  [TS] Image <TMP>/pi.img passed verification"
    assert_read_only
    assert_nothing_left
    [ ! -e "$SCRIPT_MNT" ]
}

@test "verify_image logs one ERROR, returns 1 and tears down for a bad partition table, id, geometry, loop device size or filesystem, or a root that will not mount" {
    new_case
    mkdispatch sgdisk <<'EOF'
    '-v '*) printf '%s\n' 'Problem: The CRC for the main partition table is invalid.' '' 'Identified 1 problems!' ;;
EOF
    expect_failure "sgdisk -v did not report 'No problems found' for $IMGFILE (status 0)"
    assert_log INFO "[SGDISK] Problem: The CRC for the main partition table is invalid."

    new_case
    stub_sfdisk "'--disk-id '*) echo 5ca1ab1e-0000-4000-8000-000000000007 ;;"
    expect_failure "Image $IMGFILE has disk id '5ca1ab1e-0000-4000-8000-000000000007', not the host's PTUUID 5ca1ab1e-0000-4000-8000-000000000001"

    new_case
    stub_sfdisk "'--part-uuid '*' 1') echo 5CA1AB1E-0000-4000-8000-000000000003 ;;"
    expect_failure "Partition 1 of $IMGFILE has PARTUUID '5CA1AB1E-0000-4000-8000-000000000003', not the host's boot PARTUUID 5ca1ab1e-0000-4000-8000-000000000002"

    new_case
    stub_sfdisk "'--part-uuid '*' 2') exit 1 ;;"
    expect_failure "Partition 2 of $IMGFILE has PARTUUID '', not the host's root PARTUUID 5ca1ab1e-0000-4000-8000-000000000003"

    # Partition 1 is still attached, checked and detached.
    new_case
    stub_partx "'-g -o START,SECTORS -n 2 '*) exit 1 ;;"
    expect_failure "Cannot read the start and size of partition 2 of $IMGFILE: partx gave '' and ''"
    [ "$(grep -c '^fsck.fat -n /dev/loop0$' "$STUB_LOG")" -eq 1 ]

    # The file ends 512 bytes into partition 2, so its loop device is that much short.
    new_case
    mkdispatch blockdev <<'EOF'
    '--getsize64 /dev/loop0') echo 536870912 ;;
    '--getsize64 /dev/loop1') echo 45634027008 ;;
EOF
    expect_failure "Loop device /dev/loop1 for partition 2 of $IMGFILE has size '45634027008', not the partition's 45634027520 bytes"
    [ "$(grep -c '^losetup -d /dev/loop1$' "$STUB_LOG")" -eq 1 ]

    new_case
    mkdispatch e2fsck <<'EOF'
    '-fn -E no_optimize_extents /dev/loop1') echo 'rootfs: ********** WARNING: Filesystem still has errors **********'; exit 4 ;;
EOF
    expect_failure "e2fsck -n on partition 2 of $IMGFILE returned 4 (errors found, or an operational failure)"
    assert_log INFO "[E2FSCK] rootfs: ********** WARNING: Filesystem still has errors **********"

    new_case
    mkdispatch fsck.fat <<'EOF'
    '-n /dev/loop0') echo '0x41: Dirty bit is set. Fs was not properly unmounted and some data may be corrupt.'; exit 1 ;;
EOF
    expect_failure "fsck.fat -n on partition 1 of $IMGFILE returned 1 (errors found, or an operational failure)"

    new_case
    mkdispatch mount <<'EOF'
    '-o ro,noload,nosuid,nodev,noexec /dev/loop1 '*) echo 'mount: wrong fs type' >&2; exit 32 ;;
EOF
    expect_failure "Could not mount partition 2 of $IMGFILE read-only at $SCRIPT_MNT"
}

@test "verify_image logs one ERROR, returns 1 and tears down for a missing boot mount point, boot file or kernel, or a cmdline.txt whose root= is missing or names another partition" {
    new_case
    image_fs 2
    rm -r "$IMAGE_FS/boot"
    expect_failure "The image has no directory /boot to mount its boot partition at"

    new_case
    image_fs 1
    : > "$IMAGE_FS/config.txt"
    expect_failure "The image's boot partition has no config.txt, or an empty one"

    new_case
    image_fs 1
    rm "$IMAGE_FS/config.txt"
    expect_failure "The image's boot partition has no config.txt, or an empty one"

    # check_cmdline_root has no line to read and logs nothing of its own.
    new_case
    image_fs 1
    : > "$IMAGE_FS/cmdline.txt"
    expect_failure "The image's boot partition has no cmdline.txt, or an empty one"

    new_case
    image_fs 1
    rm "$IMAGE_FS/kernel8.img"
    expect_failure "The image's boot partition has no kernel*.img"

    new_case
    write_cmdline "console=tty1 root=PARTUUID=$PARTUUID_B rootfstype=ext4 rootwait"
    expect_failure "The image's cmdline.txt gives root=PARTUUID=$PARTUUID_B, which is not its partition 2"

    new_case
    write_cmdline "console=tty1 rootfstype=ext4 rootwait"
    expect_failure "The image's cmdline.txt has no root= parameter"

    # An empty root= after a good one is the one the kernel takes.
    new_case
    write_cmdline "root=PARTUUID=$PARTUUID_R console=tty1 root= rootwait"
    expect_failure "The image's cmdline.txt has no root= parameter"

    new_case
    write_cmdline "console=tty1 root=UUID=$HOST_ROOT_UUID rootwait"
    expect_failure "The image's cmdline.txt gives root=UUID=$HOST_ROOT_UUID, which is not its partition 2"

    new_case
    write_cmdline "console=tty1 root=LABEL=writable rootwait"
    expect_failure "The image's cmdline.txt gives root=LABEL=writable, which is not its partition 2"
}

@test "verify_image logs one ERROR, returns 1 and tears down for a missing fstab, or one whose / or boot line is missing or names another partition" {
    new_case
    image_fs 2
    rm "$IMAGE_FS/etc/fstab"
    expect_failure "The image has no /etc/fstab"

    new_case
    write_fstab "UUID=$HOST_ROOT_UUID / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts / from UUID=$HOST_ROOT_UUID, which is not its partition 2"

    new_case
    write_fstab "PARTUUID=$PARTUUID_R / ext4 defaults,noatime 0 1" \
        "UUID=$HOST_BOOT_UUID /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts /boot from UUID=$HOST_BOOT_UUID, which is not its partition 1"

    new_case
    write_fstab "PARTUUID=$PARTUUID_B / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts / from PARTUUID=$PARTUUID_B, which is not its partition 2"

    new_case
    write_fstab "PARTUUID=$PARTUUID_R / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_R /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts /boot from PARTUUID=$PARTUUID_R, which is not its partition 1"

    new_case
    write_fstab "LABEL=writable / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts / from LABEL=writable, which is not its partition 2"

    # A label compares case and all, as a mount by label does; the root filesystem's is rootfs.
    new_case
    write_fstab "LABEL=ROOTFS / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts / from LABEL=ROOTFS, which is not its partition 2"

    # Every line for / counts, not only the first.
    new_case
    write_fstab "PARTUUID=$PARTUUID_R / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2" "UUID=$HOST_ROOT_UUID / ext4 defaults 0 1"
    expect_failure "The image's /etc/fstab mounts / from UUID=$HOST_ROOT_UUID, which is not its partition 2"

    new_case
    write_fstab "# PARTUUID=$PARTUUID_R / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab has no line for /"

    new_case
    write_fstab "PARTUUID=$PARTUUID_R / ext4 defaults,noatime 0 1" \
        "PARTUUID=$PARTUUID_B /boot/firmware vfat defaults 0 2"
    expect_failure "The image's /etc/fstab has no line for /boot"
}

# The fstab's last line names a filesystem of the host, which -i gave the image new UUIDs for, on
# a mount point other than / and the boot one; only those two lines count.
@test "verify_image passes UUID= and LABEL= in cmdline.txt and fstab that name the image's own filesystems, in either case, and skips every other fstab line" {
    write_cmdline "console=tty1 root=UUID=5CA1AB1E-0000-4000-8000-000000000005 rootwait"
    write_fstab "  # comment" "" "LABEL=rootfs / ext4 defaults,noatime 0 1" \
        "UUID=${IMAGE_BOOT_SERIAL,,} /boot vfat defaults 0 2" "UUID=$HOST_ROOT_UUID /srv/old ext4 defaults,nofail 0 2"
    run verify_image
    [ "$status" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 0 ]
    assert_log INFO "Image $IMGFILE passed verification"
    assert_text_equal "$(grep '^blkid ' "$STUB_LOG")" "blkid -p -s UUID -o value /dev/loop1
blkid -p -s LABEL -o value /dev/loop1
blkid -p -s UUID -o value /dev/loop0"
    rm "$SCRIPT_LOG"
    : > "$STUB_LOG"
    write_cmdline "console=tty1 root=LABEL=rootfs rootwait"
    write_fstab "PARTUUID=${PARTUUID_R^^} / ext4 defaults,noatime 0 1" "LABEL=bootfs /boot vfat defaults 0 2"
    run verify_image
    [ "$status" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 0 ]
    assert_nothing_left
}

# mount decodes \040 to a blank and drops one pair of quotes around a tag's value; here the boot
# filesystem's label holds a blank. A value without its closing quote names no partition, and an
# ERROR quotes the source as the fstab spells it.
@test "verify_image reads each fstab source as mount does, octal escapes decoded and the quotes around a tag's value dropped" {
    image_fs 1 "UUID=$IMAGE_BOOT_SERIAL" "LABEL=boot fs"
    write_fstab "PARTUUID=\"$PARTUUID_R\" / ext4 defaults,noatime 0 1" 'LABEL=boot\040fs /boot vfat defaults 0 2'
    run verify_image
    [ "$status" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 0 ]
    rm "$SCRIPT_LOG"
    write_fstab "UUID='5CA1AB1E-0000-4000-8000-000000000005' / ext4 defaults 0 1" \
        'LABEL="boot\040fs" /boot vfat defaults 0 2'
    run verify_image
    [ "$status" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 0 ]
    assert_nothing_left

    new_case
    write_fstab "PARTUUID=\"$PARTUUID_R / ext4 defaults,noatime 0 1" "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    expect_failure "The image's /etc/fstab mounts / from PARTUUID=\"$PARTUUID_R, which is not its partition 2"

    new_case
    write_fstab "PARTUUID=$PARTUUID_R / ext4 defaults,noatime 0 1" 'LABEL=boot\040fs /boot vfat defaults 0 2'
    expect_failure "The image's /etc/fstab mounts /boot from LABEL=boot\\040fs, which is not its partition 1"
}

# The kernel takes the last root= on the line, and the firmware reads only the first line.
@test "verify_image only warns about a root= or fstab source it cannot check and about missing modules, takes the last root= and the first line, and passes" {
    write_cmdline "console=tty1 root=PARTUUID=$PARTUUID_B root=/dev/mmcblk0p2 rootwait"
    image_fs 1
    printf '%s\n' "root=PARTUUID=$PARTUUID_B" >> "$IMAGE_FS/cmdline.txt"
    write_fstab "/dev/mmcblk0p2 / ext4 defaults,noatime 0 1" "/dev/mmcblk0p1 /boot vfat defaults 0 2"
    image_fs 2
    rm -r "$IMAGE_FS/lib/modules/6.1.0-rpi7-rpi-v8"
    run verify_image
    [ "$status" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    assert_text_equal "$(normalized_script_log | grep '^\[WARN\]')" "[WARN]  [TS] The image's cmdline.txt gives root=/dev/mmcblk0p2, which cannot be checked against its partition 2
[WARN]  [TS] The image's /etc/fstab mounts / from /dev/mmcblk0p2, which cannot be checked against its partition 2
[WARN]  [TS] The image's /etc/fstab mounts /boot from /dev/mmcblk0p1, which cannot be checked against its partition 1
[WARN]  [TS] The image has no /lib/modules/6.1.0-rpi7-rpi-v8 for the running kernel"
    assert_log INFO "Image $IMGFILE passed verification"
    assert_nothing_left
}

@test "verify_image runs every check that a failed one does not block, logs an ERROR for each failure and still tears down" {
    mkdispatch sgdisk <<'EOF'
    '-v '*) echo 'Identified 1 problems!' ;;
EOF
    mkdispatch e2fsck <<'EOF'
    '-fn -E no_optimize_extents /dev/loop1') exit 8 ;;
EOF
    mkdispatch fsck.fat <<'EOF'
    '-n /dev/loop0') exit 1 ;;
EOF
    write_cmdline "console=tty1 rootwait"
    write_fstab "PARTUUID=$PARTUUID_B /boot vfat defaults 0 2"
    image_fs 1
    rm "$IMAGE_FS/kernel8.img"
    run verify_image
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log | grep -E '^\[(ERROR|WARN)\]')" "[ERROR] [TS] sgdisk -v did not report 'No problems found' for <TMP>/pi.img (status 0)
[ERROR] [TS] e2fsck -n on partition 2 of <TMP>/pi.img returned 8 (errors found, or an operational failure)
[ERROR] [TS] fsck.fat -n on partition 1 of <TMP>/pi.img returned 1 (errors found, or an operational failure)
[ERROR] [TS] The image's boot partition has no kernel*.img
[ERROR] [TS] The image's cmdline.txt has no root= parameter
[ERROR] [TS] The image's /etc/fstab has no line for /"
    refute_log "Image $IMGFILE passed verification"
    assert_read_only
    assert_nothing_left
}

# Run verify_image, then print what PART_LOOPS holds.
verify_then_print_loops() {
    verify_image
    local rc=$?
    printf '%s\n' "${PART_LOOPS[*]}"
    return "$rc"
}

# Like the kernel, the losetup stub keeps a device listed after its detach while it is mounted.
@test "verify_image returns 1 with an ERROR for each loop device it cannot detach because its partition stays mounted, and keeps both in PART_LOOPS" {
    mkstub umount 32
    run verify_then_print_loops
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "/dev/loop0 /dev/loop1" ]
    assert_text_equal "$(normalized_script_log | grep '^\[ERROR\]')" "[ERROR] [TS] Could not unmount BOOT at <TMP>/run/mnt/boot
[ERROR] [TS] Could not unmount ROOT at <TMP>/run/mnt
[ERROR] [TS] Still mounted at <TMP>/run/mnt; leaving the mount points rather than deleting through them
[ERROR] [TS] Loop device /dev/loop0 still attached to <TMP>/pi.img after detaching it
[ERROR] [TS] Loop device /dev/loop1 still attached to <TMP>/pi.img after detaching it"
    [ -d "$SCRIPT_MNT/boot" ]
}

@test "cleanup unmounts both partitions and detaches both loop devices when an err_exit or a signal ends verify_image midway" {
    run verify_ended_by 'check_fstab() { err_exit "Stopped under test"; }'
    [ "$status" -eq 1 ]
    assert_text_equal "$(normalized_script_log | tail -n 6)" "[ERROR] [TS] Stopped under test
[INFO]  [TS] Unmounted BOOT
[INFO]  [TS] Unmounted ROOT
[INFO]  [TS] Unmounted image and cleaned mount points
[INFO]  [TS] Loop device /dev/loop0 removed
[INFO]  [TS] Loop device /dev/loop1 removed"
    assert_text_equal "$(trace_after_boot_mount)" "sleep 2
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
    assert_nothing_left
    [ ! -e "$SCRIPT_MNT" ]
    rm "$SCRIPT_LOG"
    : > "$STUB_LOG"
    run verify_ended_by 'check_fstab() { kill -TERM "$$"; }'
    [ "$status" -eq 143 ]
    assert_text_equal "$(normalized_script_log | tail -n 6)" "[ERROR] [TS] Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop).
[INFO]  [TS] Unmounted BOOT
[INFO]  [TS] Unmounted ROOT
[INFO]  [TS] Unmounted image and cleaned mount points
[INFO]  [TS] Loop device /dev/loop0 removed
[INFO]  [TS] Loop device /dev/loop1 removed"
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_nothing_left
}

# This losetup sends a TERM to the shell running verify_image as soon as it has attached partition
# 2, so the trap runs the moment the attach returns, before blockdev checks the device.
@test "cleanup detaches the read-only loop device that a signal arriving during its attach leaves" {
    run verify_ended_by 'losetup() {
        command losetup "$@"
        local rc=$?
        [[ "$*" != *" --offset 537919488 "* ]] || kill -TERM "$$"
        return "$rc"
    }'
    [ "$status" -eq 143 ]
    assert_text_equal "$(normalized_script_log | tail -n 4)" "[INFO]  [TS] Created read-only loop device /dev/loop0 for partition 1
[ERROR] [TS] Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop).
[INFO]  [TS] Loop device /dev/loop0 removed
[INFO]  [TS] Loop device /dev/loop1 removed"
    assert_text_equal "$(normalized_stub_log | tail -n 5)" "losetup -f --show -r --offset 537919488 --sizelimit 45634027520 <TMP>/pi.img
losetup -d /dev/loop0
losetup -d /dev/loop1
udevadm settle --timeout=10
losetup -j <TMP>/pi.img"
    assert_nothing_left
}

# A signal that arrives during the read-only mount runs its trap as soon as the mount returns, so
# the flag that tells cleanup to unmount must already be set by then.
@test "cleanup unmounts the read-only root that a signal arriving during its mount leaves" {
    run verify_ended_by 'mount() {
        command mount "$@"
        local rc=$?
        [[ "$*" != *ro,noload* ]] || kill -TERM "$$"
        return "$rc"
    }'
    [ "$status" -eq 143 ]
    assert_log ERROR "Backup aborted: received SIGTERM (killed externally -- host shutdown, reboot or an operator stop)."
    [ "$(script_log_count ERROR)" -eq 1 ]
    assert_log INFO "Unmounted ROOT"
    assert_read_only
    assert_nothing_left
    [ ! -e "$SCRIPT_MNT" ]
}

# The kernel splits its command line on every isspace character, so a carriage return ends a word.
@test "verify_image takes root= as the kernel does when cmdline.txt ends its line in CRLF" {
    write_cmdline "console=tty1 rootwait root=PARTUUID=$PARTUUID_R"$'\r'
    run verify_image
    [ "$status" -eq 0 ]
    [ "$(script_log_count ERROR)" -eq 0 ]
    assert_log INFO "Image $IMGFILE passed verification"
    assert_nothing_left

    new_case
    write_cmdline "console=tty1 rootwait root=PARTUUID=$PARTUUID_B"$'\r'
    expect_failure "The image's cmdline.txt gives root=PARTUUID=$PARTUUID_B, which is not its partition 2"
    [[ "$(< "$SCRIPT_LOG")" != *$'\r'* ]]
}

# Attach both partitions read-only as verify_image does, mount nothing, then run cleanup with the
# umount stub failing for the boot partition's mount point, set up as a mount of /dev/loop0.
cleanup_with_boot_stuck() {
    attach_part 1
    attach_part 2
    mkdir -p "$SCRIPT_MNT/boot"
    seed_mount /dev/loop0 "$SCRIPT_MNT/boot" vfat
    : > "$STUB_LOG"
    cleanup
}

# Nothing is mounted as far as MNTED knows, so umount_safe leaves the stuck mount alone.
@test "cleanup detaches every device left in PART_LOOPS after umount_safe and logs an ERROR for one that stays attached" {
    run cleanup_with_boot_stuck
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_stub_log | head -n 2)" $'losetup -d /dev/loop0\nlosetup -d /dev/loop1'
    assert_text_equal "$(normalized_script_log | grep -v '^\[INFO\]  \[TS\] Created read-only')" "[ERROR] [TS] Loop device /dev/loop0 still attached to <TMP>/pi.img after detaching it
[INFO]  [TS] Loop device /dev/loop1 removed
[ERROR] [TS] Teardown at exit left loop device(s) /dev/loop0 attached to <TMP>/pi.img"
    [ "$(< "$STUB_STATE/loops")" = "/dev/loop0 $IMGFILE" ]
}

# Print PART_START and PART_SECTORS after part_geometry on partition 1, or its status when it fails.
geometry_or_status() {
    part_geometry 1 || { printf 'status %s\n' "$?"; return 0; }
    printf '%s %s\n' "$PART_START" "$PART_SECTORS"
}

# Each case is what partx prints for partition 1, then what part_geometry makes of it.
@test "part_geometry takes partx's start and size of a partition only as positive whole numbers" {
    local answer want
    while IFS='|' read -r answer want; do
        stub_partx "'-g -o START,SECTORS -n 1 '*) printf '%s\n' '$answer' ;;"
        rm -f "$SCRIPT_LOG"
        run geometry_or_status
        if [[ "$status" -ne 0 || "$output" != "$want" ]]; then
            printf 'partx %s: %s\n' "$answer" "$output" >&2
            return 1
        fi
        if [[ "$want" == status* ]] && ! assert_log ERROR "Cannot read the start and size of partition 1 of $IMGFILE: partx gave '${answer%% *}' and '${answer#* }'"; then
            return 1
        fi
    done <<'EOF'
      2048    1048576|2048 1048576
2048 1048576|2048 1048576
0 1048576|status 1
2048 0|status 1
02048 1048576|status 1
2048 1e6|status 1
-2048 1048576|status 1
EOF
}

@test "release_stale_mounts releases the read-only mounts and the loop devices at offsets that a killed verify_image left, deepest mount first" {
    "$STUB_BIN/losetup" -f --show -r --offset 1048576 --sizelimit 536870912 "$IMGFILE" > /dev/null
    "$STUB_BIN/losetup" -f --show -r --offset 537919488 --sizelimit 45634027520 "$IMGFILE" > /dev/null
    mkdir -p "$SCRIPT_MNT/boot"
    seed_mount /dev/loop1 "$SCRIPT_MNT" ext4
    seed_mount /dev/loop0 "$SCRIPT_MNT/boot" vfat
    write_proc_mounts
    : > "$STUB_LOG"
    run release_stale_mounts
    [ "$status" -eq 0 ]
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] Releasing stale mount at <TMP>/run/mnt/boot left by an earlier run
[WARN]  [TS] Releasing stale mount at <TMP>/run/mnt left by an earlier run
[WARN]  [TS] Detaching stale loop device /dev/loop0 backed by <TMP>/pi.img
[WARN]  [TS] Detaching stale loop device /dev/loop1 backed by <TMP>/pi.img"
    assert_text_equal "$(normalized_stub_log)" "umount <TMP>/run/mnt/boot
umount <TMP>/run/mnt
losetup -j <TMP>/pi.img
losetup -d /dev/loop0
losetup -d /dev/loop1
udevadm settle --timeout=10
losetup -j <TMP>/pi.img"
    assert_nothing_left
    [ ! -e "$SCRIPT_MNT" ]
}
