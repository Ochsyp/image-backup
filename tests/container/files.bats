#!/usr/bin/env bats
# -------------------------------------------------------
# Container tests without loop devices
#
# Runs in the unprivileged bookworm container of ci/bookworm: the real GPT tools work on image
# files here, and no loop device is reachable. Proves that the fixtures behind the stubs are what
# the real tools print, that the script's table reads work on a real file, and what a grow
# (truncate, sgdisk -e, sfdisk -N 2 with ,+) does to a table: from each half-done step, and when
# repeated. Facts the tests do not hold fixed are printed as "measured", not asserted. Every id is
# synthetic.
# -------------------------------------------------------

load container

# The fixture's geometry: the sectors of the whole file, from its last-lba plus the 33 sectors of
# the backup GPT and one for the last LBA itself.
FIXTURE_SECTORS=$(( 90179583 + 34 ))
GROW_MB=22528

setup() {
    container_only
    IMAGE="$BATS_TEST_TMPDIR/disk.img"
}

# Make IMAGE a sparse file of the fixture's size and write the fixture's table into it.
replay_fixture() {
    truncate --size $(( FIXTURE_SECTORS * 512 )) "$IMAGE"
    sed "s|@IMAGE@|$IMAGE|g" "$REPO_DIR/tests/fixtures/sfdisk-dump.txt" \
        | sfdisk --quiet --no-reread --no-tell-kernel "$IMAGE" > /dev/null
}

# The dump of IMAGE's table.
dump() {
    sfdisk --dump "$IMAGE" 2> /dev/null
}

# Grow IMAGE by $1 MiB as the script does: the file, then the backup GPT to the new end, then
# partition 2 to fill the space.
grow() {
    truncate --size +"$1"M "$IMAGE"
    sgdisk -e "$IMAGE" > /dev/null
    finish_p2
}

# Grow partition 2 of IMAGE to the end of its usable space.
finish_p2() {
    echo ',+' | sfdisk --quiet --no-reread --no-tell-kernel -N 2 "$IMAGE" > /dev/null 2>&1
}

# The checksum of the first and the last MiB of IMAGE, where the GPT, its backup and the
# protective MBR live. The file need not end on a MiB, so the last MiB is read from its end.
table_sum() {
    { head -c 1048576 "$IMAGE"; tail -c 1048576 "$IMAGE"; } | sha256sum
}

# Print field $2 (start or size) of partition $1 in IMAGE's dump.
dump_field() {
    dump | sed -n "s|^$IMAGE$1 : .*$2= *\([0-9]*\),.*|\1|p"
}

# Print the dump's last-lba.
last_lba() {
    dump | sed -n 's|^last-lba: \([0-9]*\)$|\1|p'
}

# Fail unless the dump BEFORE and the dump AFTER differ only in last-lba and in the size of
# partition 2, which must now end in the last MiB below the new last-lba.
assert_only_p2_grew() {
    local before=$1 after=$2 start size last
    diff <(grep -v -e '^last-lba:' -e "^$IMAGE"'2 :' <<< "$before") \
        <(grep -v -e '^last-lba:' -e "^$IMAGE"'2 :' <<< "$after") >&2
    diff <(grep "^$IMAGE"'2 :' <<< "$before" | sed 's|size= *[0-9]*|size=|') \
        <(grep "^$IMAGE"'2 :' <<< "$after" | sed 's|size= *[0-9]*|size=|') >&2
    start=$(dump_field 2 start)
    size=$(dump_field 2 size)
    last=$(last_lba)
    (( start + size - 1 <= last ))
    (( last - (start + size - 1) < 2048 ))
}

# Fail unless sgdisk -v finds no problem in IMAGE.
assert_sgdisk_clean() {
    local out
    out="$(sgdisk -v "$IMAGE")"
    [[ $out == *'No problems found'* ]] || { printf '%s\n' "$out" >&2; return 1; }
}

@test "No loop device is reachable in the unprivileged run" {
    local probe="$BATS_TEST_TMPDIR/probe.img"
    [[ ! -e /dev/loop-control ]]
    [[ -z "$(compgen -G '/dev/loop[0-9]*' || true)" ]]
    truncate --size 1M "$probe"
    run losetup --find --show "$probe"
    if [ "$status" -eq 0 ]; then
        losetup --detach "$output"
    fi
    [ "$status" -ne 0 ]
}

@test "The disk tools are installed, and their versions are printed" {
    local package version tool
    for package in util-linux fdisk gdisk e2fsprogs dosfstools rsync; do
        version="$(dpkg-query --show --showformat '${Version}' "$package")"
        [ -n "$version" ]
        printf '# %s %s\n' "$package" "$version" >&3
    done
    for tool in losetup sgdisk sfdisk partx e2fsck mkfs.ext4 fsck.fat mkfs.vfat fsfreeze rsync; do
        command -v "$tool" > /dev/null
    done
}

@test "The version fixtures are what sgdisk and e2fsck print" {
    expect_capture sgdisk-version.txt "$(sgdisk --version)" "$IMAGE"
    expect_capture e2fsck-version.txt "$(e2fsck -V 2>&1)" "$IMAGE"
}

@test "The fixture dump replays into a file and dumps back to itself" {
    replay_fixture
    expect_capture sfdisk-dump.txt "$(dump)" "$IMAGE"
}

@test "sgdisk -v prints the fixture text for the fixture table" {
    replay_fixture
    expect_capture sgdisk-verify.txt "$(sgdisk -v "$IMAGE")" "$IMAGE"
}

# verify_image reads the table this way, so it must work on a real file and not only on stubs.
@test "The script's part_geometry and id reads work on a real image file" {
    replay_fixture
    source_script
    IMGFILE="$IMAGE"
    part_geometry 1
    [ "$PART_START" -eq 2048 ]
    [ "$PART_SECTORS" -eq 1048576 ]
    part_geometry 2
    [ "$PART_START" -eq 1050624 ]
    [ "$PART_SECTORS" -eq 89128960 ]
    [ "$(last_line_of sfdisk --disk-id "$IMAGE")" = 5CA1AB1E-0000-4000-8000-000000000001 ]
    [ "$(last_line_of sfdisk --part-uuid "$IMAGE" 1)" = 5CA1AB1E-0000-4000-8000-000000000002 ]
    [ "$(last_line_of sfdisk --part-uuid "$IMAGE" 2)" = 5CA1AB1E-0000-4000-8000-000000000003 ]
}

# The rebuild that the pre-grow and shrink of releases before 3.0.0 ran, with the 512 MiB boot partition of the fixture.
@test "The table that today's sgdisk rebuild leaves is captured" {
    local step
    replay_fixture
    for step in -Z '-n 1:0:+512M' '-t 1:0700' '-n 2:0:0' '-t 2:8300' \
        '-u 1:5CA1AB1E-0000-4000-8000-000000000002' '-u 2:5CA1AB1E-0000-4000-8000-000000000003' \
        '-U 5CA1AB1E-0000-4000-8000-000000000001'; do
        # shellcheck disable=SC2086 # each step is an option and its value
        sgdisk $step "$IMAGE" > /dev/null
    done
    assert_sgdisk_clean
    # The types are checked by sgdisk's codes; the capture leaves out their GUIDs.
    sgdisk -p "$IMAGE" | grep -qE '^ +1 +2048 +[0-9]+ +[0-9.]+ [KMGT]iB +0700 '
    sgdisk -p "$IMAGE" | grep -qE '^ +2 +1050624 +[0-9]+ +[0-9.]+ [KMGT]iB +8300 '
    expect_capture grow/rebuild-dump.txt "$(dump | sed 's/, type=[^,]*//')" "$IMAGE"
}

@test "Growing the fixture table changes only last-lba and the size of partition 2" {
    local before
    replay_fixture
    before="$(dump)"
    grow "$GROW_MB"
    assert_only_p2_grew "$before" "$(dump)"
    [ "$(last_lba)" -eq $(( 90179583 + GROW_MB * 2048 )) ]
    assert_sgdisk_clean
    expect_capture grow/grown-dump.txt "$(dump)" "$IMAGE"
}

# make_gpt names both partitions and sets an attribute on partition 1, which the fixture lacks.
@test "Growing a named and flagged table keeps names, flags, ids and starts" {
    local before
    make_gpt "$IMAGE" 16 32
    before="$(dump)"
    [[ $before == *'name="bootfs"'* && $before == *'attrs='* ]]
    grow 2048
    assert_only_p2_grew "$before" "$(dump)"
    assert_sgdisk_clean
}

# The protective MBR's one entry, type 0xee, must cover the grown disk: its sector count is
# bytes 458 to 461 of sector 0, at most 0xffffffff.
@test "After the grow the protective MBR spans the grown file" {
    local count want
    replay_fixture
    grow "$GROW_MB"
    [ "$(od -A n -t x1 -j 450 -N 1 "$IMAGE" | tr -d ' ')" = ee ]
    count=$(od -A n -t u4 -j 458 -N 4 "$IMAGE" | tr -d ' ')
    want=$(( $(stat --format %s "$IMAGE") / 512 - 1 ))
    (( want > 0xffffffff )) && want=$(( 0xffffffff ))
    [ "$count" -eq "$want" ]
}

@test "An ext4 filesystem in partition 2 survives the grow byte for byte" {
    local start size before after
    make_gpt "$IMAGE" 16 32
    start=$(dump_field 2 start)
    size=$(dump_field 2 size)
    dd if=/dev/zero of="$BATS_TEST_TMPDIR/p2" bs=512 count="$size" status=none
    mkfs.ext4 -q -F -L rootfs -U 5ca1ab1e-0000-4000-8000-000000000004 "$BATS_TEST_TMPDIR/p2"
    printf 'ext4 5ca1ab1e\n' > "$BATS_TEST_TMPDIR/file"
    debugfs -w -R "write $BATS_TEST_TMPDIR/file file" "$BATS_TEST_TMPDIR/p2" > /dev/null 2>&1
    dd if="$BATS_TEST_TMPDIR/p2" of="$IMAGE" bs=512 seek="$start" conv=notrunc status=none
    before=$(dd if="$IMAGE" bs=512 skip="$start" count="$size" status=none | sha256sum)
    grow 2048
    after=$(dd if="$IMAGE" bs=512 skip="$start" count="$size" status=none | sha256sum)
    [ "$before" = "$after" ]
    dd if="$IMAGE" of="$BATS_TEST_TMPDIR/p2.after" bs=512 skip="$start" count="$size" status=none
    e2fsck -fn "$BATS_TEST_TMPDIR/p2.after" > /dev/null
}

# Only the bytes are asserted; how sfdisk answers a partition that cannot grow is measured.
@test "Repeating the grow steps on a grown image changes no byte of its tables" {
    local before
    replay_fixture
    grow "$GROW_MB"
    before="$(table_sum)"
    sgdisk -e "$IMAGE" > /dev/null
    run finish_p2
    printf '# measured: sfdisk -N 2 with ,+ on a full partition exits %s
' "$status" >&3
    [ "$(table_sum)" = "$before" ]
}

# A grow interrupted after the truncate, or after sgdisk -e, must still read and must finish to the
# same table as one that ran through.
@test "Each half-grown state reads and finishes to the table of a whole grow" {
    local whole state
    replay_fixture
    grow 2048
    whole="$(dump)"
    for state in truncated relocated; do
        replay_fixture
        truncate --size +2048M "$IMAGE"
        [[ $state == truncated ]] || sgdisk -e "$IMAGE" > /dev/null
        run sfdisk --dump "$IMAGE"
        printf '# measured: %s: sfdisk --dump exits %s\n' "$state" "$status" >&3
        [ "$status" -eq 0 ]
        partx -g -o START,SECTORS -n 2 "$IMAGE" > /dev/null
        [[ $state == relocated ]] || sgdisk -e "$IMAGE" > /dev/null
        finish_p2
        [ "$(dump)" = "$whole" ]
        assert_sgdisk_clean
    done
}

@test "Measured: whether one sfdisk -N 2 alone does the whole grow" {
    local whole result
    replay_fixture
    grow 2048
    whole="$(dump)"
    replay_fixture
    truncate --size +2048M "$IMAGE"
    run finish_p2
    if (( status == 0 )) && [[ "$(dump)" == "$whole" ]] && sgdisk -v "$IMAGE" | grep -q 'No problems found'; then
        result="does the whole grow"
    else
        result="does not do the whole grow"
    fi
    printf '# measured: sfdisk -N 2 alone exits %s and %s\n' "$status" "$result" >&3
}

# A backup updates the image in place; rsync must then write only the changed blocks into the
# same file, not a new copy of it.
@test "rsync --inplace --no-whole-file sends only the changed MiB into the same inode" {
    local src="$BATS_TEST_TMPDIR/src.img" dst="$BATS_TEST_TMPDIR/dst.img" inode out literal
    head -c 16M /dev/urandom > "$src"
    cp "$src" "$dst"
    inode=$(stat --format %i "$dst")
    head -c 1M /dev/urandom | dd of="$src" bs=1M seek=5 conv=notrunc status=none
    # A change in the same second as the copy would pass rsync's size and time check unseen.
    touch --date=@$(( $(stat --format %Y "$dst") + 60 )) "$src"
    out="$(rsync --inplace --no-whole-file --stats "$src" "$dst")"
    [ "$(stat --format %i "$dst")" -eq "$inode" ]
    cmp "$src" "$dst"
    literal=$(sed -n 's|^Literal data: \([0-9,]*\) bytes.*|\1|p' <<< "$out" | tr -d ,)
    printf '# measured: literal data %s bytes for 1 MiB changed\n' "$literal" >&3
    (( literal >= 1048576 && literal < 2 * 1048576 ))
}
