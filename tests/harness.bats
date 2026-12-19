#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup test harness self-tests
#
# Checks helpers.bash on its own, so a characterization failure points at the
# script rather than at a stub, the seams, the driver or the golden-trace code, and
# checks that the test files that run git stay off a repository GIT_DIR names.
# -------------------------------------------------------

load helpers

# git reads no repository from the environment.
setup_file() {
    clear_git_repo_env
}

# Fresh stub directory, stub state and logs for each test.
setup() {
    stub_init
}

# Print what a run of git could change in the repository at $1 and its worktree $2: the
# refs, the local config, the worktrees with their HEADs, and the worktree's status.
repo_state() {
    git -C "$1" for-each-ref
    git -C "$1" config --local --list
    git -C "$1" worktree list --porcelain
    git -C "$2" status --porcelain
}

@test "mkstub writes a stub that logs its quoted argv, prints its fixture and exits with its status" {
    mkstub tool 3 sgdisk.txt
    run "$STUB_BIN/tool" -a 'two words' ''
    [ "$status" -eq 3 ]
    [ "$output" = "The operation has completed successfully." ]
    assert_text_equal "$(< "$STUB_LOG")" "tool -a two\\ words ''"
}

@test "A stub called without arguments logs its name alone and prints nothing without a fixture" {
    mkstub tool
    run "$STUB_BIN/tool"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    assert_text_equal "$(< "$STUB_LOG")" "tool"
}

@test "mkdispatch answers by the joined argument string and records arguments no arm matches" {
    mkdispatch probe <<'EOF'
    'a b') echo matched ;;
EOF
    run "$STUB_BIN/probe" a b
    [ "$status" -eq 0 ]
    [ "$output" = matched ]
    [ ! -s "$STUB_ERRORS" ]
    run "$STUB_BIN/probe" c
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "probe: unexpected arguments: c"
    assert_text_equal "$(< "$STUB_LOG")" $'probe a b\nprobe c'
}

@test "The losetup stub attaches the lowest free device and its query and detach forms agree" {
    stub_losetup
    run "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/a.img
    [ "$output" = /dev/loop0 ]
    run "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/b.img
    [ "$output" = /dev/loop1 ]
    run "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/a.img
    [ "$output" = /dev/loop2 ]
    run "$STUB_BIN/losetup" -j /x/a.img
    [ "$status" -eq 0 ]
    assert_text_equal "$output" $'/dev/loop0: []: (/x/a.img), offset 0, sizelimit 512\n/dev/loop2: []: (/x/a.img), offset 0, sizelimit 512'
    run "$STUB_BIN/losetup" /dev/loop1
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" /dev/loop0
    [ "$status" -eq 1 ]
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 1 ]
    run "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/c.img
    [ "$output" = /dev/loop0 ]
    run "$STUB_BIN/losetup" -d /dev/loop0
    run "$STUB_BIN/losetup" -d /dev/loop1
    run "$STUB_BIN/losetup" -d /dev/loop2
    [ "$status" -eq 0 ]
    assert_loops_detached
    assert_no_stub_errors
}

@test "The losetup stub keeps a device listed after -d while one of its partitions is mounted" {
    stub_losetup
    run "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/a.img
    [ "$output" = /dev/loop0 ]
    run "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/b.img
    [ "$output" = /dev/loop1 ]
    seed_mount /dev/loop0p2 /x/mnt ext4
    seed_mount /dev/loop10p1 /x/other vfat
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" -j /x/a.img
    [ "$output" = "/dev/loop0: []: (/x/a.img), offset 0, sizelimit 512" ]
    run "$STUB_BIN/losetup" -d /dev/loop1
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" -j /x/b.img
    [ -z "$output" ]
    : > "$STUB_STATE/mounts"
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 0 ]
    assert_loops_detached
    assert_no_stub_errors
}

@test "The losetup stub attaches read-only or read-write at an offset, lists the offset and size limit, and keeps such a device listed after -d while it is mounted" {
    stub_losetup
    run "$STUB_BIN/losetup" -f --show -r --offset 1048576 --sizelimit 536870912 /x/a.img
    [ "$output" = /dev/loop0 ]
    run "$STUB_BIN/losetup" -f --show --offset 537919488 --sizelimit 45634027520 /x/a.img
    [ "$output" = /dev/loop1 ]
    [ "$(< "$STUB_STATE/ranges/loop0")" = "1048576 536870912" ]
    [ "$(< "$STUB_STATE/ranges/loop1")" = "537919488 45634027520" ]
    run "$STUB_BIN/losetup" -j /x/a.img
    assert_text_equal "$output" $'/dev/loop0: []: (/x/a.img), offset 1048576, sizelimit 536870912\n/dev/loop1: []: (/x/a.img), offset 537919488, sizelimit 45634027520'
    run "$STUB_BIN/losetup" /dev/loop0
    [ "$output" = "/dev/loop0: []: (/x/a.img), offset 1048576, sizelimit 536870912" ]
    seed_mount /dev/loop0 /x/mnt ext4
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" /dev/loop0
    [ "$status" -eq 0 ]
    : > "$STUB_STATE/mounts"
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 0 ]
    [ ! -e "$STUB_STATE/ranges/loop0" ]
    run "$STUB_BIN/losetup" -d /dev/loop1
    assert_loops_detached
    assert_no_stub_errors
    run "$STUB_BIN/losetup" -f --show -r /x/a.img
    [ "$status" -eq 99 ]
    run "$STUB_BIN/losetup" -f --show -r --offset 1048576 --sizelimit 536870912 -P /x/a.img
    [ "$status" -eq 99 ]
    run "$STUB_BIN/losetup" -f --show -P /x/a.img
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "losetup: unsupported arguments: -f --show -r /x/a.img
losetup: unsupported arguments: -f --show -r --offset 1048576 --sizelimit 536870912 -P /x/a.img
losetup: unsupported arguments: -f --show -P /x/a.img"
}

@test "The losetup stub keeps every device it detaches from the Nth -d on once seed_sticky_detach N has run" {
    stub_losetup
    seed_sticky_detach 2
    "$STUB_BIN/losetup" -f --show --offset 0 --sizelimit 512 /x/a.img > /dev/null
    "$STUB_BIN/losetup" -f --show --offset 512 --sizelimit 512 /x/a.img > /dev/null
    run "$STUB_BIN/losetup" -d /dev/loop0
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" -d /dev/loop1
    [ "$status" -eq 0 ]
    run "$STUB_BIN/losetup" -j /x/a.img
    [ "$output" = "/dev/loop1: []: (/x/a.img), offset 512, sizelimit 512" ]
    assert_no_stub_errors
}

@test "The blockdev stub gives the size limit of a loop device attached at an offset, fails for another device and refuses any other form" {
    stub_losetup
    stub_blockdev
    "$STUB_BIN/losetup" -f --show -r --offset 1048576 --sizelimit 536870912 /x/a.img > /dev/null
    run "$STUB_BIN/blockdev" --getsize64 /dev/loop0
    [ "$status" -eq 0 ]
    [ "$output" = 536870912 ]
    run "$STUB_BIN/blockdev" --getsize64 /dev/nvme0n1
    [ "$status" -eq 0 ]
    [ "$output" = 500107862016 ]
    run --separate-stderr "$STUB_BIN/blockdev" --getsize64 /dev/loop1
    [ "$status" -eq 1 ]
    [ "$stderr" = "blockdev: cannot open /dev/loop1: No such device or address" ]
    assert_no_stub_errors
    run "$STUB_BIN/blockdev" --getsz /dev/loop0
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "blockdev: unsupported arguments: --getsz /dev/loop0"
}

@test "The mount, umount and mountpoint stubs share one table seeded from the mount fixture" {
    local dir="$BATS_TEST_TMPDIR/m"
    mkdir "$dir"
    stub_mounts
    run "$STUB_BIN/mountpoint" -q /
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mountpoint" -q /boot/firmware
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mountpoint" -q "$dir"
    [ "$status" -eq 32 ]
    run "$STUB_BIN/mount" /dev/loop0p2 "$dir"
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mountpoint" -q "$dir"
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mount"
    [ "${lines[0]}" = "/dev/nvme0n1p2 on / type ext4 (rw,noatime)" ]
    [ "${lines[-1]}" = "/dev/loop0p2 on $dir type auto (rw)" ]
    run "$STUB_BIN/umount" "$dir"
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mountpoint" -q "$dir"
    [ "$status" -eq 32 ]
    run "$STUB_BIN/umount" "$dir"
    [ "$status" -eq 32 ]
    run "$STUB_BIN/mount" /dev/loop0p1 "$BATS_TEST_TMPDIR/missing"
    [ "$status" -eq 32 ]
    assert_no_stub_errors
}

@test "stub_host stubs every command image-backup can reach" {
    stub_host
    run missing_stubs
    [ "$status" -eq 0 ]
    assert_text_equal "$output" ""
}

@test "The host stubs answer the script's identity, disk and boot queries from the fixtures" {
    stub_host
    run "$STUB_BIN/id" -u
    [ "$output" = 0 ]
    run "$STUB_BIN/flock" -n 9
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run "$STUB_BIN/blkid" /dev/nvme0n1p2 -s TYPE -o value
    [ "$output" = ext4 ]
    run "$STUB_BIN/blkid" /dev/nvme0n1 -s PTTYPE -o value
    [ "$output" = gpt ]
    run "$STUB_BIN/blkid" /dev/nvme0n1 -s PTUUID -o value
    [ "$output" = 5ca1ab1e-0000-4000-8000-000000000001 ]
    run "$STUB_BIN/blkid" /dev/nvme0n1p1 -s PARTUUID -o value
    [ "$output" = 5ca1ab1e-0000-4000-8000-000000000002 ]
    run "$STUB_BIN/blkid" /dev/nvme0n1p2 -s PARTUUID -o value
    [ "$output" = 5ca1ab1e-0000-4000-8000-000000000003 ]
    run "$STUB_BIN/blkid" /dev/nvme0n1p1 -s LABEL -o value
    [ "$output" = bootfs ]
    run "$STUB_BIN/blkid" /dev/nvme0n1p2 -s LABEL -o value
    [ "$output" = rootfs ]
    run "$STUB_BIN/df" /
    [ "${lines[1]}" = "/dev/nvme0n1p2 122000000 31457280 84442720  28% /" ]
    run "$STUB_BIN/mountpoint" -q /boot
    [ "$status" -eq 0 ]
    assert_no_stub_errors
}

# The probe's last command is a builtin, so bash runs both stubs as its children rather than
# replacing itself with the last one.
@test "The renice and ionice stubs accept only the PID of the shell that runs them, which normalized_stub_log shows as <PID>" {
    stub_host
    run bash -c '"$1" -n 10 -p "$$"; "$2" -c 2 -n 7 -p "$$"; true' probe \
        "$STUB_BIN/renice" "$STUB_BIN/ionice"
    [ "$status" -eq 0 ]
    assert_no_stub_errors
    assert_text_equal "$(normalized_stub_log)" $'renice -n 10 -p <PID>\nionice -c 2 -n 7 -p <PID>'
    run "$STUB_BIN/renice" -n 10 -p 1
    [ "$status" -eq 99 ]
    run "$STUB_BIN/ionice" -c 3 -p 1
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "renice: unexpected arguments: -n 10 -p 1
ionice: unexpected arguments: -c 3 -p 1"
}

@test "The findmnt, lsblk and sfdisk stubs place boot and root on one GPT disk and the target on /dev/sda1" {
    stub_host
    run "$STUB_BIN/findmnt" -n -o SOURCE -M /
    [ "$output" = /dev/nvme0n1p2 ]
    run "$STUB_BIN/findmnt" -n -o SOURCE -M /boot
    [ "$output" = /dev/nvme0n1p1 ]
    run "$STUB_BIN/findmnt" -n -o SOURCE -M /boot/firmware
    [ "$output" = /dev/nvme0n1p1 ]
    run "$STUB_BIN/findmnt" -n -M /boot/firmware
    [ "$status" -eq 0 ]
    run "$STUB_BIN/findmnt" -n -o SOURCE,TARGET -T /any/dir
    [ "$output" = "/dev/sda1 /mnt/backup" ]
    run "$STUB_BIN/lsblk" -no PKNAME /dev/nvme0n1p1
    [ "$output" = nvme0n1 ]
    run "$STUB_BIN/lsblk" -no PKNAME /dev/nvme0n1p2
    [ "$output" = nvme0n1 ]
    run "$STUB_BIN/sfdisk" --part-uuid /dev/nvme0n1 1
    [ "$output" = 5CA1AB1E-0000-4000-8000-000000000002 ]
    run "$STUB_BIN/sfdisk" --part-uuid /dev/nvme0n1 2
    [ "$output" = 5CA1AB1E-0000-4000-8000-000000000003 ]
    run "$STUB_BIN/sfdisk" --disk-id /any/pi.img
    [ "$output" = 5CA1AB1E-0000-4000-8000-000000000001 ]
    run "$STUB_BIN/sfdisk" --part-uuid /any/pi.img 1
    [ "$output" = 5CA1AB1E-0000-4000-8000-000000000002 ]
    run "$STUB_BIN/sfdisk" --part-uuid /any/pi.img 2
    [ "$output" = 5CA1AB1E-0000-4000-8000-000000000003 ]
    run "$STUB_BIN/sfdisk" -d /x/pi.img
    [ "${lines[2]}" = "device: /x/pi.img" ]
    [ "${lines[-1]:0:13}" = "/x/pi.img2 : " ]
    assert_no_stub_errors
}

# partx right-aligns each column.
@test "The partx stub gives each partition's start and size from the sfdisk fixture for any image, takes a re-scan and refuses other partitions" {
    stub_host
    run "$STUB_BIN/partx" -g -o START,SECTORS -n 1 /x/pi.img
    [ "$output" = "      2048    1048576" ]
    run "$STUB_BIN/partx" -g -o START,SECTORS -n 2 /x/pi.img
    [ "$output" = "   1050624   89128960" ]
    run "$STUB_BIN/partx" -u /dev/loop0
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    assert_no_stub_errors
    run "$STUB_BIN/partx" -g -o START,SECTORS -n 3 /x/pi.img
    [ "$status" -eq 99 ]
}

# The backup repairs and the verification checks partition 1 on the loop device that holds it
# alone, such as /dev/loop0; any other fsck.fat option is refused.
@test "The sgdisk, e2fsck, fsck.fat and uname stubs answer the verification's queries, and fsck.fat the backup's boot repair, with a passing check" {
    stub_host
    run "$STUB_BIN/sgdisk" -v /x/pi.img
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "No problems found. 2014 free sectors (1007.0 KiB) available in 1" ]
    run --separate-stderr "$STUB_BIN/e2fsck" -fn -E no_optimize_extents /dev/loop1
    [ "$status" -eq 0 ]
    [ "$stderr" = "e2fsck 1.47.0 (5-Feb-2023)" ]
    [ "${lines[-1]}" = "rootfs: 900000/1998848 files (0.2% non-contiguous), 7900000/7995392 blocks" ]
    run "$STUB_BIN/fsck.fat" -n /dev/loop0
    [ "$status" -eq 0 ]
    assert_text_equal "$output" $'fsck.fat 4.2 (2021-01-31)\n/dev/loop0: 41 files, 20000/130812 clusters'
    run "$STUB_BIN/fsck.fat" -a /dev/loop0
    [ "$status" -eq 0 ]
    assert_text_equal "$output" $'fsck.fat 4.2 (2021-01-31)\n/dev/loop0: 41 files, 20000/130812 clusters'
    run "$STUB_BIN/uname" -r
    [ "$output" = 6.1.0-rpi7-rpi-v8 ]
    assert_no_stub_errors
    run "$STUB_BIN/fsck.fat" -y /dev/loop0
    [ "$status" -eq 99 ]
    run "$STUB_BIN/uname" -a
    [ "$status" -eq 99 ]
}

# Partition 1 starts at sector 2048 and partition 2 at 1050624 in the sfdisk fixture.
@test "image_fs keys each partition's tree by its byte offset, and seed_image_fs fills both as a good backup leaves them" {
    export_seams
    image_fs 1
    [ "$IMAGE_FS" = "$STUB_STATE/image-fs/1048576" ]
    [ -d "$IMAGE_FS" ]
    [ ! -e "$IMAGE_FS.tags" ]
    image_fs 2 UUID=x LABEL=y
    [ "$IMAGE_FS" = "$STUB_STATE/image-fs/537919488" ]
    assert_text_equal "$(< "$IMAGE_FS.tags")" $'UUID=x\nLABEL=y'
    seed_image_fs
    image_fs 1
    assert_text_equal "$(< "$IMAGE_FS.tags")" "UUID=$IMAGE_BOOT_SERIAL"$'\nLABEL=bootfs'
    [[ "$(< "$IMAGE_FS/cmdline.txt")" == *' root=PARTUUID=5ca1ab1e-0000-4000-8000-000000000003 '* ]]
    [ -s "$IMAGE_FS/config.txt" ]
    [ -s "$IMAGE_FS/kernel8.img" ]
    image_fs 2
    assert_text_equal "$(< "$IMAGE_FS.tags")" $'UUID=5ca1ab1e-0000-4000-8000-000000000005\nLABEL=rootfs'
    [ -d "$IMAGE_FS/boot" ]
    [ -d "$IMAGE_FS/lib/modules/6.1.0-rpi7-rpi-v8" ]
    grep -q '^PARTUUID=5ca1ab1e-0000-4000-8000-000000000003  /  ' "$IMAGE_FS/etc/fstab"
    grep -q '^PARTUUID=5ca1ab1e-0000-4000-8000-000000000002  /boot  ' "$IMAGE_FS/etc/fstab"
}

# The tree stands in for the filesystem, so the mount point shows its files.
@test "A mount of a loop device at an image partition's offset shows the tree image_fs seeded, and blkid -p reports its tags" {
    local dir="$BATS_TEST_TMPDIR/m"
    mkdir "$dir"
    stub_host
    export_seams
    image_fs 2 UUID=5ca1ab1e-0000-4000-8000-000000000005 LABEL=rootfs
    mkdir -p "$IMAGE_FS/etc"
    printf 'seeded\n' > "$IMAGE_FS/etc/fstab"
    run "$STUB_BIN/losetup" -f --show -r --offset 537919488 --sizelimit 45634027520 /x/pi.img
    [ "$output" = /dev/loop0 ]
    run "$STUB_BIN/mount" -o ro,noload /dev/loop0 "$dir"
    [ "$status" -eq 0 ]
    [ "$(< "$dir/etc/fstab")" = seeded ]
    run "$STUB_BIN/blkid" -p -s UUID -o value /dev/loop0
    [ "$output" = 5ca1ab1e-0000-4000-8000-000000000005 ]
    run "$STUB_BIN/blkid" -p -s LABEL -o value /dev/loop0
    [ "$output" = rootfs ]
    run "$STUB_BIN/blkid" -p -s TYPE -o value /dev/loop0
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    run "$STUB_BIN/blkid" -p -s UUID -o value /dev/loop5
    [ "$status" -eq 2 ]
    assert_no_stub_errors
    run "$STUB_BIN/blkid" -p -s UUID -o value /dev/loop0 extra
    [ "$status" -eq 99 ]
}

@test "The sfdisk stub refuses with a stub error the forms that set an id and a dump with extra arguments" {
    stub_host
    run "$STUB_BIN/sfdisk" --disk-id /x/pi.img 5ca1ab1e-0000-4000-8000-000000000007
    [ "$status" -eq 99 ]
    run "$STUB_BIN/sfdisk" --part-uuid /dev/nvme0n1 1 5ca1ab1e-0000-4000-8000-000000000007
    [ "$status" -eq 99 ]
    run "$STUB_BIN/sfdisk" -d /x/pi.img extra
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "sfdisk: unexpected arguments: --disk-id /x/pi.img 5ca1ab1e-0000-4000-8000-000000000007
sfdisk: unexpected arguments: --part-uuid /dev/nvme0n1 1 5ca1ab1e-0000-4000-8000-000000000007
sfdisk: unexpected arguments: -d /x/pi.img extra"
}

@test "The rsync, e2fsck, sgdisk and sfdisk stubs answer the version queries from the fixtures" {
    stub_host
    run "$STUB_BIN/rsync" --version
    [ "${lines[0]}" = "rsync  version 3.2.7  protocol version 31" ]
    run --separate-stderr "$STUB_BIN/e2fsck" -V
    [ -z "$output" ]
    [ "${stderr_lines[0]}" = "e2fsck 1.47.0 (5-Feb-2023)" ]
    run "$STUB_BIN/sgdisk" --version
    [ "${lines[0]}" = "GPT fdisk (sgdisk) version 1.0.9" ]
    run "$STUB_BIN/sgdisk" -Z /x/pi.img
    [ "$output" = "The operation has completed successfully." ]
    run "$STUB_BIN/sfdisk" --version
    [ "$output" = "sfdisk from util-linux 2.38.1" ]
    assert_no_stub_errors
}

@test "The truncate stub creates a missing target empty and leaves an existing one as it is" {
    stub_host
    run "$STUB_BIN/truncate" -s 4096 "$BATS_TEST_TMPDIR/new.img"
    [ "$status" -eq 0 ]
    [ -f "$BATS_TEST_TMPDIR/new.img" ]
    [ ! -s "$BATS_TEST_TMPDIR/new.img" ]
    printf 'kept\n' > "$BATS_TEST_TMPDIR/old.img"
    run "$STUB_BIN/truncate" -s +10240M "$BATS_TEST_TMPDIR/old.img"
    [ "$status" -eq 0 ]
    [ "$(< "$BATS_TEST_TMPDIR/old.img")" = kept ]
    assert_no_stub_errors
}

@test "The stat stub reports root as the owner of every path, with 700 for a directory and 600 for a file, until seed_stat says otherwise, field by field" {
    local dir="$BATS_TEST_TMPDIR/d"
    stub_host
    mkdir "$dir"
    touch "$dir/pi.img"
    run "$STUB_BIN/stat" -c '%u %a' -- "$dir"
    [ "$output" = "0 700" ]
    run "$STUB_BIN/stat" -c '%u:%g:%a' -- "$dir/pi.img"
    [ "$output" = "0:0:600" ]
    seed_stat "$dir" 1000 1000 775
    seed_stat "$dir/pi.img" 0 0 644
    seed_stat "$dir/pi.img" 1000 100 1644
    run "$STUB_BIN/stat" -c '%u %a' -- "$dir"
    [ "$output" = "1000 775" ]
    run "$STUB_BIN/stat" -c '%u:%g:%a' -- "$dir/pi.img"
    [ "$output" = "1000:100:1644" ]
    seed_stat "$dir/pi.img" - - 0600
    run "$STUB_BIN/stat" -c '%u:%g:%a' -- "$dir/pi.img"
    [ "$output" = "1000:100:600" ]
    seed_stat "$dir/pi.img" 0 - 0000
    run "$STUB_BIN/stat" -c '%u:%g:%a' -- "$dir/pi.img"
    [ "$output" = "0:100:0" ]
    run --separate-stderr "$STUB_BIN/stat" -c '%u %a' -- "$dir/missing"
    [ "$status" -eq 1 ]
    [ "$stderr" = "stat: cannot statx '$dir/missing': No such file or directory" ]
    assert_no_stub_errors
    run "$STUB_BIN/stat" -c '%u %a' "$dir"
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "stat: unsupported arguments: -c %u %a $dir"
}

@test "The stat stub reports the filesystem type ext2/ext3 for every path until seed_fstype says otherwise" {
    stub_host
    touch "$BATS_TEST_TMPDIR/pi.img"
    run "$STUB_BIN/stat" -f -c %T -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    [ "$output" = ext2/ext3 ]
    seed_fstype msdos
    run "$STUB_BIN/stat" -f -c %T -- "$BATS_TEST_TMPDIR"
    [ "$output" = msdos ]
    run --separate-stderr "$STUB_BIN/stat" -f -c %T -- "$BATS_TEST_TMPDIR/missing"
    [ "$status" -eq 1 ]
    [ "$stderr" = "stat: cannot read file system information for '$BATS_TEST_TMPDIR/missing': No such file or directory" ]
    assert_no_stub_errors
    run "$STUB_BIN/stat" -f -c %a -- "$BATS_TEST_TMPDIR"
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "stat: unsupported arguments: -f -c %a -- $BATS_TEST_TMPDIR"
}

@test "The install stub creates its directory and the chown stub has the stat stub report root:root, and both refuse any other form" {
    stub_host
    touch "$BATS_TEST_TMPDIR/pi.img"
    run "$STUB_BIN/install" -d -m 0700 -o root -g root "$BATS_TEST_TMPDIR/run"
    [ "$status" -eq 0 ]
    [ -d "$BATS_TEST_TMPDIR/run" ]
    seed_stat "$BATS_TEST_TMPDIR/pi.img" 1000 100 644
    run "$STUB_BIN/chown" root:root -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    run "$STUB_BIN/stat" -c '%u:%g:%a' -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$output" = "0:0:644" ]
    assert_no_stub_errors
    run "$STUB_BIN/install" -d "$BATS_TEST_TMPDIR/other"
    [ "$status" -eq 99 ]
    [ ! -e "$BATS_TEST_TMPDIR/other" ]
    run "$STUB_BIN/chown" 1000 -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "install: unexpected arguments: -d $BATS_TEST_TMPDIR/other
chown: unexpected arguments: 1000 -- $BATS_TEST_TMPDIR/pi.img"
}

@test "The cp stub writes its source to its target, du and df report fixed sizes, and each refuses any other form" {
    stub_host
    printf 'image\n' > "$BATS_TEST_TMPDIR/pi.img"
    run "$STUB_BIN/cp" --sparse=always -- "$BATS_TEST_TMPDIR/pi.img" "$BATS_TEST_TMPDIR/copy.img"
    [ "$status" -eq 0 ]
    [ "$(< "$BATS_TEST_TMPDIR/copy.img")" = image ]
    run "$STUB_BIN/du" -B1 -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$output" = $'4294967296\t'"$BATS_TEST_TMPDIR/pi.img" ]
    run "$STUB_BIN/du" -BM -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$output" = $'4096M\t'"$BATS_TEST_TMPDIR/pi.img" ]
    run "$STUB_BIN/du" -BM --apparent-size -- "$BATS_TEST_TMPDIR/pi.img"
    [ "$output" = $'31746M\t'"$BATS_TEST_TMPDIR/pi.img" ]
    run "$STUB_BIN/df" --output=avail -B1 -- "$BATS_TEST_TMPDIR"
    assert_text_equal "$output" $'       Avail\n412316860416'
    run "$STUB_BIN/df" --output=avail -BM -- "$BATS_TEST_TMPDIR"
    assert_text_equal "$output" $'  Avail\n393216M'
    run "$STUB_BIN/df" --output=size,used -B1 -- "$BATS_TEST_TMPDIR/run/mnt"
    assert_text_equal "$output" $'   1B-blocks        Used\n45000000000 31420940800'
    assert_no_stub_errors
    run "$STUB_BIN/cp" "$BATS_TEST_TMPDIR/pi.img" "$BATS_TEST_TMPDIR/other.img"
    [ "$status" -eq 99 ]
    [ ! -e "$BATS_TEST_TMPDIR/other.img" ]
    run "$STUB_BIN/du" -s "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 99 ]
    run "$STUB_BIN/df" -B1 "$BATS_TEST_TMPDIR"
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "cp: unexpected arguments: $BATS_TEST_TMPDIR/pi.img $BATS_TEST_TMPDIR/other.img
du: unexpected arguments: -s $BATS_TEST_TMPDIR/pi.img
df: unexpected arguments: -B1 $BATS_TEST_TMPDIR"
}

@test "open_y_stdin and assert_stdin_unread pass a run that reads nothing and fail one that reads stdin" {
    open_y_stdin
    true <&"$STDIN_FD"
    assert_stdin_unread
    open_y_stdin
    bash -c 'read -r -n1 ans' <&"$STDIN_FD"
    run assert_stdin_unread
    [ "$status" -eq 1 ]
}

@test "The sleep stub returns at once and the apt-get stub refuses with a stub error" {
    stub_host
    SECONDS=0
    run "$STUB_BIN/sleep" 30
    [ "$status" -eq 0 ]
    # Far below the 30 s a real sleep takes, with room for a slow process start.
    (( SECONDS < 25 ))
    run "$STUB_BIN/apt-get" install -y gdisk
    [ "$status" -eq 100 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "apt-get: must not run under test: install -y gdisk"
}

@test "export_seams points SCRIPT at the real script and every IB_* seam into the test's temp directory, and unsets IB_TTY" {
    export IB_TTY=1
    export_seams
    [ -z "${IB_TTY+set}" ]
    [ "$SCRIPT" = "$REPO_DIR/image-backup" ]
    [ "$IB_LOGFILE" = "$BATS_TEST_TMPDIR/image-backup.log" ]
    [ "$IB_LOGFILE" = "$SCRIPT_LOG" ]
    [ "$IB_RSYNC_LIST" = "$BATS_TEST_TMPDIR/image-backup.rsync.log" ]
    run printenv IB_RSYNC_LIST
    [ "$output" = "$BATS_TEST_TMPDIR/image-backup.rsync.log" ]
    [ "$IB_RUNDIR" = "$BATS_TEST_TMPDIR/run" ]
    [ "$SCRIPT_MNT" = "$IB_RUNDIR/mnt" ]
    [ ! -e "$IB_RUNDIR" ]
    [ "$IB_PROC_MOUNTS" = "$STUB_STATE/proc-mounts" ]
    [ "$IB_LOCKFILE" = "$BATS_TEST_TMPDIR/image-backup.lock" ]
    [ "$IB_BOOTSRC" = /boot ]
    [ "$IB_TODAY" = 2000-01-08 ]
    run printenv IB_TODAY
    [ "$output" = 2000-01-08 ]
    run printenv IB_LOGFILE
    [ "$output" = "$SCRIPT_LOG" ]
    run printenv IB_LOCKFILE
    [ "$output" = "$BATS_TEST_TMPDIR/image-backup.lock" ]
}

@test "assert_stubs_win passes while every stub comes first and names a stub that is missing" {
    stub_host
    assert_stubs_win
    rm "$STUB_BIN/sgdisk"
    run assert_stubs_win
    [ "$status" -eq 1 ]
    [[ "$output" == "sgdisk resolves to "*", not its stub" ]]
    [ ! -s "$STUB_LOG" ]
}

@test "write_proc_mounts writes the stub mount table in /proc/mounts format" {
    stub_mounts
    seed_mount /dev/loop0p2 "$BATS_TEST_TMPDIR/mnt" ext4
    export_seams
    write_proc_mounts
    local -a table
    mapfile -t table < "$IB_PROC_MOUNTS"
    [ "${#table[@]}" -eq 13 ]
    [ "${table[0]}" = "/dev/nvme0n1p2 / ext4 rw,noatime 0 0" ]
    [ "${table[9]}" = "/dev/nvme0n1p1 /boot/firmware vfat rw,noatime,fmask=0022,dmask=0022,codepage=437,iocharset=ascii,shortname=mixed,errors=remount-ro 0 0" ]
    [ "${table[12]}" = "/dev/loop0p2 $BATS_TEST_TMPDIR/mnt ext4 rw,noatime 0 0" ]
}

@test "The mount and umount stubs rewrite IB_PROC_MOUNTS after every change to the table" {
    local dir="$BATS_TEST_TMPDIR/m"
    local -a table
    mkdir "$dir"
    stub_mounts
    export_seams
    run "$STUB_BIN/mount" /dev/loop0p2 "$dir"
    [ "$status" -eq 0 ]
    mapfile -t table < "$IB_PROC_MOUNTS"
    [ "${#table[@]}" -eq 13 ]
    [ "${table[12]}" = "/dev/loop0p2 $dir auto rw 0 0" ]
    run "$STUB_BIN/umount" "$dir"
    [ "$status" -eq 0 ]
    mapfile -t table < "$IB_PROC_MOUNTS"
    [ "${#table[@]}" -eq 12 ]
    [ "${table[11]}" != "/dev/loop0p2 $dir auto rw 0 0" ]
    assert_no_stub_errors
}

@test "The mount stub lists the options of mount -o after rw, or alone when they hold ro, in its table and in IB_PROC_MOUNTS" {
    local dir="$BATS_TEST_TMPDIR/m"
    local -a table
    mkdir "$dir" "$dir/boot"
    stub_mounts
    export_seams
    run "$STUB_BIN/mount" -o nosuid,nodev,noexec /dev/loop0p2 "$dir"
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mount"
    [ "${lines[-1]}" = "/dev/loop0p2 on $dir type auto (rw,nosuid,nodev,noexec)" ]
    mapfile -t table < "$IB_PROC_MOUNTS"
    [ "${table[-1]}" = "/dev/loop0p2 $dir auto rw,nosuid,nodev,noexec 0 0" ]
    run "$STUB_BIN/mount" -o ro,nosuid,nodev,noexec /dev/loop1 "$dir/boot"
    [ "$status" -eq 0 ]
    run "$STUB_BIN/mount"
    [ "${lines[-1]}" = "/dev/loop1 on $dir/boot type auto (ro,nosuid,nodev,noexec)" ]
    run "$STUB_BIN/mount" -o nosuid /dev/loop0p1
    [ "$status" -eq 99 ]
    assert_text_equal "$(< "$STUB_ERRORS")" "mount: unsupported arguments: -o nosuid /dev/loop0p1"
}

@test "use_driver runs the real script's definitions, then its overrides, then main with the driver's arguments" {
    stub_host
    export_seams
    use_driver <<'EOF'
main() { printf '%s\n' "${0##*/}" "$@"; declare -F detect_host; }
EOF
    [ "$SCRIPT" = "$BATS_TEST_TMPDIR/driver/image-backup" ]
    run_script -g 1 'two words'
    [ "$status" -eq 0 ]
    assert_text_equal "$output" $'image-backup\n-g\n1\ntwo words\ndetect_host'
    [ ! -s "$STUB_LOG" ]
    [ ! -e "$SCRIPT_LOG" ]
}

@test "use_cleanup_marker's driver applies its overrides and marks the trace when cleanup runs" {
    stub_host
    export_seams
    use_cleanup_marker 'main() { trap cleanup EXIT; exit 3; }'
    [ "$SCRIPT" = "$BATS_TEST_TMPDIR/driver/image-backup" ]
    run_script
    [ "$status" -eq 3 ]
    assert_text_equal "$(< "$STUB_LOG")" cleanup
    assert_log ERROR "image-backup exited with status 3"
}

@test "The log assertions accept the script's line format and reject any other line" {
    SCRIPT_LOG="$BATS_TEST_TMPDIR/sample.log"
    printf '%s\n' '[INFO]  [2000-01-01 03:00:00] Backup finished successfully' \
        '[ERROR] [2000-01-01 03:00:01] Loop partitions not found' > "$SCRIPT_LOG"
    assert_log_contract
    assert_log INFO "Backup finished successfully"
    assert_log ERROR "Loop partitions not found"
    run assert_log WARN "Backup finished successfully"
    [ "$status" -eq 1 ]
    run refute_log "Loop partitions not found"
    [ "$status" -eq 1 ]
    refute_log "Loop partitions"
    [ "$(script_log_lines)" -eq 2 ]
    printf '%s\n' 'Backup finished successfully' >> "$SCRIPT_LOG"
    run assert_log_contract
    [ "$status" -eq 1 ]
}

@test "script_log_count counts the lines of one level and prints 0 without a log" {
    SCRIPT_LOG="$BATS_TEST_TMPDIR/sample.log"
    run script_log_count ERROR
    [ "$output" = 0 ]
    printf '%s\n' '[ERROR] [2000-01-01 03:00:00] one' '[INFO]  [2000-01-01 03:00:00] two' \
        '[ERROR] [2000-01-01 03:00:01] three' > "$SCRIPT_LOG"
    run script_log_count ERROR
    [ "$output" = 2 ]
    run script_log_count INFO
    [ "$output" = 1 ]
    run script_log_count WARN
    [ "$output" = 0 ]
}

@test "assert_clean_run fails on a log line outside the contract, a stub error or an unstubbed command" {
    local stderr=''
    SCRIPT_LOG="$BATS_TEST_TMPDIR/sample.log"
    printf '%s\n' '[INFO]  [2000-01-01 03:00:00] Backup finished successfully' > "$SCRIPT_LOG"
    assert_clean_run
    printf '%s\n' 'Backup finished successfully' >> "$SCRIPT_LOG"
    run assert_clean_run
    [ "$status" -eq 1 ]
    rm "$SCRIPT_LOG"
    printf '%s\n' 'blkid: unexpected arguments: /dev/nvme0n1 -s PTUUID' > "$STUB_ERRORS"
    run assert_clean_run
    [ "$status" -eq 1 ]
    : > "$STUB_ERRORS"
    assert_clean_run
    stderr='image-backup: line 1: partx: command not found'
    run assert_clean_run
    [ "$status" -eq 1 ]
}

@test "normalized_stub_log replaces the test's temp directory with <TMP>" {
    mkstub tool
    "$STUB_BIN/tool" "$BATS_TEST_TMPDIR/pi.img" "--exclude=$BATS_TEST_TMPDIR/mnt"
    run normalized_stub_log
    [ "$output" = "tool <TMP>/pi.img --exclude=<TMP>/mnt" ]
}

# The last line names a directory beside the temp directory's parent, which only shares its
# start with one above the temp directory and so stays as it is.
@test "normalized_stub_log prints a run of lines ending in -- and a directory above the test's temp directory as one line ending in <ABOVE-TMP>" {
    local dir="$BATS_TEST_TMPDIR"
    mkstub tool
    "$STUB_BIN/tool" -- "$BATS_TEST_TMPDIR"
    while [[ "$dir" == /?* ]]; do
        dir="${dir%/*}"
        dir="${dir:-/}"
        "$STUB_BIN/tool" -- "$dir"
    done
    "$STUB_BIN/tool" -- "$BATS_TEST_TMPDIR/pi.img"
    "$STUB_BIN/tool" -- /
    "$STUB_BIN/tool" -- "${BATS_TEST_TMPDIR%/*}x"
    run normalized_stub_log
    assert_text_equal "$output" "tool -- <TMP>
tool -- <ABOVE-TMP>
tool -- <TMP>/pi.img
tool -- <ABOVE-TMP>
tool -- ${BATS_TEST_TMPDIR%/*}x"
}

@test "normalized_script_log replaces each timestamp with [TS] and the test's temp directory with <TMP>" {
    SCRIPT_LOG="$BATS_TEST_TMPDIR/sample.log"
    printf '%s\n' "[INFO]  [2000-01-01 03:00:00] Creating initial image $BATS_TEST_TMPDIR/pi.img" \
        '[ERROR] [2000-01-01 03:00:01] Loop partitions not found' > "$SCRIPT_LOG"
    run normalized_script_log
    assert_text_equal "$output" \
        $'[INFO]  [TS] Creating initial image <TMP>/pi.img\n[ERROR] [TS] Loop partitions not found'
}

# Only the run summary line's seconds vary from run to run; its sizes and other lines stay.
@test "normalized_script_log replaces each number of seconds on the run summary line with <S>" {
    SCRIPT_LOG="$BATS_TEST_TMPDIR/sample.log"
    printf '%s\n' '[INFO]  [2000-01-01 03:00:00] Run summary: total_s=725 grow_s=0 rsync_s=612 trim_s=48 verify_s=31 generation_s=0 grown_mb=0 free_mb=- trimmed_mb=1024 alloc_mb=4096 apparent_mb=31746 disk_free_mb=393216' \
        '[INFO]  [2000-01-01 03:00:01] Copied rsync_s=12 as text' > "$SCRIPT_LOG"
    run normalized_script_log
    assert_text_equal "$output" '[INFO]  [TS] Run summary: total_s=<S> grow_s=<S> rsync_s=<S> trim_s=<S> verify_s=<S> generation_s=<S> grown_mb=0 free_mb=- trimmed_mb=1024 alloc_mb=4096 apparent_mb=31746 disk_free_mb=393216
[INFO]  [TS] Copied rsync_s=12 as text'
}

# The fd 3 redirections drop the rewrite note, which bats would otherwise print.
@test "assert_golden writes the golden under UPDATE_GOLDEN=1, then passes on a match and fails on a difference" {
    GOLDEN_DIR="$BATS_TEST_TMPDIR/golden"
    mkstub tool
    "$STUB_BIN/tool" one
    UPDATE_GOLDEN=1 assert_golden sample 3> /dev/null
    assert_text_equal "$(< "$GOLDEN_DIR/sample.trace")" "tool one"
    UPDATE_GOLDEN=0 assert_golden sample
    "$STUB_BIN/tool" two
    UPDATE_GOLDEN=0 run assert_golden sample
    [ "$status" -eq 1 ]
    assert_text_equal "$(< "$GOLDEN_DIR/sample.trace")" "tool one"
}

@test "assert_golden_log writes the normalized log under UPDATE_GOLDEN=1, then fails on a difference" {
    GOLDEN_DIR="$BATS_TEST_TMPDIR/golden"
    SCRIPT_LOG="$BATS_TEST_TMPDIR/sample.log"
    printf '%s\n' '[INFO]  [2000-01-01 03:00:00] Creating partitions' > "$SCRIPT_LOG"
    UPDATE_GOLDEN=1 assert_golden_log sample 3> /dev/null
    assert_text_equal "$(< "$GOLDEN_DIR/sample.messages")" "[INFO]  [TS] Creating partitions"
    printf '%s\n' '[INFO]  [2000-01-01 03:00:09] Creating partitions' > "$SCRIPT_LOG"
    UPDATE_GOLDEN=0 assert_golden_log sample
    printf '%s\n' '[WARN]  [2000-01-01 03:00:09] Creating partitions' > "$SCRIPT_LOG"
    UPDATE_GOLDEN=0 run assert_golden_log sample
    [ "$status" -eq 1 ]
}

@test "assert_golden refuses to rewrite a golden from a run that recorded a stub error" {
    GOLDEN_DIR="$BATS_TEST_TMPDIR/golden"
    mkstub tool
    "$STUB_BIN/tool" one
    printf '%s\n' 'tool: unexpected arguments: one' > "$STUB_ERRORS"
    UPDATE_GOLDEN=1 run assert_golden sample
    [ "$status" -eq 1 ]
    [ ! -e "$GOLDEN_DIR/sample.trace" ]
}

# git exports an absolute GIT_DIR to hooks and to commands run in a linked worktree. Each test
# file that runs git clears it in setup_file, so that a run from there writes nothing to it.
@test "release-gate.bats and release-tag.bats leave the repository that a GIT_DIR names untouched" {
    local canary="$BATS_TEST_TMPDIR/canary" worktree="$BATS_TEST_TMPDIR/wt" before
    export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
    printf '[user]\n\tname = Maintainer\n\temail = maintainer@example.com\n' > "$GIT_CONFIG_GLOBAL"
    git init -q -b main "$canary"
    git -C "$canary" commit -q --allow-empty -m "chore: start"
    git -C "$canary" worktree add -q -b wt "$worktree"
    before="$(repo_state "$canary" "$worktree")"
    GIT_DIR="$canary/.git/worktrees/wt" run --separate-stderr bats --tap \
        -f 'tag passes when GITHUB_SHA is the commit of the tag|Answering y twice' \
        "$TESTS_DIR/release-gate.bats" "$TESTS_DIR/release-tag.bats"
    if [[ "$status" -ne 0 || "$output" != "1..2"$'\n'* ]]; then
        printf 'exit status %s, output:\n%s\nstderr:\n%s\n' "$status" "$output" "$stderr" >&2
        return 1
    fi
    assert_text_equal "$(repo_state "$canary" "$worktree")" "$before"
}
