#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup gate tests
#
# Runs the real script against tool sets, hosts and targets it must refuse, and holds
# each refusal to its exit status, one ERROR line and no command that writes. The table
# tests start every case from fresh stubs, so one test covers many refusals.
# -------------------------------------------------------

load helpers

# Generous, because each table test runs the script once per case.
export BATS_TEST_TIMEOUT=300

setup() {
    stub_init
    stub_host
    export_seams
    assert_stubs_win
}

teardown() {
    assert_clean_run
}

# Fail, naming each offender, if the stub log holds a command that writes to a disk, an
# image, a mount or the run directory. The version queries of rsync, e2fsck and sgdisk
# only read, and so does sfdisk in its four query forms; one argument more gives it a new
# id to write.
refute_writes() {
    local line rc=0
    local -a words
    while IFS= read -r line; do
        case "$line" in
            'rsync --version'|'e2fsck -V'|'sgdisk --version') ;;
            truncate*|sgdisk*|'losetup -f'*|'losetup -d'*|'mount '*|umount*|rsync*|mkfs.*|\
            fatlabel*|e2label*|e2fsck*|fsck.fat*|resize2fs*|tune2fs*|partx*|install*|chown*|cp*)
                printf 'a refused run ran: %s\n' "$line" >&2
                rc=1 ;;
            sfdisk*)
                # Without -r, read undoes the %q escapes of the stub log, so a quoted
                # space does not split a word.
                # shellcheck disable=SC2162
                read -a words <<< "$line"
                case "${words[1]-} ${#words[@]}" in
                    '--version 2'|'--part-uuid 4'|'--disk-id 3'|'-d 3') ;;
                    *)
                        printf 'a refused run ran: %s\n' "$line" >&2
                        rc=1 ;;
                esac ;;
        esac
    done < "$STUB_LOG"
    return "$rc"
}

# Start a table case: fresh stubs, stub state and log, and IMG set to pi.img in a new
# directory of its own, created empty, which the sfdisk stub takes for an image of this
# host. The case then adjusts the stubs or the target before expect_refusal.
new_case() {
    CASE_N=$(( ${CASE_N:-0} + 1 ))
    stub_init
    stub_host
    rm -f "$SCRIPT_LOG"
    IMG="$BATS_TEST_TMPDIR/case$CASE_N/pi.img"
    mkdir -p "${IMG%/*}"
    touch "$IMG"
}

# Run the nightly argv against $IMG, or the arguments after STATUS and MESSAGE when there
# are any, and fail, naming the case, unless the run exits STATUS with MESSAGE as its only
# ERROR line, runs nothing that writes and keeps the stubs and the log contract clean.
expect_refusal() {
    local want="$1" message="$2"
    shift 2
    (( $# )) || set -- -g 10240 -o "--exclude=/srv/app/data.img" "$IMG"
    run_script "$@"
    if [[ "$status" -ne "$want" ]] || ! assert_log ERROR "$message" \
        || [[ "$(script_log_count ERROR)" -ne 1 ]] || ! refute_writes || ! assert_clean_run; then
        printf 'case %d (%s): exit status %s\n' "$CASE_N" "$message" "$status" >&2
        return 1
    fi
}

# Only the stubs are on PATH, so findmnt and lsblk are missing on any host. stdin holds
# "y", so any read of it moves the offset assert_stdin_unread checks.
@test "Missing tools exit 75 with one error naming each, before the host checks, and nothing reads stdin or installs" {
    make_stubs_only_path
    rm "$STUB_BIN/findmnt" "$STUB_BIN/lsblk"
    touch "$BATS_TEST_TMPDIR/pi.img"
    open_y_stdin
    run_script_stubs_only -g 10240 -o "--exclude=/srv/app/data.img" \
        "$BATS_TEST_TMPDIR/pi.img" <&"$STDIN_FD"
    assert_stdin_unread
    [ "$status" -eq 75 ]
    assert_log ERROR "Required tool(s) missing from PATH: findmnt lsblk"
    [ "$(script_log_lines)" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$(normalized_stub_log)" "id -u
flock -n 9
renice -n 10 -p <PID>
ionice -c 2 -n 7 -p <PID>"
}

@test "A host that is not one GPT disk with boot as p1 and an ext4 root as p2 exits 75 before any write" {
    new_case
    blkid_with 's/PTTYPE="gpt"/PTTYPE="dos"/'
    expect_refusal 75 "Unsupported partition table type 'dos' on /dev/nvme0n1; only GPT hosts are supported"

    new_case
    blkid_with 's/TYPE="ext4"/TYPE="f2fs"/'
    expect_refusal 75 "Unsupported root filesystem type 'f2fs' on /dev/nvme0n1p2; only ext4 roots are supported"

    new_case
    mkdispatch lsblk <<'EOF'
    '-no PKNAME /dev/nvme0n1p1') echo mmcblk0 ;;
    '-no PKNAME /dev/nvme0n1p2') echo nvme0n1 ;;
EOF
    expect_refusal 75 "Boot partition /dev/nvme0n1p1 (disk 'mmcblk0') and root partition /dev/nvme0n1p2 (disk 'nvme0n1') are not on one disk"

    new_case
    stub_sfdisk "'--part-uuid /dev/nvme0n1 1') echo 5CA1AB1E-0000-4000-8000-000000000003 ;;"
    expect_refusal 75 "Boot partition /dev/nvme0n1p1 (PARTUUID 5ca1ab1e-0000-4000-8000-000000000002) is not partition 1 of /dev/nvme0n1 (PARTUUID '5CA1AB1E-0000-4000-8000-000000000003')"

    new_case
    stub_sfdisk "'--part-uuid /dev/nvme0n1 2') exit 1 ;;"
    expect_refusal 75 "Root partition /dev/nvme0n1p2 (PARTUUID 5ca1ab1e-0000-4000-8000-000000000003) is not partition 2 of /dev/nvme0n1 (PARTUUID '')"

    new_case
    blkid_with 's/PARTUUID="5ca1ab1e-0000-4000-8000-000000000002"/PARTUUID="5ca1ab1e-01"/'
    expect_refusal 75 "Host PARTUUID '5ca1ab1e-01' of /dev/nvme0n1p1 is not a GPT GUID"

    new_case
    blkid_with 's/PARTUUID="5ca1ab1e-0000-4000-8000-000000000003"/PARTUUID="5ca1ab1e-02"/'
    expect_refusal 75 "Host PARTUUID '5ca1ab1e-02' of /dev/nvme0n1p2 is not a GPT GUID"

    new_case
    blkid_with 's/PTUUID="[^"]*"/PTUUID="5ca1ab1e"/'
    expect_refusal 75 "Host PTUUID '5ca1ab1e' of /dev/nvme0n1 is not a GPT GUID"

    new_case
    stub_findmnt "'-n -o SOURCE -M /boot') exit 1 ;;"
    expect_refusal 75 "/boot is not a mount point; cannot identify the boot filesystem"

    new_case
    stub_findmnt "'-n -o SOURCE -M /') exit 1 ;;"
    expect_refusal 75 "Cannot identify the device mounted at /"

    new_case
    mkdispatch lsblk <<'EOF'
    '-no PKNAME '*) exit 1 ;;
EOF
    expect_refusal 75 "Cannot identify the disk holding the root partition /dev/nvme0n1p2"

    # Two filesystems stacked on /boot: the one on top, which findmnt lists last, is judged.
    new_case
    stub_findmnt "'-n -o SOURCE -M /boot') printf '%s\n' /dev/nvme0n1p1 /dev/sdb1 ;;"
    mkdispatch lsblk <<'EOF'
    '-no PKNAME /dev/nvme0n1p2') echo nvme0n1 ;;
    '-no PKNAME /dev/sdb1') echo sdb ;;
EOF
    expect_refusal 75 "Boot partition /dev/sdb1 (disk 'sdb') and root partition /dev/nvme0n1p2 (disk 'nvme0n1') are not on one disk"
}

@test "A target on the host's own disks, a loop device or no mounted disk exits 75 before any write" {
    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/nvme0n1p2 /' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/nvme0n1p2' mounted at '/', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/nvme0n1p2[/srv/backup] /srv/backup' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/nvme0n1p2' mounted at '/srv/backup', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/root /' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/root' mounted at '/', not on a separate backup disk; refusing to write there"

    # A root-backed bind stacked on the backup disk's mount point: findmnt lists the mount
    # on top last, and that is where the image would land.
    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) printf '%s\n' '/dev/sda1 /mnt/backup' '/dev/nvme0n1p2[/srv/x] /mnt/backup' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/nvme0n1p2' mounted at '/mnt/backup', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/nvme0n1p1 /boot' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/nvme0n1p1' mounted at '/boot', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/nvme0n1p1 /mnt/fw' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/nvme0n1p1' mounted at '/mnt/fw', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/sdb1 /boot' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/sdb1' mounted at '/boot', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) echo '/dev/loop3 /mnt/data' ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '/dev/loop3' mounted at '/mnt/data', not on a separate backup disk; refusing to write there"

    new_case
    stub_findmnt "'-n -o SOURCE,TARGET -T '*) exit 1 ;;"
    expect_refusal 75 "Image directory ${IMG%/*} is on '' mounted at '', not on a separate backup disk; refusing to write there"

    new_case
    local dir="${IMG%/*}/missing"
    expect_refusal 75 "Image directory $dir is missing - is the target disk mounted?" \
        -g 10240 -o "--exclude=/srv/app/data.img" "$dir/pi.img"
    [ ! -e "$dir" ]
}

# stat's %a prints mode 0022 as 22. The test's temp directory holds each case's directory, so
# it is the directory above the image directory.
@test "An image directory, or a directory above it, that another user owns or that group or others can write exits 75 before any write, with -i or without" {
    local fix="move the image into a root-owned 0700 directory, for example one made with 'install -d -m 0700 -o root -g root DIR', with every directory above it also owned by root and not writable by group or others, such as /mnt/backup as root 0755"
    local arm
    new_case
    seed_stat "${IMG%/*}" 1000 1000 700
    expect_refusal 75 "Image directory ${IMG%/*} has owner uid 1000 and mode 700, but only root may own or write to it; $fix"

    new_case
    seed_stat "${IMG%/*}" 0 0 775
    expect_refusal 75 "Image directory ${IMG%/*} has owner uid 0 and mode 775, but only root may own or write to it; $fix"

    new_case
    seed_stat "${IMG%/*}" 0 0 757
    expect_refusal 75 "Image directory ${IMG%/*} has owner uid 0 and mode 757, but only root may own or write to it; $fix"

    new_case
    seed_stat "${IMG%/*}" 0 0 22
    expect_refusal 75 "Image directory ${IMG%/*} has owner uid 0 and mode 22, but only root may own or write to it; $fix"

    new_case
    rm "$IMG"
    seed_stat "${IMG%/*}" 0 0 1777
    expect_refusal 75 "Image directory ${IMG%/*} has owner uid 0 and mode 1777, but only root may own or write to it; $fix" \
        -i "$IMG"
    [ ! -e "$IMG" ]
    [ ! -e "$IMG.partial" ]

    new_case
    seed_stat "$BATS_TEST_TMPDIR" 1000 1000 755
    expect_refusal 75 "Directory $BATS_TEST_TMPDIR above image directory ${IMG%/*} has owner uid 1000 and mode 755, but root must own it and, unless it is sticky, only root may write to it; $fix"

    new_case
    rm "$IMG"
    seed_stat "$BATS_TEST_TMPDIR" 0 0 775
    expect_refusal 75 "Directory $BATS_TEST_TMPDIR above image directory ${IMG%/*} has owner uid 0 and mode 775, but root must own it and, unless it is sticky, only root may write to it; $fix" \
        -i "$IMG"
    [ ! -e "$IMG" ]
    [ ! -e "$IMG.partial" ]

    new_case
    mkdispatch stat <<'EOF'
    '-c %u %a -- '*) exit 1 ;;
EOF
    expect_refusal 75 "Cannot read the owner and mode of image directory ${IMG%/*}"
    [ ! -e "$IB_RUNDIR" ]

    new_case
    printf -v arm '    %q) echo 0 700 ;;' "-c %u %a -- ${IMG%/*}"
    mkdispatch stat <<EOF
$arm
    '-c %u %a -- '*) exit 1 ;;
EOF
    expect_refusal 75 "Cannot read the owner and mode of directory $BATS_TEST_TMPDIR above image directory ${IMG%/*}"
    [ ! -e "$IB_RUNDIR" ]
}

# winsymlinks:sys, as for the image symlink below, so that Git Bash's [[ -L ]] sees the link.
@test "A run directory that is a symlink, or that install cannot make root's, exits 75 before anything mounts" {
    new_case
    mkdir "$BATS_TEST_TMPDIR/elsewhere"
    MSYS=winsymlinks:sys ln -s elsewhere "$IB_RUNDIR"
    [ -L "$IB_RUNDIR" ]
    expect_refusal 75 "Run directory $IB_RUNDIR is a symlink; refusing to mount the image through it"
    [ -L "$IB_RUNDIR" ]
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/elsewhere")" ]

    new_case
    rm "$IB_RUNDIR"
    mkdispatch install <<'EOF'
    '-d -m 0700 -o root -g root '*) exit 1 ;;
EOF
    run_script -g 10240 -o "--exclude=/srv/app/data.img" "$IMG"
    [ "$status" -eq 75 ]
    assert_log ERROR "Cannot make the run directory $IB_RUNDIR a root-owned 0700 directory"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [ "$(normalized_stub_log | tail -n 1)" = "install -d -m 0700 -o root -g root <TMP>/run" ]
    [ ! -e "$IB_RUNDIR" ]
}

# winsymlinks:sys has Git Bash write a symlink that its own tools, the script's [[ -L ]]
# included, see as one; elsewhere MSYS is ignored and ln -s makes a native one.
@test "An image that is missing, a symlink, a directory or not of this host exits 75 and nothing is created" {
    new_case
    rm "$IMG"
    expect_refusal 75 "Image $IMG is missing - create it with -i"
    [ ! -e "$IMG" ]
    [ ! -e "$IMG.partial" ]

    new_case
    rm "$IMG"
    touch "${IMG%/*}/target.img"
    MSYS=winsymlinks:sys ln -s target.img "$IMG"
    [ -L "$IMG" ]
    expect_refusal 75 "Image $IMG is a symlink; name the image file itself"
    [ -L "$IMG" ]

    new_case
    rm "$IMG"
    mkdir "$IMG"
    expect_refusal 75 "$IMG is not an image of this host: not a regular file"

    new_case
    stub_sfdisk "'--disk-id '*) echo 5ca1ab1e-0000-4000-8000-000000000007 ;;"
    expect_refusal 75 "$IMG is not an image of this host: disk id '5ca1ab1e-0000-4000-8000-000000000007', host PTUUID 5ca1ab1e-0000-4000-8000-000000000001; check it with sfdisk -d"
    [ ! -s "$IMG" ]

    new_case
    stub_sfdisk "'--disk-id '*) exit 1 ;;"
    expect_refusal 75 "$IMG is not an image of this host: sfdisk cannot read its disk id (exit 1); check it with sfdisk -d"
}

# A trailing '/' or '/.' has [[ -L ]] and realpath look through a final symlink, so each
# path must end in a file name, with -i or without.
@test "An image path that does not end in a file name exits 75 and writes through no symlink" {
    local nightly=(-g 10240 -o "--exclude=/srv/app/data.img")
    new_case
    rm "$IMG"
    touch "${IMG%/*}/target.img"
    MSYS=winsymlinks:sys ln -s target.img "$IMG"
    expect_refusal 75 "Image path $IMG/ does not end in a file name; name the image file itself" \
        "${nightly[@]}" "$IMG/"
    [ ! -s "${IMG%/*}/target.img" ]

    new_case
    rm "$IMG"
    MSYS=winsymlinks:sys ln -s nowhere.img "$IMG"
    [ -L "$IMG" ]
    expect_refusal 75 "Image path $IMG/ does not end in a file name; name the image file itself" -i "$IMG/"
    [ ! -e "${IMG%/*}/nowhere.img" ]
    [ ! -e "${IMG%/*}/nowhere.img.partial" ]

    new_case
    expect_refusal 75 "Image path $IMG/. does not end in a file name; name the image file itself" \
        "${nightly[@]}" "$IMG/."
    [ ! -s "$IMG" ]
}

@test "-i naming an image that exists exits 64 with one error and writes nothing" {
    new_case
    printf 'existing\n' > "$IMG"
    expect_refusal 64 "Image $IMG already exists; drop -i to back up into it" -i "$IMG"
    [ "$(< "$IMG")" = existing ]
    [ ! -e "$IMG.partial" ]
    [ "$(grep -c '^sfdisk --disk-id ' "$STUB_LOG")" -eq 0 ]
}
