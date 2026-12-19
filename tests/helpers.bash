# shellcheck shell=bash
# -------------------------------------------------------
# image-backup test helpers
#
# Sourced by every .bats file in tests/ through `load helpers`. It sources the repository
# standard's lib.bash first and redefines some of its helpers (stub_init and mkstub keep this
# repository's own form). Builds PATH stubs for each external command image-backup can reach,
# exports the IB_* seams that keep the real script's log and mounts in the test's temp directory,
# writes drivers that override functions before main runs, and compares golden traces.
# -------------------------------------------------------

# shellcheck source=.github/standard/tests/lib.bash
source "${BASH_SOURCE[0]%/*}/../.github/standard/tests/lib.bash"

bats_require_minimum_version 1.5.0

# =======================================================
#                    PATHS AND SETUP
# =======================================================

# Locations the helpers read. The harness self-test points GOLDEN_DIR at a
# throwaway directory to exercise UPDATE_GOLDEN without touching tests/golden/.
TESTS_DIR="$BATS_TEST_DIRNAME"
REPO_DIR="${TESTS_DIR%/*}"
FIXTURE_DIR="$TESTS_DIR/fixtures"
GOLDEN_DIR="$TESTS_DIR/golden"

# Every external command image-backup can reach on the tested paths; stub_host stubs each
# one, so no real disk tool runs and nothing needs root. Builtins, the text tools (awk, sed,
# cut, sort, grep, date, mkdir, rm, chmod, chgrp, mktemp, cat) and the path tools realpath,
# mv and ln stay real. apt-get is unreachable and stubbed to refuse, so a call fails a test.
STUBBED_COMMANDS=(id flock renice ionice mount umount mountpoint findmnt lsblk blkid losetup
    blockdev partx udevadm sgdisk sfdisk truncate sync sleep e2fsck fsck.fat resize2fs tune2fs
    fstrim rsync df du cp mkfs.vfat mkfs.ext4 fatlabel e2label stat chown install uname fsfreeze
    setsid apt-get)

# The geometry of the image in fixtures/sfdisk-dump.txt, which the stubs start from: its last
# usable sector, the start and size of partition 2, the file's size in bytes, and the 4 KiB
# blocks of an ext4 filesystem that fills partition 2.
FIXTURE_LAST_LBA=90179583
FIXTURE_P2_START=1050624
FIXTURE_P2_SECTORS=89128960
FIXTURE_IMAGE_BYTES=$(( (FIXTURE_LAST_LBA + 34) * 512 ))
FIXTURE_FS_BLOCKS=$(( FIXTURE_P2_SECTORS / 8 ))

# Shell code defining image_size, which prints the size in bytes the stubs give file $1: the last
# one truncate set for it in $STUB_STATE/sizes, or else that of the fixture image. A name and the
# same name with .partial share one size, as the rename that ends -i keeps it. Embedded in the
# stat, truncate and sfdisk stubs, so they agree on how large the image is.
IFS= read -r -d '' _IMAGE_SIZE_READER <<'EOF' || true
image_size() {
    local bytes path size=""
    if [[ -f "${STUB_STATE:?}/sizes" ]]; then
        while read -r bytes path; do
            [[ "${path%.partial}" == "${1%.partial}" ]] && size="$bytes"
        done < "$STUB_STATE/sizes"
    fi
    printf '%s\n' "${size:-$FIXTURE_IMAGE_BYTES}"
}
EOF

# The mkdispatch arm answering `rsync --version` from its fixture. require_tools runs
# that query on every run past the lock, so every rsync stub carries this arm.
printf -v RSYNC_VERSION_ARM '    --version) cat %q ;;' "$FIXTURE_DIR/rsync-version.txt"

# Create the per-test stub directory, stub state and empty logs, and export the
# variables the stubs read at run time. Call from setup() before any other helper.
stub_init() {
    export STUB_BIN="$BATS_TEST_TMPDIR/bin"
    export STUB_STATE="$BATS_TEST_TMPDIR/state"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    export STUB_ERRORS="$BATS_TEST_TMPDIR/stub-errors.log"
    # A second call, as for the next case of a table test, also drops the offsets of loop devices
    # and the seeded image.
    [[ -d "$STUB_STATE" ]] && rm -rf -- "$STUB_STATE/ranges" "$STUB_STATE/image-fs"
    mkdir -p "$STUB_BIN" "$STUB_STATE/ranges" "$STUB_STATE/image-fs"
    : > "$STUB_LOG"
    : > "$STUB_ERRORS"
    : > "$STUB_STATE/loops"
    : > "$STUB_STATE/mounts"
    : > "$STUB_STATE/stat"
    : > "$STUB_STATE/fstype"
    : > "$STUB_STATE/sizes"
    export FIXTURE_LAST_LBA FIXTURE_P2_START FIXTURE_IMAGE_BYTES
    # The image's table and its root filesystem: the fixture's, with 8 GiB free and clean.
    printf '%s %s\n' "$FIXTURE_LAST_LBA" "$FIXTURE_P2_SECTORS" > "$STUB_STATE/table"
    printf '%s %s clean\n' "$FIXTURE_FS_BLOCKS" 2097152 > "$STUB_STATE/fs"
}

# Have the stubs report the image's partition table with last usable sector LAST and partition 2
# of SECTORS sectors, as a grow cut off before or after its sfdisk -N 2 leaves it.
seed_table() {
    printf '%s %s\n' "$1" "$2" > "$STUB_STATE/table"
}

# Have truncate, stat and sfdisk see file PATH as BYTES long.
seed_size() {
    printf '%s %s\n' "$2" "$1" >> "$STUB_STATE/sizes"
}

# Have tune2fs report the image's root filesystem with BLOCKS 4 KiB blocks, FREE of them free,
# and STATE, clean or "not clean".
seed_fs() {
    printf '%s %s %s\n' "$1" "$2" "$3" > "$STUB_STATE/fs"
}

# Unset the variables through which git names a repository, such as GIT_DIR and
# GIT_INDEX_FILE, which git exports to hooks and to commands run in a linked worktree, so
# that git in a test acts only on the repositories the test creates. Call first in setup_file.
clear_git_repo_env() {
    local -a names
    mapfile -t names < <(git rev-parse --local-env-vars)
    unset "${names[@]}"
}

# =======================================================
#                     STUB WRITERS
# =======================================================

# Shared opening of every stub, after its shebang and STUB_NAME line. It appends
# "NAME ARGS" to $STUB_LOG in one write, each argument printf %q-quoted, and
# defines stub_error, which records a complaint for assert_no_stub_errors.
IFS= read -r -d '' _STUB_PROLOGUE <<'EOF' || true
stub_error() { printf '%s: %s\n' "$STUB_NAME" "$*" >> "${STUB_ERRORS:?}"; }
if (( $# )); then printf -v _stub_args ' %q' "$@"; else _stub_args=''; fi
printf '%s%s\n' "$STUB_NAME" "$_stub_args" >> "${STUB_LOG:?}"
EOF

# Write the executable stub $STUB_BIN/NAME: shebang, name, the shared prologue,
# then the body read from stdin. Replaces any earlier stub of the same name. While
# _STUB_DEFER_CHMOD is set the file is left for the caller to chmod, as stub_host does.
_stub_write() {
    local name="$1" path="$STUB_BIN/$1" body
    IFS= read -r -d '' body || true
    printf '#!/bin/bash\nSTUB_NAME=%q\n%s%s' "$name" "$_STUB_PROLOGUE" "$body" > "$path"
    [[ -n "${_STUB_DEFER_CHMOD:-}" ]] || chmod +x "$path"
}

# Write a stub NAME that logs its argv, prints FIXTURE and exits RC (default 0).
# FIXTURE is a file name under tests/fixtures/ or an absolute path; without one
# the stub prints nothing. Returns 1 and writes no stub when FIXTURE is missing.
mkstub() {
    local name="$1" rc="${2:-0}" fixture="${3:-}" body=""
    if [[ -n "$fixture" ]]; then
        [[ "$fixture" == /* ]] || fixture="$FIXTURE_DIR/$fixture"
        if [[ ! -f "$fixture" ]]; then
            printf 'mkstub %s: no fixture %s\n' "$name" "$fixture" >&2
            return 1
        fi
        printf -v body 'cat %q\n' "$fixture"
    fi
    printf -v body '%sexit %d\n' "$body" "$rc"
    _stub_write "$name" <<< "$body"
}

# Write a stub NAME that logs its argv, runs the shell code PREAMBLE if given, and then runs the
# case arms read from stdin against "$*", for commands whose answer depends on their arguments.
# Arguments no arm matches are recorded as a stub error and exit 99, never silently accepted.
mkdispatch() {
    local name="$1" preamble="${2:-}" arms
    IFS= read -r -d '' arms || true
    _stub_write "$name" <<EOF
$preamble
case "\$*" in
$arms
    *) stub_error "unexpected arguments: \$*"; exit 99 ;;
esac
EOF
}

# Write a stub NAME that must never run: it logs the call, records a stub error
# and exits 100, so a test that reaches it fails instead of installing anything.
stub_refuse() {
    _stub_write "$1" <<'EOF'
stub_error "must not run under test: $*"
printf '%s: refused under test\n' "$STUB_NAME" >&2
exit 100
EOF
}

# =======================================================
#                    STATEFUL STUBS
# =======================================================

# Write a losetup stub backed by $STUB_STATE/loops, one "DEVICE FILE" line per attached device.
# `-f --show [-r] --offset N --sizelimit M FILE`, which also writes "N M" to
# $STUB_STATE/ranges/loopN, attaches the lowest free /dev/loopN; `DEV` and `-j FILE` list as losetup
# does. `-d DEV` detaches, but like the kernel exits 0 and keeps DEV listed while it or a partition
# of it is mounted, or from the Nth -d on once seed_sticky_detach N has run. A device not attached
# fails -d and DEV; other forms are stub errors, exit 99.
stub_losetup() {
    _stub_write losetup <<'EOF'
state="${STUB_STATE:?}/loops"
ranges="$STUB_STATE/ranges"
attached=()
[[ -f "$state" ]] && mapfile -t attached < "$state"
# Set note to what losetup adds after the backing file for device $1: its offset and size
# limit when it was attached with them, else nothing.
range_note() {
    local offset size
    note=""
    [[ -f "$ranges/${1##*/}" ]] || return 0
    read -r offset size < "$ranges/${1##*/}"
    note=", offset $offset, sizelimit $size"
}
case "$1" in
    -f)
        if [[ $# -eq 8 && "$2 $3 $4 $6" == '--show -r --offset --sizelimit' ]]; then
            file="$8"
            offset="$5" size="$7"
        elif [[ $# -eq 7 && "$2 $3 $5" == '--show --offset --sizelimit' ]]; then
            file="$7"
            offset="$4" size="$6"
        else
            stub_error "unsupported arguments: $*"
            exit 99
        fi
        declare -A used=()
        for entry in "${attached[@]}"; do used[${entry%% *}]=1; done
        n=0
        while [[ -n "${used[/dev/loop$n]:-}" ]]; do n=$((n + 1)); done
        printf '/dev/loop%d %s\n' "$n" "$file" >> "$state"
        printf '%s %s\n' "$offset" "$size" > "$ranges/loop$n"
        printf '/dev/loop%d\n' "$n"
        ;;
    -d)
        keep=()
        found=0
        for entry in "${attached[@]}"; do
            if [[ "${entry%% *}" == "$2" ]]; then found=1; else keep+=("$entry"); fi
        done
        if (( ! found )); then
            printf 'losetup: %s: detach failed: No such device or address\n' "$2" >&2
            exit 1
        fi
        if [[ -f "$STUB_STATE/sticky-from" ]]; then
            echo >> "$STUB_STATE/detaches"
            mapfile -t detaches < "$STUB_STATE/detaches"
            (( ${#detaches[@]} >= $(< "$STUB_STATE/sticky-from") )) && exit 0
        fi
        # The kernel only sets autoclear on a device in use, so it stays attached.
        mounted=()
        [[ -f "$STUB_STATE/mounts" ]] && mapfile -t mounted < "$STUB_STATE/mounts"
        for entry in "${mounted[@]}"; do
            [[ "$entry" == "$2 on "* || "$entry" == "$2"p[0-9]*" on "* ]] && exit 0
        done
        { (( ${#keep[@]} )) && printf '%s\n' "${keep[@]}"; } > "$state"
        rm -f -- "$ranges/${2##*/}"
        ;;
    -j)
        for entry in "${attached[@]}"; do
            [[ "${entry#* }" == "$2" ]] || continue
            range_note "${entry%% *}"
            printf '%s: []: (%s)%s\n' "${entry%% *}" "$2" "$note"
        done
        ;;
    /dev/loop*)
        for entry in "${attached[@]}"; do
            if [[ "${entry%% *}" == "$1" ]]; then
                range_note "$1"
                printf '%s: []: (%s)%s\n' "$1" "${entry#* }" "$note"
                exit 0
            fi
        done
        printf 'losetup: %s: No such device or address\n' "$1" >&2
        exit 1
        ;;
    *)
        stub_error "unsupported arguments: $*"
        exit 99
        ;;
esac
exit 0
EOF
}

# Have the blockdev stub give the host's disk /dev/nvme0n1 a size of BYTES instead of 500 GB.
seed_disk_bytes() {
    printf '%s\n' "$1" > "${STUB_STATE:?}/disk-bytes"
}

# Have the losetup stub keep every device it is asked to detach from its Nth `losetup -d` on, as
# devices the kernel cannot release stay.
seed_sticky_detach() {
    printf '%s\n' "$1" > "$STUB_STATE/sticky-from"
}

# Write a blockdev stub answering `blockdev --getsize64 DEV` with the size limit the losetup stub
# recorded for DEV, attached at an offset. For any other device it fails as the real one does for
# a device that is not there; any other form records a stub error and exits 99.
stub_blockdev() {
    _stub_write blockdev <<'EOF'
if [[ $# -ne 2 || "$1" != --getsize64 ]]; then
    stub_error "unsupported arguments: $*"
    exit 99
fi
# The host's disk is 500 GB unless seed_disk_bytes set another size.
if [[ "$2" == /dev/nvme0n1 ]]; then
    if [[ -f "${STUB_STATE:?}/disk-bytes" ]]; then cat "$STUB_STATE/disk-bytes"; else echo 500107862016; fi
    exit 0
fi
range="${STUB_STATE:?}/ranges/${2##*/}"
if [[ "$2" != /dev/loop* || ! -f "$range" ]]; then
    printf 'blockdev: cannot open %s: No such device or address\n' "$2" >&2
    exit 1
fi
read -r offset size < "$range"
printf '%s\n' "$size"
EOF
}

# Shell code defining write_proc_mounts, which writes the stub mount table to
# $IB_PROC_MOUNTS in /proc/mounts format and does nothing while IB_PROC_MOUNTS is unset.
# Evaluated here for the helpers and embedded in the mount and umount stubs, so the
# table the script reads stays live while a run mounts and unmounts.
IFS= read -r -d '' _PROC_MOUNTS_WRITER <<'EOF' || true
write_proc_mounts() {
    local entry dev rest dir type opts
    local -a entries=()
    [[ -n "${IB_PROC_MOUNTS:-}" ]] || return 0
    mapfile -t entries < "${STUB_STATE:?}/mounts"
    for entry in "${entries[@]}"; do
        dev="${entry%% on *}"
        rest="${entry#* on }"
        dir="${rest%% type *}"
        rest="${rest#* type }"
        type="${rest%% *}"
        opts="${rest#* (}"
        printf '%s %s %s %s 0 0\n' "$dev" "$dir" "$type" "${opts%)}"
    done > "$IB_PROC_MOUNTS"
}
EOF
eval "$_PROC_MOUNTS_WRITER"

# Write mount, umount and mountpoint stubs sharing $STUB_STATE/mounts, one line of `mount` output
# per filesystem, seeded with the host table in fixtures/mount.txt; a bare `mount` prints it. A
# mount is listed as "DEV on DIR type auto (rw)", (rw,OPTS) for `mount -o OPTS DEV DIR`, or (OPTS)
# when they hold ro; mounting a loop device at an image partition's offset copies its tree into DIR.
# mount and umount rewrite $IB_PROC_MOUNTS through write_proc_mounts after every change.
stub_mounts() {
    local body
    local -a seed
    mapfile -t seed < "$FIXTURE_DIR/mount.txt"
    printf '%s\n' "${seed[@]}" > "$STUB_STATE/mounts"

    IFS= read -r -d '' body <<'EOF' || true
state="${STUB_STATE:?}/mounts"
if (( $# == 0 )); then
    mapfile -t entries < "$state"
    (( ${#entries[@]} )) && printf '%s\n' "${entries[@]}"
    exit 0
fi
opts=rw
if (( $# == 4 )) && [[ "$1" == -o ]]; then
    if [[ ",$2," == *,ro,* ]]; then opts="$2"; else opts+=",$2"; fi
    shift 2
fi
if (( $# != 2 )); then
    stub_error "unsupported arguments: $*"
    exit 99
fi
if [[ ! -d "$2" ]]; then
    printf 'mount: %s: mount point does not exist.\n' "$2" >&2
    exit 32
fi
printf '%s on %s type auto (%s)\n' "$1" "$2" "$opts" >> "$state"
# The filesystem of a loop device the losetup stub attached at an offset is the tree image_fs
# seeded for that offset. command -p runs the real cp, not its stub.
range="$STUB_STATE/ranges/${1##*/}"
if [[ "$1" == /dev/loop* && -f "$range" ]]; then
    read -r offset size < "$range"
    tree="$STUB_STATE/image-fs/$offset"
    [[ ! -d "$tree" ]] || command -p cp -R -- "$tree/." "$2/"
fi
write_proc_mounts
exit 0
EOF
    _stub_write mount <<< "$_PROC_MOUNTS_WRITER$body"

    # Unmounts the most recent mount at DIR (or of DEV), as the kernel does with
    # stacked mounts.
    IFS= read -r -d '' body <<'EOF' || true
state="${STUB_STATE:?}/mounts"
if (( $# != 1 )); then
    stub_error "unsupported arguments: $*"
    exit 99
fi
mapfile -t entries < "$state"
for (( i = ${#entries[@]} - 1; i >= 0; i-- )); do
    rest="${entries[i]#* on }"
    if [[ "${rest%% type *}" == "$1" || "${entries[i]%% on *}" == "$1" ]]; then
        unset 'entries[i]'
        { (( ${#entries[@]} )) && printf '%s\n' "${entries[@]}"; } > "$state"
        write_proc_mounts
        exit 0
    fi
done
printf 'umount: %s: not mounted.\n' "$1" >&2
exit 32
EOF
    _stub_write umount <<< "$_PROC_MOUNTS_WRITER$body"

    _stub_write mountpoint <<'EOF'
state="${STUB_STATE:?}/mounts"
if [[ $# -ne 2 || "$1" != -q ]]; then
    stub_error "unsupported arguments: $*"
    exit 99
fi
mapfile -t entries < "$state"
for entry in "${entries[@]}"; do
    rest="${entry#* on }"
    [[ "${rest%% type *}" == "$2" ]] && exit 0
done
exit 32
EOF
}

# Add DEV mounted at DIR with filesystem TYPE to the stub mount table, for a mount
# point the fixture table does not hold.
seed_mount() {
    printf '%s on %s type %s (rw,noatime)\n' "$1" "$2" "$3" >> "$STUB_STATE/mounts"
}

# Write a stat stub answering `stat -c FORMAT -- PATH` for a PATH that exists: %u, %g and %a in
# FORMAT become its owner, group and mode, each from the last line for PATH in $STUB_STATE/stat
# that sets it, or else root's 0 and 0 with mode 700 for a directory and 600 for anything else.
# FORMAT %s alone prints the size image_size gives PATH, and %h or %i alone its real link count
# or inode, so hard links made with the real ln show. `stat -f -c %T -- PATH` prints the type
# seed_fstype set, ext2/ext3 without one. A missing PATH fails as the real stat does; any other
# form records a stub error and exits 99.
stub_stat() {
    local body
    IFS= read -r -d '' body <<'EOF' || true
if [[ $# -eq 5 && "$1 $2 $3 $4" == '-f -c %T --' ]]; then
    if [[ ! -e "$5" ]]; then
        printf "stat: cannot read file system information for '%s': No such file or directory\n" "$5" >&2
        exit 1
    fi
    type=ext2/ext3
    [[ -s "${STUB_STATE:?}/fstype" ]] && type="$(< "$STUB_STATE/fstype")"
    printf '%s\n' "$type"
    exit 0
fi
if [[ $# -ne 4 || "$1" != -c || "$3" != -- ]]; then
    stub_error "unsupported arguments: $*"
    exit 99
fi
if [[ ! -e "$4" ]]; then
    printf "stat: cannot statx '%s': No such file or directory\n" "$4" >&2
    exit 1
fi
case "$2" in
    %s) image_size "$4"; exit 0 ;;
    %h|%i) command -p stat -c "$2" -- "$4"; exit ;;
esac
owner=0 group=0 mode=600
[[ -d "$4" ]] && mode=700
entries=()
[[ -f "${STUB_STATE:?}/stat" ]] && mapfile -t entries < "$STUB_STATE/stat"
for entry in "${entries[@]}"; do
    read -r o g m path <<< "$entry"
    [[ "$path" == "$4" ]] || continue
    [[ "$o" == - ]] || owner="$o"
    [[ "$g" == - ]] || group="$g"
    # As %a does, without leading zeros: 0600 becomes 600 and 0000 becomes 0.
    [[ "$m" == - ]] || printf -v mode '%o' "$((8#$m))"
done
out="${2//\%u/$owner}"
out="${out//\%g/$group}"
printf '%s\n' "${out//\%a/$mode}"
EOF
    _stub_write stat <<< "$_IMAGE_SIZE_READER$body"
}

# Have the stat stub report PATH as owned by UID and GID with MODE, in octal such as 755, 0600
# or 1777. A field given as - leaves what the stub reports for it as it was.
seed_stat() {
    printf '%s %s %s %s\n' "$2" "$3" "$4" "$1" >> "$STUB_STATE/stat"
}

# Have the stat stub report TYPE, as `stat -f -c %T` prints it, such as msdos for vfat, as the
# filesystem type of every path.
seed_fstype() {
    printf '%s\n' "$1" > "$STUB_STATE/fstype"
}

# Set IMAGE_FS to the directory, created if missing, whose files the mount stub shows as the
# filesystem of image partition N, keyed by that partition's byte offset in the sfdisk fixture.
# Each TAG=VALUE given after N becomes what blkid -p reports for that filesystem, in place of any
# given before.
image_fs() {
    local n="$1"
    shift
    read_fixture_geometry
    IMAGE_FS="$STUB_STATE/image-fs/$(( ${FIXTURE_GEOMETRY[n]%% *} * 512 ))"
    mkdir -p "$IMAGE_FS"
    (( $# == 0 )) || printf '%s\n' "$@" > "$IMAGE_FS.tags"
}

# The FAT serial of the image's own boot filesystem, unlike the host's, as when -i made it. It
# stays in a variable: written right after UUID=, a serial outside the synthetic 5ca1-ab1e reads
# as a real one to the standard's privacy scan.
IMAGE_BOOT_SERIAL=5CA1-0002

# Give the image's filesystems the files a good backup of the fixture host holds, through
# image_fs: on partition 1 a cmdline.txt whose root= names partition 2 by PARTUUID, config.txt and
# kernel8.img; on partition 2 the mount point $IB_BOOTSRC, an fstab naming both partitions by
# PARTUUID and a data disk by UUID, and the modules of the release uname reports. Their labels
# are the host's; their UUIDs are not, as when -i made them.
seed_image_fs() {
    image_fs 1 "UUID=$IMAGE_BOOT_SERIAL" LABEL=bootfs
    printf '%s\n' 'console=serial0,115200 console=tty1 root=PARTUUID=5ca1ab1e-0000-4000-8000-000000000003 rootfstype=ext4 fsck.repair=yes rootwait' \
        > "$IMAGE_FS/cmdline.txt"
    printf '%s\n' '[all]' 'arm_64bit=1' > "$IMAGE_FS/config.txt"
    printf 'kernel\n' > "$IMAGE_FS/kernel8.img"
    image_fs 2 UUID=5ca1ab1e-0000-4000-8000-000000000005 LABEL=rootfs
    mkdir -p "$IMAGE_FS/etc" "$IMAGE_FS$IB_BOOTSRC" "$IMAGE_FS/lib/modules/6.1.0-rpi7-rpi-v8"
    printf '%s\n' \
        'proc            /proc           proc    defaults          0       0' \
        "PARTUUID=5ca1ab1e-0000-4000-8000-000000000002  $IB_BOOTSRC  vfat  defaults  0  2" \
        'PARTUUID=5ca1ab1e-0000-4000-8000-000000000003  /  ext4  defaults,noatime  0  1' \
        '' \
        '# The data disk' \
        'UUID=5ca1ab1e-0000-4000-8000-000000000006  /srv/app  ext4  defaults,nofail  0  2' \
        > "$IMAGE_FS/etc/fstab"
}

# =======================================================
#                      HOST STUBS
# =======================================================

# Write a blkid dispatcher answering `blkid DEV -s TAG -o value` for every
# DEV: TAG="VALUE" pair in FIXTURE, a file name under tests/fixtures/ or an absolute
# path holding classic `blkid DEV...` output, and `blkid -p -s TAG -o value DEV` for a loop device
# the losetup stub attached at an offset, from the TAG=VALUE lines image_fs gave the partition
# there. Any other query fails as in mkdispatch.
stub_blkid() {
    local fixture="$1" line dev rest arm arms="" probe
    local re='^([A-Z_]+)="([^"]*)" ?(.*)$'
    [[ "$fixture" == /* ]] || fixture="$FIXTURE_DIR/$fixture"
    while IFS= read -r line; do
        dev="${line%%:*}"
        rest="${line#*: }"
        while [[ "$rest" =~ $re ]]; do
            printf -v arm '    %q) echo %q ;;\n' \
                "$dev -s ${BASH_REMATCH[1]} -o value" "${BASH_REMATCH[2]}"
            arms+="$arm"
            rest="${BASH_REMATCH[3]}"
        done
    done < "$fixture"
    # blkid exits 2 when it finds no such tag.
    IFS= read -r -d '' probe <<'EOF' || true
    '-p -s '*' -o value /dev/loop'*)
        (( $# == 6 )) || { stub_error "unexpected arguments: $*"; exit 99; }
        range="$STUB_STATE/ranges/${6##*/}"
        [[ -f "$range" ]] || exit 2
        read -r offset size < "$range"
        tags="$STUB_STATE/image-fs/$offset.tags"
        [[ -f "$tags" ]] || exit 2
        while IFS='=' read -r tag value; do
            [[ "$tag" == "$3" ]] && { printf '%s\n' "$value"; exit 0; }
        done < "$tags"
        exit 2 ;;
EOF
    mkdispatch blkid <<< "$arms$probe"
}

# Write a blkid stub from fixtures/blkid.txt edited by the sed expression $1, for a host
# whose disk answers differ from the fixture's.
blkid_with() {
    sed -e "$1" "$FIXTURE_DIR/blkid.txt" > "$BATS_TEST_TMPDIR/blkid-edited.txt"
    stub_blkid "$BATS_TEST_TMPDIR/blkid-edited.txt"
}

# Write a findmnt dispatcher for the fixture host: / on /dev/nvme0n1p2, /boot and
# /boot/firmware on /dev/nvme0n1p1, and every directory `findmnt -T` is asked about on
# the backup disk /dev/sda1 at /mnt/backup. Case arms in $1 answer first.
stub_findmnt() {
    mkdispatch findmnt <<EOF
${1:-}
    '-n -o SOURCE -M /') echo /dev/nvme0n1p2 ;;
    '-n -o SOURCE -M /boot'|'-n -o SOURCE -M /boot/firmware') echo /dev/nvme0n1p1 ;;
    '-n -M /boot/firmware') echo '/boot/firmware /dev/nvme0n1p1 vfat rw,noatime' ;;
    '-n -o SOURCE,TARGET -T '*) echo '/dev/sda1 /mnt/backup' ;;
    '-n -o TARGET -T '*) echo / ;;
EOF
}

# Write an lsblk dispatcher placing both host partitions on disk nvme0n1.
stub_lsblk() {
    mkdispatch lsblk <<'EOF'
    '-no PKNAME /dev/nvme0n1p1'|'-no PKNAME /dev/nvme0n1p2') echo nvme0n1 ;;
EOF
}

# Write an sfdisk dispatcher from fixtures/sfdisk-dump.txt, whose GUIDs are the host's in
# the uppercase sfdisk prints: `--part-uuid DISK N` gives partition N's, and `--disk-id DISK`
# the label-id, for /dev/nvme0n1 and for any image of this host. `-d DEV` prints the dump with
# each @IMAGE@ replaced by DEV, and `-d IMAGE` the same with the last usable sector and the size
# of partition 2 from $STUB_STATE/table. The writes the script makes, `-N 2 IMAGE` and a new
# table from the script on stdin, saved to $STUB_STATE/sfdisk-script, set that table as sfdisk
# would for the size image_size gives IMAGE: partition 2 up to the last usable sector, 34
# sectors before the end. --version prints a util-linux banner. Case arms in $1 answer first.
# Any other form fails as in mkdispatch.
stub_sfdisk() {
    local dump line arm arms="${1:-}"$'\n' disk_id=""
    local re='^@IMAGE@([0-9]+) : .* uuid=([0-9A-F-]+)$'
    while IFS= read -r line; do
        if [[ "$line" == 'label-id: '* ]]; then
            disk_id="${line#label-id: }"
        elif [[ "$line" =~ $re ]]; then
            printf -v arm "    '--part-uuid '*' %s')\n        (( \$# == 3 )) || { stub_error \"unexpected arguments: \$*\"; exit 99; }\n        echo %s ;;\n" \
                "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
            arms+="$arm"
        fi
    done < "$FIXTURE_DIR/sfdisk-dump.txt"
    printf -v dump '%q' "$FIXTURE_DIR/sfdisk-dump.txt"
    mkdispatch sfdisk "$_IMAGE_SIZE_READER$_SFDISK_TABLE_WRITER" <<EOF
$arms    '--disk-id '*)
        (( \$# == 2 )) || { stub_error "unexpected arguments: \$*"; exit 99; }
        echo $disk_id ;;
    --version) echo 'sfdisk from util-linux 2.38.1' ;;
    '-d /dev/'*)
        (( \$# == 2 )) || { stub_error "unexpected arguments: \$*"; exit 99; }
        while IFS= read -r line; do printf '%s\n' "\${line//@IMAGE@/"\$2"}"; done < $dump ;;
    '-d '*)
        (( \$# == 2 )) || { stub_error "unexpected arguments: \$*"; exit 99; }
        read -r last p2 < "\$STUB_STATE/table"
        while IFS= read -r line; do
            line="\${line//@IMAGE@/"\$2"}"
            if [[ "\$line" == last-lba:* ]]; then
                line="last-lba: \$last"
            elif [[ "\$line" == "\$2"'2 : '* && "\$line" =~ ^(.*size=)\ *[0-9]+(,.*)\$ ]]; then
                printf -v line '%s%12s%s' "\${BASH_REMATCH[1]}" "\$p2" "\${BASH_REMATCH[2]}"
            fi
            printf '%s\n' "\$line"
        done < $dump ;;
    '--quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never -N 2 '*)
        (( \$# == 10 )) || { stub_error "unexpected arguments: \$*"; exit 99; }
        cat > "\$STUB_STATE/sfdisk-script"
        write_table "\${10}" ;;
    '--quiet --no-reread --no-tell-kernel --wipe never --wipe-partitions never '*)
        (( \$# == 8 )) || { stub_error "unexpected arguments: \$*"; exit 99; }
        cat > "\$STUB_STATE/sfdisk-script"
        write_table "\$8" ;;
EOF
}

# Shell code defining write_table, which sets $STUB_STATE/table as sfdisk lays out file $1 when
# partition 2 fills it: the last usable sector 34 before the end of the size image_size gives it.
IFS= read -r -d '' _SFDISK_TABLE_WRITER <<'EOF' || true
write_table() {
    local last
    last=$(( $(image_size "$1") / 512 - 34 ))
    printf '%s %s\n' "$last" $(( last - FIXTURE_P2_START + 1 )) > "$STUB_STATE/table"
}
EOF

# Set FIXTURE_GEOMETRY, indexed by partition number, to "START SECTORS" for each partition of
# fixtures/sfdisk-dump.txt.
read_fixture_geometry() {
    local line re='^@IMAGE@([0-9]+) : start= *([0-9]+), size= *([0-9]+),'
    FIXTURE_GEOMETRY=()
    while IFS= read -r line; do
        [[ "$line" =~ $re ]] && FIXTURE_GEOMETRY[BASH_REMATCH[1]]="${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
    done < "$FIXTURE_DIR/sfdisk-dump.txt"
    return 0
}

# Write a partx dispatcher answering `partx -g -o START,SECTORS -n N FILE` for any FILE with the
# start and size of partition N in fixtures/sfdisk-dump.txt, right-aligned as partx prints them,
# as for an image of this host, but the size of partition 2 from $STUB_STATE/table, and taking
# the re-scan `partx -u DEV` of a loop device. Case arms in $1 answer first.
stub_partx() {
    local n start sectors line arm arms="${1:-}"$'\n'
    read_fixture_geometry
    arms+="    '-g -o START,SECTORS -n 2 '*) read -r last p2 < \"\$STUB_STATE/table\"; printf '%10s %10s\\n' \"\$FIXTURE_P2_START\" \"\$p2\" ;;"$'\n'
    for n in "${!FIXTURE_GEOMETRY[@]}"; do
        (( n == 2 )) && continue
        read -r start sectors <<< "${FIXTURE_GEOMETRY[n]}"
        printf -v line '%10s %10s' "$start" "$sectors"
        printf -v arm "    '-g -o START,SECTORS -n %s '*) echo '%s' ;;\n" "$n" "$line"
        arms+="$arm"
    done
    mkdispatch partx <<EOF
$arms    '-u /dev/loop'*) ;;
EOF
}

# Install the default stub set: a root caller with no other copy running, the nvme host described
# by the fixtures, success from every tool that changes a disk, with sgdisk printing its completion
# line, read-only checks and a boot repair of the image that find no problem, and version banners
# from the fixtures. Tests replace single commands afterwards with mkstub or mkdispatch.
stub_host() {
    # One chmod for the whole set, because every fork is slow under Git Bash.
    local name fixture done_line report _STUB_DEFER_CHMOD=1
    mkdispatch id <<'EOF'
    -u) echo 0 ;;
EOF
    # flock takes the lock at once, as when no other copy runs.
    mkdispatch flock <<'EOF'
    '-n 9') exit 0 ;;
EOF
    # renice and ionice succeed for the PID of the shell that runs them, the run's own, which
    # normalized_stub_log shows as <PID>; any other PID is a stub error.
    mkdispatch renice <<'EOF'
    "-n 10 -p $PPID") ;;
EOF
    mkdispatch ionice <<'EOF'
    "-c 2 -n 7 -p $PPID") ;;
EOF
    # By du the image takes 4 GiB and spans 31746 MB, and by df / takes 30 GiB, the backup disk
    # has 384 GiB free, so a weekly copy and a grow fit, and the image's root filesystem, mounted
    # under run/mnt, has 12950 MB, root's reserved blocks included; cp writes its source to its
    # target with cat.
    printf -v fixture '%q' "$FIXTURE_DIR/df.txt"
    mkdispatch df <<EOF
    /) cat $fixture ;;
    '--output=used -B1 -- /') printf '%s\n' '        Used' 32212254720 ;;
    '--output=avail -B1 -- '*) printf '%s\n' '       Avail' 412316860416 ;;
    '--output=size,used -B1 -- '*/run/mnt) printf '%s\n' '   1B-blocks        Used' '45000000000 31420940800' ;;
    '--output=avail -BM -- '*) printf '%s\n' '  Avail' 393216M ;;
EOF
    mkdispatch du <<'EOF'
    '-B1 -- '*) printf '%s\t%s\n' 4294967296 "$3" ;;
    '-BM -- '*) printf '%s\t%s\n' 4096M "$3" ;;
    '-BM --apparent-size -- '*) printf '%s\t%s\n' 31746M "$4" ;;
EOF
    mkdispatch cp <<'EOF'
    '--sparse=always -- '*) cat -- "$3" > "$4" ;;
EOF
    stub_blkid blkid.txt
    stub_findmnt
    stub_lsblk
    stub_sfdisk
    stub_losetup
    stub_mounts
    # The fixture table mounts /boot/firmware; /boot is the boot filesystem export_seams
    # names through IB_BOOTSRC, and findmnt reports both.
    seed_mount /dev/nvme0n1p1 /boot vfat
    # A missing target is created empty, as the real truncate does at its full size, so a
    # later mv of it succeeds; its new size, set or added in MB, is what image_size then gives it.
    mkdispatch truncate "$_IMAGE_SIZE_READER" <<'EOF'
    '-s +'*M' '*)
        (( $# == 3 )) || { stub_error "unexpected arguments: $*"; exit 99; }
        [[ -e "$3" ]] || : > "$3"
        add="${2#+}"
        printf '%s %s\n' $(( $(image_size "$3") + ${add%M} * 1048576 )) "$3" >> "$STUB_STATE/sizes" ;;
    '-s '*)
        (( $# == 3 )) || { stub_error "unexpected arguments: $*"; exit 99; }
        [[ -e "$3" ]] || : > "$3"
        printf '%s %s\n' "$2" "$3" >> "$STUB_STATE/sizes" ;;
EOF
    mkdispatch rsync <<EOF
$RSYNC_VERSION_ARM
    *--dry-run*) printf '%s\n' 'Total file size: 10,737,418,240 bytes' 'Total transferred file size: 9,904 bytes' ;;
    *) ;;
EOF
    # A read-only check prints its passes and summary, and the first line of its banner on stderr.
    printf -v fixture '%q' "$FIXTURE_DIR/e2fsck-version.txt"
    printf -v report '%q' "$FIXTURE_DIR/e2fsck-check.txt"
    mkdispatch e2fsck <<EOF
    -V) cat $fixture >&2 ;;
    '-fn -E no_optimize_extents '*) IFS= read -r banner < $fixture; echo "\$banner" >&2; cat $report ;;
    '-f -y '*) read -r blocks free state < "\$STUB_STATE/fs"; echo "\$blocks \$free clean" > "\$STUB_STATE/fs" ;;
    *) ;;
EOF
    # tune2fs -l reports the filesystem in \$STUB_STATE/fs on the fixture's other lines. resize2fs
    # grows it to fill partition 2 of \$STUB_STATE/table, the new blocks free, and mkfs.ext4 makes
    # one that fills it with a twentieth used.
    printf -v fixture '%q' "$FIXTURE_DIR/tune2fs.txt"
    mkdispatch tune2fs <<EOF
    '-l '*)
        (( \$# == 2 )) || { stub_error "unexpected arguments: \$*"; exit 99; }
        read -r blocks free state < "\$STUB_STATE/fs"
        while IFS= read -r line; do
            case "\$line" in
                'Block count:'*) printf 'Block count:              %s\n' "\$blocks" ;;
                'Free blocks:'*) printf 'Free blocks:              %s\n' "\$free" ;;
                'Filesystem state:'*) printf 'Filesystem state:         %s\n' "\$state" ;;
                *) printf '%s\n' "\$line" ;;
            esac
        done < $fixture ;;
EOF
    mkdispatch resize2fs <<'EOF'
    /dev/loop*)
        read -r last p2 < "$STUB_STATE/table"
        read -r blocks free state < "$STUB_STATE/fs"
        echo $(( p2 / 8 )) $(( free + p2 / 8 - blocks )) "$state" > "$STUB_STATE/fs" ;;
EOF
    mkdispatch mkfs.ext4 <<'EOF'
    '-L '*)
        read -r last p2 < "$STUB_STATE/table"
        echo $(( p2 / 8 )) $(( p2 / 8 * 19 / 20 )) clean > "$STUB_STATE/fs" ;;
EOF
    mkdispatch fstrim <<'EOF'
    '-v '*) printf '%s: 1 GiB (1073741824 bytes) trimmed\n' "$2" ;;
EOF
    # The backup's repair of its partition node and the verification's read-only check both find
    # a clean boot filesystem.
    mkdispatch fsck.fat <<'EOF'
    '-n /dev/loop'*|'-a /dev/loop'*) printf '%s\n' 'fsck.fat 4.2 (2021-01-31)' "$2: 41 files, 20000/130812 clusters" ;;
EOF
    printf -v fixture '%q' "$FIXTURE_DIR/sgdisk-version.txt"
    printf -v done_line '%q' "$FIXTURE_DIR/sgdisk.txt"
    printf -v report '%q' "$FIXTURE_DIR/sgdisk-verify.txt"
    mkdispatch sgdisk <<EOF
    --version) cat $fixture ;;
    '-v '*) cat $report ;;
    *) cat $done_line ;;
EOF
    stub_partx
    stub_blockdev
    mkdispatch uname <<'EOF'
    -r) echo 6.1.0-rpi7-rpi-v8 ;;
EOF
    for name in udevadm sync sleep mkfs.vfat fatlabel e2label; do
        mkstub "$name"
    done
    # stat reports root as the owner of every path until seed_stat says otherwise, chown makes
    # it report root:root, and install creates its directory, so the run can mount beneath it.
    stub_stat
    mkdispatch chown <<'EOF'
    'root:root -- '*) printf '0 0 - %s\n' "$3" >> "$STUB_STATE/stat" ;;
EOF
    mkdispatch install <<'EOF'
    '-d -m 0700 -o root -g root '*) mkdir -p -- "${@: -1}" ;;
EOF
    # fsfreeze freezes and thaws every mount point, but fails to freeze one listed in
    # $STUB_STATE/freeze-fails and to thaw one listed in $STUB_STATE/thaw-fails. setsid starts no
    # freeze watchdog. While $STUB_STATE/watchdog-fires exists, each freeze creates the marker in
    # $IB_RUNDIR that a watchdog which fired before the copy ended would leave.
    mkdispatch fsfreeze <<'EOF'
    '-f '*)
        if [[ -e "$STUB_STATE/watchdog-fires" && -d "$IB_RUNDIR" ]]; then
            : > "$IB_RUNDIR/freeze-watchdog.fired"
        fi
        if grep -qxF -- "$2" "$STUB_STATE/freeze-fails" 2>/dev/null; then
            echo "fsfreeze: $2: freeze failed: Operation not supported" >&2
            exit 1
        fi ;;
    '-u '*)
        if grep -qxF -- "$2" "$STUB_STATE/thaw-fails" 2>/dev/null; then
            echo "fsfreeze: $2: unfreeze failed: Invalid argument" >&2
            exit 1
        fi ;;
EOF
    mkdispatch setsid <<'EOF'
    'sh -c '*) ;;
EOF
    stub_refuse apt-get
    _write_compat_mkdir
    chmod +x "$STUB_BIN"/*
}

# Git Bash's mkdir cannot apply -m when the umask removes bits the mode grants, as the
# script's umask 077 does for its 0755 mount points. Under Git Bash, write a mkdir to $STUB_BIN
# that runs the real one with umask 022, under which those modes need no change; it logs
# nothing, so traces match on every system. Elsewhere write nothing, and the real mkdir runs.
_write_compat_mkdir() {
    [[ "$OSTYPE" == msys || "$OSTYPE" == cygwin ]] || return 0
    printf '#!/bin/bash\numask 022\ncommand -p mkdir "$@"\n' > "$STUB_BIN/mkdir"
}

# Print each command in STUBBED_COMMANDS that has no executable stub in $STUB_BIN.
missing_stubs() {
    local name
    for name in "${STUBBED_COMMANDS[@]}"; do
        [[ -x "$STUB_BIN/$name" ]] || printf '%s\n' "$name"
    done
}

# =======================================================
#                   SCRIPT UNDER TEST
# =======================================================

# Point the run helpers at the real image-backup, unset IB_TTY so log() writes no console copy,
# and export the other IB_* seams: its files and mounts stay in the test's temp directory, /boot
# is the boot filesystem, and today is 2000-01-08. Sets SCRIPT, SCRIPT_LOG
# and SCRIPT_MNT, the mount point. Call after stub_init; a test may change IB_BOOTSRC,
# IB_LOCKFILE or IB_RSYNC_LIST later.
export_seams() {
    unset IB_TTY
    export SCRIPT="$REPO_DIR/image-backup"
    export SCRIPT_LOG="$BATS_TEST_TMPDIR/image-backup.log"
    export IB_RUNDIR="$BATS_TEST_TMPDIR/run"
    export SCRIPT_MNT="$IB_RUNDIR/mnt"
    export IB_LOGFILE="$SCRIPT_LOG"
    export IB_RSYNC_LIST="$BATS_TEST_TMPDIR/image-backup.rsync.log"
    export IB_PROC_MOUNTS="$STUB_STATE/proc-mounts"
    export IB_LOCKFILE="$BATS_TEST_TMPDIR/image-backup.lock"
    export IB_BOOTSRC=/boot
    export IB_TODAY=2000-01-08
}

# Fail unless every command in STUBBED_COMMANDS resolves to its stub once image-backup
# has adjusted PATH, starting from the stubs-first PATH run_script uses. Sources the
# script in a subshell, which runs nothing, so the check calls no stub.
assert_stubs_win() {
    ( source_script )
}

# Fail, naming each offender on stderr, unless every command in STUBBED_COMMANDS
# resolves to its stub in $STUB_BIN under the current PATH. The lookups go through a
# temp file because a command substitution would fork once per command.
_check_stubs_resolve() {
    local name path rc=0 report="$BATS_TEST_TMPDIR/stub-resolution"
    for name in "${STUBBED_COMMANDS[@]}"; do
        printf '%s ' "$name"
        command -v "$name" || printf '\n'
    done > "$report"
    while read -r name path; do
        if [[ "$path" != "$STUB_BIN/$name" ]]; then
            printf '%s resolves to %s, not its stub\n' "$name" "${path:-nothing}" >&2
            rc=1
        fi
    done < "$report"
    return "$rc"
}

# Source the real image-backup into the test's shell with the stubs first on PATH and
# TMPDIR in the test's temp directory, for tests that call its functions one by one.
# Call after export_seams, so the script's globals take the IB_* values. Fails, after
# sourcing, if the PATH the script leaves lets any real command beat its stub.
source_script() {
    PATH="$STUB_BIN:$PATH"
    export TMPDIR="$BATS_TEST_TMPDIR"
    # shellcheck source=image-backup
    source "$REPO_DIR/image-backup"
    _check_stubs_resolve
}

# Write $BATS_TEST_TMPDIR/driver/image-backup, which sources the real script, applies
# the function definitions read from stdin and calls main with its own arguments, and
# point SCRIPT at it. The file keeps the basename image-backup, which the usage text
# and the root check's message take from $0.
use_driver() {
    local dir="$BATS_TEST_TMPDIR/driver" overrides
    IFS= read -r -d '' overrides || true
    mkdir -p "$dir"
    printf '#!/bin/bash\nsource %q\n%smain "$@"\n' "$REPO_DIR/image-backup" "$overrides" \
        > "$dir/image-backup"
    export SCRIPT="$dir/image-backup"
}

# Write a driver as use_driver does from the function definitions in $1, if any, plus a
# cleanup that appends the line "cleanup" to $STUB_LOG before the real one runs, so the
# trace shows whether, and after which command, the EXIT trap ran.
use_cleanup_marker() {
    local marker
    IFS= read -r -d '' marker <<'EOF' || true
_cleanup_body="$(declare -f cleanup)"
eval "${_cleanup_body/cleanup/real_cleanup}"
cleanup() { local rc=$?; printf 'cleanup\n' >> "$STUB_LOG"; (exit "$rc"); real_cleanup; }
EOF
    use_driver <<< "${1:-}"$'\n'"$marker"
}

# Run $SCRIPT with the stubs first on PATH, through bats `run --separate-stderr`:
# sets status, output (stdout only) and stderr. Call after export_seams.
run_script() {
    run --separate-stderr _exec_script "$@"
}

# Write the stub mount table to IB_PROC_MOUNTS, which the mount stubs keep current from
# then on, then execute $SCRIPT with $STUB_BIN prepended to PATH and TMPDIR set to the
# test's temp directory, so run_logged's mktemp files stay inside it. Both settings
# apply to this command only.
_exec_script() {
    write_proc_mounts
    PATH="$STUB_BIN:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash "$SCRIPT" "$@"
}

# Print the usage text as usage() prints it when bash runs $SCRIPT.
usage_text() {
    cat <<EOF
Usage: $SCRIPT [options] IMGFILE
       $SCRIPT [options] -i PATH[,SIZE_MB]
Options:
  -i,--initial   PATH[,SIZE_MB] Create the image at PATH instead of naming IMGFILE; refused if it exists
  -g,--grow      MB Keep at least MB free in the image, growing it when less (0 to 1048576, default 4096; 0 never grows it)
  -o,--option    --exclude=PATTERN or --exclude-from=/FILE for the root rsync (can be repeated)
  -k,--keep      N Keep the newest N weekly copies of the image, 0 to 99 (default 3; 0 turns them off)
  --freeze-copy  FILE Copy FILE, an image file a loop device holds, while its mounted filesystems are frozen (can be repeated)
  --verify       Check the image read-only and exit, without a backup
  -h,--help      Show this help
  --version      Print the version and exit
EOF
}

# Set STUBS_ONLY_PATH to $STUB_BIN alone and stub realpath, the one tool require_tools checks
# that is otherwise left real. A run on that PATH finds no tool the host has installed, and
# log() needs none.
make_stubs_only_path() {
    mkstub realpath
    STUBS_ONLY_PATH="$STUB_BIN"
}

# Run the script as run_script does, but on STUBS_ONLY_PATH, which make_stubs_only_path must
# have set. A driver of its own puts that PATH back after the script has appended its sbin
# directories: where /usr/sbin links to /usr/bin, those directories hold findmnt and lsblk.
# SCRIPT and any driver use_driver wrote stay as they were.
run_script_stubs_only() {
    local driver="$BATS_TEST_TMPDIR/stubs-only/image-backup"
    mkdir -p "${driver%/*}"
    printf '#!/bin/bash\nsource %q\nPATH=%q\nmain "$@"\n' "$REPO_DIR/image-backup" \
        "$STUBS_ONLY_PATH" > "$driver"
    write_proc_mounts
    run --separate-stderr env PATH="$STUBS_ONLY_PATH" TMPDIR="$BATS_TEST_TMPDIR" \
        "$BASH" "$driver" "$@"
}

# Open STDIN_FD on a file holding "y", for the test to pass to a run as its stdin. The run
# shares the open file description, so any read it makes moves the offset that
# assert_stdin_unread checks.
open_y_stdin() {
    printf 'y\n' > "$BATS_TEST_TMPDIR/stdin"
    exec {STDIN_FD}< "$BATS_TEST_TMPDIR/stdin"
}

# Fail unless nothing has read from STDIN_FD since open_y_stdin and the file still holds
# exactly "y". Closes STDIN_FD.
assert_stdin_unread() {
    local line="" content
    IFS= read -r line <&"$STDIN_FD"
    exec {STDIN_FD}<&-
    content="$(< "$BATS_TEST_TMPDIR/stdin")"
    if [[ "$line" != y || "$content" != y ]]; then
        printf 'stdin was read: next line %q, file now %q\n' "$line" "$content" >&2
        return 1
    fi
}

# =======================================================
#                      ASSERTIONS
# =======================================================

# The log line contract a log shipper parses: level tag, padding,
# bracketed timestamp, one space, then the message.
LOG_LINE_RE='^\[(INFO|WARN|ERROR)\][ ]+\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] '

# Print $SCRIPT_LOG, or a note that the script wrote none, for failure output.
_print_script_log() {
    if [[ -f "${SCRIPT_LOG:-}" ]]; then
        printf -- '--- %s ---\n' "$SCRIPT_LOG"
        cat "$SCRIPT_LOG"
    else
        printf -- '--- no log file ---\n'
    fi
}

# Print the number of lines in $SCRIPT_LOG; 0 when the script wrote no log.
script_log_lines() {
    local -a log_lines=()
    [[ -f "${SCRIPT_LOG:-}" ]] && mapfile -t log_lines < "$SCRIPT_LOG"
    printf '%d\n' "${#log_lines[@]}"
}

# Print the number of LEVEL lines in $SCRIPT_LOG; 0 when the script wrote no log.
script_log_count() {
    local level="$1" line n=0
    [[ -f "${SCRIPT_LOG:-}" ]] || { printf '0\n'; return 0; }
    while IFS= read -r line; do
        [[ "$line" == "[$level]"* ]] && n=$((n + 1))
    done < "$SCRIPT_LOG"
    printf '%d\n' "$n"
}

# Fail if any line of $SCRIPT_LOG breaks LOG_LINE_RE. Passes when the script
# wrote no log, as on a help request.
assert_log_contract() {
    local line bad=0
    [[ -f "${SCRIPT_LOG:-}" ]] || return 0
    while IFS= read -r line; do
        if [[ ! "$line" =~ $LOG_LINE_RE ]]; then
            printf 'log line breaks the contract: %s\n' "$line" >&2
            bad=1
        fi
    done < "$SCRIPT_LOG"
    return "$bad"
}

# Fail unless $SCRIPT_LOG holds a LEVEL line whose message, the text after the
# timestamp, is exactly MESSAGE.
assert_log() {
    local level="$1" message="$2" line
    local re="^\[$level\][ ]+\[[^]]+\] (.*)$"
    if [[ -f "${SCRIPT_LOG:-}" ]]; then
        while IFS= read -r line; do
            if [[ "$line" =~ $re && "${BASH_REMATCH[1]}" == "$message" ]]; then
                return 0
            fi
        done < "$SCRIPT_LOG"
    fi
    printf 'no [%s] log line with message: %s\n' "$level" "$message" >&2
    _print_script_log >&2
    return 1
}

# Fail if any line of $SCRIPT_LOG, at any level, carries exactly MESSAGE.
refute_log() {
    local message="$1" line
    local re='^\[[A-Z]+\][ ]+\[[^]]+\] (.*)$'
    [[ -f "${SCRIPT_LOG:-}" ]] || return 0
    while IFS= read -r line; do
        if [[ "$line" =~ $re && "${BASH_REMATCH[1]}" == "$message" ]]; then
            printf 'unexpected log line: %s\n' "$line" >&2
            return 1
        fi
    done < "$SCRIPT_LOG"
}

# Fail if a stub recorded a complaint: arguments a dispatcher or stateful stub
# does not handle, or a call to a stub that must never run.
assert_no_stub_errors() {
    [[ -s "${STUB_ERRORS:-}" ]] || return 0
    printf 'stub errors:\n' >&2
    cat "$STUB_ERRORS" >&2
    return 1
}

# Fail if a run broke a rule every characterization test holds it to: a log line
# outside the contract, a stub complaint, or "command not found" in $stderr from a
# command the stubs miss. Runs every check, so one failure does not hide another.
assert_clean_run() {
    local rc=0
    assert_log_contract || rc=1
    assert_no_stub_errors || rc=1
    if [[ "${stderr:-}" == *"command not found"* ]]; then
        printf 'a command the script runs is not stubbed:\n%s\n' "$stderr" >&2
        rc=1
    fi
    return "$rc"
}

# Fail if the losetup stub still holds an attached loop device.
assert_loops_detached() {
    [[ -s "$STUB_STATE/loops" ]] || return 0
    printf 'loop devices still attached:\n' >&2
    cat "$STUB_STATE/loops" >&2
    return 1
}

# Fail unless ACTUAL equals EXPECTED, printing a unified diff when it does not.
assert_text_equal() {
    [[ "$1" == "$2" ]] && return 0
    diff -u --label expected --label actual <(printf '%s\n' "$2") <(printf '%s\n' "$1") >&2
    return 1
}

# =======================================================
#                     GOLDEN FILES
# =======================================================

# Print $STUB_LOG with the test's temp directory, plain or %q-quoted, replaced by <TMP>, and the
# PID that ends a renice or ionice line by <PID>, so a trace reads the same on every run and
# machine. A line ending in "-- DIR" for a directory DIR above the temp directory ends in
# "-- <ABOVE-TMP>" instead, printed once for a run of such lines, as their number depends on
# where the temp directory lies.
normalized_stub_log() {
    local line quoted dir key last=""
    local pid_re='^((renice|ionice) .*-p )[0-9]+$'
    local -A above=()
    printf -v quoted '%q' "$BATS_TEST_TMPDIR"
    dir="$BATS_TEST_TMPDIR"
    while [[ "$dir" == /?* ]]; do
        dir="${dir%/*}"
        dir="${dir:-/}"
        printf -v key '%q' "$dir"
        above[$key]=1
    done
    while IFS= read -r line; do
        key="${line##* -- }"
        if [[ "$line" == *' -- '* && -n "$key" && -n "${above[$key]:-}" ]]; then
            line="${line% -- *} -- <ABOVE-TMP>"
            [[ "$line" == "$last" ]] && continue
        else
            line="${line//"$BATS_TEST_TMPDIR"/<TMP>}"
            line="${line//"$quoted"/<TMP>}"
            [[ "$line" =~ $pid_re ]] && line="${BASH_REMATCH[1]}<PID>"
        fi
        last="$line"
        printf '%s\n' "$line"
    done < "$STUB_LOG"
}

# Print $SCRIPT_LOG with each line's timestamp replaced by [TS], the test's temp directory by
# <TMP> and each number of seconds on the run summary line, a KEY_s value, and in the line that
# says what the copy will write, by <S>, so a log reads the same on every run and machine. Prints
# nothing when the script wrote no log.
normalized_script_log() {
    local line
    local re='^(\[[A-Z]+\][ ]+)\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\](.*)$'
    # The greedy start takes the last KEY_s that still holds a number, one per pass.
    local seconds_re='^(.* Run summary: .*_s=)[0-9]+(.*)$'
    local measured_re='^(.* The copy will write up to [0-9]+ MB into .* \(measured in )[0-9]+( s\))$'
    [[ -f "${SCRIPT_LOG:-}" ]] || return 0
    while IFS= read -r line; do
        [[ "$line" =~ $re ]] && line="${BASH_REMATCH[1]}[TS]${BASH_REMATCH[2]}"
        while [[ "$line" =~ $seconds_re ]]; do
            line="${BASH_REMATCH[1]}<S>${BASH_REMATCH[2]}"
        done
        [[ "$line" =~ $measured_re ]] && line="${BASH_REMATCH[1]}<S>${BASH_REMATCH[2]}"
        printf '%s\n' "${line//"$BATS_TEST_TMPDIR"/<TMP>}"
    done < "$SCRIPT_LOG"
}

# Compare the normalized stub log with $GOLDEN_DIR/NAME.trace; see _assert_golden_file.
assert_golden() {
    _assert_golden_file "$1.trace" normalized_stub_log
}

# Compare the normalized script log with $GOLDEN_DIR/NAME.messages; see
# _assert_golden_file. Not named .log, because .gitignore excludes *.log.
assert_golden_log() {
    _assert_golden_file "$1.messages" normalized_script_log
}

# Compare what PRINTER prints with $GOLDEN_DIR/FILE, printing a diff on mismatch.
# With UPDATE_GOLDEN=1 it rewrites the golden instead and notes that on fd 3, unless
# assert_clean_run fails: a run that broke the log contract or tripped a stub never
# becomes the reference. A rewrite shows in `git diff`.
_assert_golden_file() {
    local golden="$GOLDEN_DIR/$1" actual="$BATS_TEST_TMPDIR/actual-$1"
    "$2" > "$actual"
    if [[ "${UPDATE_GOLDEN:-}" == 1 ]]; then
        if ! assert_clean_run; then
            printf 'not rewriting %s from a run that failed the checks above\n' "$golden" >&2
            return 1
        fi
        mkdir -p "$GOLDEN_DIR"
        cp "$actual" "$golden"
        printf '# rewrote %s\n' "$golden" >&3
        return 0
    fi
    if [[ ! -f "$golden" ]]; then
        printf 'no golden trace %s; generate it with UPDATE_GOLDEN=1\n' "$golden" >&2
        return 1
    fi
    if ! diff -u "$golden" "$actual" >&2; then
        printf 'trace differs from %s\n' "$golden" >&2
        return 1
    fi
}

# =======================================================
#                         LINT
# =======================================================

# Run shellcheck from the repository root through bats `run --separate-stderr`.
# Pass paths relative to the root: the Windows build is a native executable that
# cannot read MSYS paths, so MSYS argument conversion is off for this call alone.
run_shellcheck() {
    run --separate-stderr _exec_shellcheck "$@"
}

# Execute shellcheck in the repository root with MSYS path conversion disabled.
_exec_shellcheck() {
    (cd "$REPO_DIR" && MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' shellcheck "$@")
}

# Print "CODE COUNT" per ShellCheck code, sorted, for gcc-format findings on
# stdin. Strips the CR a Windows build may end its lines with.
shellcheck_code_counts() {
    local line code
    local -A count=()
    while IFS= read -r line; do
        line="${line%$'\r'}"
        if [[ "$line" =~ \[(SC[0-9]+)\]$ ]]; then
            code="${BASH_REMATCH[1]}"
            count[$code]=$(( ${count[$code]:-0} + 1 ))
        fi
    done
    for code in "${!count[@]}"; do
        printf '%s %d\n' "$code" "${count[$code]}"
    done | sort
}
