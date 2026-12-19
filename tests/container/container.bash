# shellcheck shell=bash
# shellcheck disable=SC2034 # LOOP and PART_* are set here for the .bats files to read
# shellcheck disable=SC2153 # IMAGE is set by the setup() of each .bats file
# -------------------------------------------------------
# image-backup container test helpers
#
# Loaded by tests/container/*.bats, which attach loop devices and mount filesystems: with
# IB_CONTAINER=1 they run in the bookworm container of ci/bookworm/Dockerfile and fail outside
# one; without it they skip. The checkout is mounted read-only at /src, and TMPDIR points at a
# scratch folder on the runner's disk.
# -------------------------------------------------------

REPO_DIR=/src

# The loop devices, mount points and writer the current test started, so that teardown touches
# only those and never runs losetup -D.
ATTACHED=()
MOUNTED=()
WRITER_PID=

# Return 0 when the tests may change this system: IB_CONTAINER=1 inside a container.
in_test_container() {
    [[ ${IB_CONTAINER:-} == 1 ]] && [[ -e /.dockerenv || -e /run/.containerenv ]]
}

# Skip the test unless IB_CONTAINER=1, and fail it when that is set on a system that is no
# container, so the suites never change a real host. Call it first in setup().
container_only() {
    [[ ${IB_CONTAINER:-} == 1 ]] || skip "runs only in the bookworm test container (IB_CONTAINER=1)"
    if ! in_test_container; then
        printf 'IB_CONTAINER=1 outside a container: nothing on this system is changed\n' >&2
        return 1
    fi
}

# Fail unless the container may control loop devices, which only the privileged run can.
privileged_only() {
    if [[ ! -w /dev/loop-control ]]; then
        printf '/dev/loop-control is not writable: this test needs the privileged run\n' >&2
        return 1
    fi
}

# Make /dev/loop0 to /dev/loop63 where the container lacks them, so that losetup --find never
# picks a number without a node.
ensure_loop_nodes() {
    local n
    for (( n = 0; n < 64; n++ )); do
        [[ -b /dev/loop$n ]] || mknod -m 0660 "/dev/loop$n" b 7 "$n"
    done
}

# Attach IMAGE at byte OFFSET, limited to SIZE bytes, read-write or, when MODE is ro, read-only.
# Sets LOOP to the device and records it for detach_attached.
attach_loop() {
    local image=$1 offset=$2 size=$3 mode=${4:-rw}
    local -a args=(--find --show --offset "$offset" --sizelimit "$size")
    [[ $mode != ro ]] || args+=(--read-only)
    LOOP="$(losetup "${args[@]}" "$image")"
    ATTACHED+=("$LOOP")
}

# Detach the loop devices this test attached, newest first, and forget them. Fails if one stays.
detach_attached() {
    local i rc=0
    for (( i = ${#ATTACHED[@]} - 1; i >= 0; i-- )); do
        losetup --detach "${ATTACHED[i]}" || rc=1
    done
    ATTACHED=()
    return "$rc"
}

# Mount device $1 on the new folder $2 with the extra mount arguments $3 and after, and record
# the folder for unmount_mounted.
mount_tracked() {
    local dev=$1 dir=$2
    shift 2
    mkdir -p "$dir"
    mount "$@" "$dev" "$dir"
    MOUNTED+=("$dir")
}

# Thaw, then unmount, the folders this test mounted, newest first, and forget them. A frozen
# filesystem would block both umount and the writer that waits on it.
unmount_mounted() {
    local i rc=0
    for (( i = ${#MOUNTED[@]} - 1; i >= 0; i-- )); do
        fsfreeze --unfreeze "${MOUNTED[i]}" 2> /dev/null || true
    done
    if [[ -n $WRITER_PID ]]; then
        kill "$WRITER_PID" 2> /dev/null || true
        wait "$WRITER_PID" 2> /dev/null || true
        WRITER_PID=
    fi
    for (( i = ${#MOUNTED[@]} - 1; i >= 0; i-- )); do
        umount "${MOUNTED[i]}" || rc=1
    done
    MOUNTED=()
    return "$rc"
}

# Set PART_OFFSET and PART_SIZE to the start and length in bytes of partition $2 of image $1.
part_range() {
    local line
    PART_OFFSET="" PART_SIZE=""
    while IFS= read -r line; do
        if [[ $line =~ ^[^[:space:]]+$2\ :\ start=\ *([0-9]+),\ size=\ *([0-9]+), ]]; then
            PART_OFFSET=$(( BASH_REMATCH[1] * 512 ))
            PART_SIZE=$(( BASH_REMATCH[2] * 512 ))
        fi
    done < <(sfdisk --dump "$1")
    [[ -n $PART_OFFSET ]]
}

# Write a sparse GPT image $1 with a boot partition of $2 MiB and a root partition of $3 MiB. The
# ids, names and attributes carry the 5ca1ab1e marker, so no real value is ever in a test.
make_gpt() {
    local image=$1 boot=${2:-16} root=${3:-32}
    truncate --size "$(( boot + root + 2 ))M" "$image"
    sgdisk --clear --disk-guid=5CA1AB1E-0000-4000-8000-000000000001 \
        --new=1:2048:+"${boot}M" --typecode=1:0700 --change-name=1:bootfs \
        --partition-guid=1:5CA1AB1E-0000-4000-8000-000000000002 --attributes=1:set:2 \
        --new=2:0:+"${root}M" --typecode=2:8300 --change-name=2:rootfs \
        --partition-guid=2:5CA1AB1E-0000-4000-8000-000000000003 "$image" > /dev/null
}

# Source the real script with its logs, lock and run folder under the test's folder.
source_script() {
    export IB_LOGFILE="$BATS_TEST_TMPDIR/image-backup.log"
    export IB_RSYNC_LIST="$BATS_TEST_TMPDIR/image-backup.rsync.log"
    export IB_RUNDIR="$BATS_TEST_TMPDIR/run"
    export IB_LOCKFILE="$BATS_TEST_TMPDIR/image-backup.lock"
    mkdir -p "$IB_RUNDIR"
    # shellcheck source=/dev/null
    source "$REPO_DIR/image-backup"
}

# Compare ACTUAL with the fixture tests/fixtures/$1 (a capture lives in grow/) after @IMAGE@ in it
# becomes the image path $3. On a mismatch print a unified diff and a base64 copy of ACTUAL, the
# path turned back into @IMAGE@, so that the file can be refreshed from the CI log.
expect_capture() {
    local name=$1 actual=$2 image=$3 file="$REPO_DIR/tests/fixtures/$1" expected=""
    [[ -f $file ]] && expected="$(< "$file")"
    expected="${expected//@IMAGE@/$image}"
    [[ $actual == "$expected" ]] && return 0
    diff -u --label expected --label actual <(printf '%s\n' "$expected") <(printf '%s\n' "$actual") >&2 || true
    printf -- '-----BEGIN CAPTURE %s-----\n' "$name" >&2
    printf '%s\n' "${actual//$image/@IMAGE@}" | base64 >&2
    printf -- '-----END CAPTURE %s-----\n' "$name" >&2
    return 1
}

# The ids of make_gpt's table, as the host's would be.
PTUUID=5CA1AB1E-0000-4000-8000-000000000001
PARTUUID_B=5CA1AB1E-0000-4000-8000-000000000002
PARTUUID_R=5CA1AB1E-0000-4000-8000-000000000003

# Make IMAGE a bootable image as a backup leaves it: make_gpt's table with a root partition of $1
# MiB (32 by default), a vfat boot partition with cmdline.txt, config.txt and a kernel*.img, and an
# ext4 root with /boot/firmware, an fstab that names both partitions by PARTUUID and the running
# kernel's modules folder. Detaches what it attached. Works in setup_file too, which has no test
# folder of its own.
make_bootable_image() {
    local mnt="${BATS_TEST_TMPDIR:-$BATS_FILE_TMPDIR}/build"
    make_gpt "$IMAGE" 64 "${1:-32}"
    part_range "$IMAGE" 1
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    mkfs.vfat -F 32 -n bootfs -i 5CA1AB1E "$LOOP" > /dev/null
    mount_tracked "$LOOP" "$mnt"
    printf 'console=serial0,115200 root=PARTUUID=%s rootwait\n' "${PARTUUID_R,,}" > "$mnt/cmdline.txt"
    printf 'arm_64bit=1\n' > "$mnt/config.txt"
    printf 'kernel 5ca1ab1e\n' > "$mnt/kernel8.img"
    unmount_mounted
    part_range "$IMAGE" 2
    attach_loop "$IMAGE" "$PART_OFFSET" "$PART_SIZE" rw
    mkfs.ext4 -q -F -L rootfs -U 5ca1ab1e-0000-4000-8000-000000000004 "$LOOP"
    mount_tracked "$LOOP" "$mnt"
    mkdir -p "$mnt/boot/firmware" "$mnt/etc" "$mnt/lib/modules/$(uname -r)"
    printf 'PARTUUID=%s /boot/firmware vfat defaults 0 2\nPARTUUID=%s / ext4 defaults,noatime 0 1\n' \
        "${PARTUUID_B,,}" "${PARTUUID_R,,}" > "$mnt/etc/fstab"
    unmount_mounted
    detach_attached
}

# Source the script and set what detect_host and preflight_target would: the image, the host's
# ids and the boot mount point inside the script's mount folder.
verify_setup() {
    source_script
    IMGFILE="$IMAGE"
    BOOTSRC=/boot/firmware
    BOOTMNT="$MNTPATH$BOOTSRC"
}

# Fail unless no loop device is backed by IMAGE and nothing is mounted at the script's mount
# folder.
assert_torn_down() {
    [ -z "$(losetup --list --noheadings --output NAME --associated "$IMAGE")" ]
    ! mountpoint -q "$IB_RUNDIR/mnt"
}

# Release what a failed verify test left: the script's mounts, then the loop devices backed by
# IMAGE. Every image belongs to one test, so no other test's device is touched.
release_script_leftovers() {
    local dir dev i
    for dir in "${IB_RUNDIR:-}/mnt/boot/firmware" "${IB_RUNDIR:-}/mnt"; do
        [[ -n ${IB_RUNDIR:-} ]] && mountpoint -q "$dir" && umount "$dir"
    done
    for dev in $(losetup --list --noheadings --output NAME --associated "$IMAGE" 2> /dev/null); do
        losetup --detach "$dev"
    done
    # Fail when a device of IMAGE is still listed after 5 s, so teardown reports what it could not
    # release. A detach can finish a moment after losetup returns, as the script's own wait allows.
    for (( i = 0; i < 25; i++ )); do
        [[ -z "$(losetup --list --noheadings --output NAME --associated "$IMAGE" 2> /dev/null)" ]] && return 0
        sleep 0.2
    done
    return 1
}

# The host's boot files and fstab, which a whole run copies into the image and its check reads,
# and a modules folder for the running kernel, so that the check has nothing to warn about.
make_host_files() {
    mkdir -p /boot/firmware "/lib/modules/$(uname -r)"
    printf 'console=serial0,115200 root=PARTUUID=%s rootwait\n' "${PARTUUID_R,,}" > /boot/firmware/cmdline.txt
    printf 'arm_64bit=1\n' > /boot/firmware/config.txt
    printf 'kernel 5ca1ab1e\n' > /boot/firmware/kernel8.img
    printf 'PARTUUID=%s /boot/firmware vfat defaults 0 2\nPARTUUID=%s / ext4 defaults,noatime 0 1\n' \
        "${PARTUUID_B,,}" "${PARTUUID_R,,}" > /etc/fstab
}

# Write the driver $1: it sources the script, replaces detect_host with the ids of make_gpt's
# image and the fixture host's names, and runs the script's own main with the arguments given.
# The host's disk is $2, /dev/nvme0n1 by default; only a grow reads its size.
write_driver() {
    cat > "$1" <<EOF
#!/bin/bash
# shellcheck source=/dev/null
source "$REPO_DIR/image-backup"
detect_host() {
    ROOT_DEV=${2:-/dev/nvme0n1} ROOT_PART=/dev/nvme0n1p2 BOOT_PART=/dev/nvme0n1p1
    ROOT_TYPE=ext4 PTTYPE=gpt PTUUID=$PTUUID PARTUUID_B=$PARTUUID_B PARTUUID_R=$PARTUUID_R
    BOOTSRC=/boot/firmware BOOTMNT="\$MNTPATH/boot/firmware" BOOT_LABEL=bootfs ROOT_LABEL=rootfs
}
main "\$@"
EOF
}

# Write the stub udevadm into folder $1: the container runs no udev, and the script only calls
# udevadm settle and ignores its status.
write_udevadm_stub() {
    mkdir -p "$1"
    printf '#!/bin/sh\nexit 0\n' > "$1/udevadm"
    chmod +x "$1/udevadm"
}
