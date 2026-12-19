#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup freeze copy tests
#
# --freeze-copy FILE: the checks before anything is written, how a run finds the filesystems
# mounted from the file's loop devices, and the pass that copies the file while they are frozen,
# with its watchdog and its thaw on every way out. Stubs stand in for losetup, lsblk, findmnt,
# fsfreeze and setsid; tests/container/integration.bats runs the same pass on real loops.
# -------------------------------------------------------

load helpers

# Generous, because process start-up under Git Bash is slow and uneven.
export BATS_TEST_TIMEOUT=180

setup() {
    stub_init
    stub_host
    export_seams
    APP="$BATS_TEST_TMPDIR/srv/app/app.img"
    mkdir -p "${APP%/*}"
    printf 'app\n' > "$APP"
}

teardown() {
    assert_clean_run
}

# The test's files lie under /tmp, which the root copy excludes, so preflight_freeze would refuse
# them all. KEEP_TMP redefines root_filters to drop that one exclude; source it after the script.
# shellcheck disable=SC2016
KEEP_TMP='eval "real_$(declare -f root_filters)"
root_filters() {
    local i
    local -a kept=()
    real_root_filters
    for (( i = 0; i < ${#FILTERS[@]}; i++ )); do
        if [[ "${FILTERS[i]}" == --exclude && "${FILTERS[i + 1]-}" == /tmp ]]; then
            i=$(( i + 1 ))
            continue
        fi
        kept+=("${FILTERS[i]}")
    done
    FILTERS=("${kept[@]}")
}
'

# Source the script, then KEEP_TMP.
source_keeping_tmp() {
    source_script
    eval "$KEEP_TMP"
}

# Have the losetup stub list loop device $1 as attached to file $2.
seed_loop() {
    printf '%s %s\n' "$1" "$2" >> "$STUB_STATE/loops"
}

# Write an lsblk stub that keeps the host's answers and lists, for each argument
# "LOOP=NAME,NAME...", those device names under that loop device.
stub_lsblk_with() {
    local spec arms="" names
    for spec in "$@"; do
        names="${spec#*=}"
        arms+="    '-nrpo NAME ${spec%%=*}') printf '%s\\n' ${names//,/ } ;;"$'\n'
    done
    mkdispatch lsblk <<EOF
    '-no PKNAME /dev/nvme0n1p1'|'-no PKNAME /dev/nvme0n1p2') echo nvme0n1 ;;
$arms    '-nrpo NAME '*) ;;
EOF
}

# Write a findmnt stub that keeps the host's answers and lists, for each argument
# "DEV=OPTIONS TARGET;OPTIONS TARGET...", those mounts of device DEV, with DEV as the source of
# each TARGET. An argument "on:PATH=SOURCE" places PATH and everything below it on SOURCE, and
# "late:PATH=SOURCE" does so from the second look-up on, as for a mount made during the run;
# every other path is on the host's root partition.
stub_findmnt_with() {
    local spec arms="" dev mounts mount path src
    local -a list
    for spec in "$@"; do
        src="${spec#*=}"
        case "$spec" in
            on:*)
                path="${spec#on:}"
                path="${path%%=*}"
                arms+="    '-n -o SOURCE -T $path'|'-n -o SOURCE -T $path/'*) echo '$src' ;;"$'\n'
                continue ;;
            late:*)
                path="${spec#late:}"
                path="${path%%=*}"
                arms+="    '-n -o SOURCE -T $path'|'-n -o SOURCE -T $path/'*)
        if [[ -e \$STUB_STATE/late ]]; then echo '$src'; else : > \$STUB_STATE/late; echo /dev/nvme0n1p2; fi ;;"$'\n'
                continue ;;
        esac
        dev="${spec%%=*}"
        mounts="${spec#*=}"
        arms+="    '-ln -o OPTIONS,TARGET -S $dev') printf '%s\\n' '${mounts//;/"' '"}' ;;"$'\n'
        IFS=';' read -r -a list <<< "$mounts"
        for mount in "${list[@]}"; do
            arms+="    '-n -o SOURCE -M ${mount#* }') echo $dev ;;"$'\n'
        done
    done
    stub_findmnt "$arms    '-ln -o OPTIONS,TARGET -S '*) ;;
    '-n -o SOURCE -T '*) echo /dev/nvme0n1p2 ;;"
}

# Print FREEZE_MNTS, one per line, after freeze_targets "$1", or FREEZE_NOTE when it found none.
targets_of() {
    freeze_targets "$1"
    if (( ${#FREEZE_MNTS[@]} )); then
        printf '%s\n' "${FREEZE_MNTS[@]}"
    else
        printf 'note: %s\n' "$FREEZE_NOTE"
    fi
}

# Copy APP as a run's backup does, then print ERRCOUNT, the frozen mount points left, the
# watchdog's PID and UNFROZEN, so `run` sees the state copy_frozen leaves.
copy_app() {
    copy_frozen "$APP"
    printf 'errors=%s frozen=%s watchdog=%s unfrozen=%s\n' "$ERRCOUNT" "${#FROZEN[@]}" \
        "${WATCHDOG_PID:-none}" "${UNFROZEN-unset}"
}

# The stub log's lines from the freeze pass on, to the end: its watchdog's setsid first, then from
# the first sync, freeze or rsync on. The watchdog starts in the background, so its stub can log
# after the first sync; its line is moved to the front rather than taken as where the pass starts.
freeze_trace() {
    local line keep=0
    local -a watchdog=() rest=()
    while IFS= read -r line; do
        if [[ "$line" == "setsid "* ]]; then
            watchdog+=("$line")
            continue
        fi
        [[ "$line" == "sync -f "* || "$line" == "fsfreeze -f "* || "$line" == "rsync -aHAX --numeric-ids "* ]] \
            && keep=1
        (( keep )) && rest+=("$line")
    done < <(normalized_stub_log)
    printf '%s\n' "${watchdog[@]}" "${rest[@]}"
}

@test "parse_args takes --freeze-copy once or more, in order, as a backup option" {
    source_script
    parse_args --freeze-copy /srv/a.img -g 5 --freeze-copy /srv/b.img /x.img
    [ "$IMGFILE" = /x.img ]
    [ "${#FREEZE_FILES[@]}" -eq 2 ]
    [ "${FREEZE_FILES[0]}" = /srv/a.img ]
    [ "${FREEZE_FILES[1]}" = /srv/b.img ]
    [ ! -s "$STUB_LOG" ]
}

@test "preflight_freeze accepts a regular file on / named by its real path, and does nothing without --freeze-copy" {
    source_keeping_tmp
    run preflight_freeze
    [ "$status" -eq 0 ]
    [ ! -s "$STUB_LOG" ]
    FREEZE_FILES=("$APP")
    IMGFILE=/mnt/backup/pi.img
    run preflight_freeze
    [ "$status" -eq 0 ]
    [ ! -e "$SCRIPT_LOG" ]
    assert_text_equal "$(normalized_stub_log)" "findmnt -n -o TARGET -T <TMP>/srv/app/app.img
losetup -j <TMP>/srv/app/app.img"
}

# Each case: the file as given, a tab, then the one ERROR it must log. The setup makes the
# files each case names; winsymlinks:sys has Git Bash write links its [[ -L ]] and realpath see.
@test "preflight_freeze exits 75 with one error for each file the root copy would not take as one regular file" {
    local spec message
    mkdir -p "$BATS_TEST_TMPDIR/dir" "$BATS_TEST_TMPDIR/run/mnt" "$BATS_TEST_TMPDIR/real"
    printf 'x\n' > "$BATS_TEST_TMPDIR/real/a.img"
    MSYS=winsymlinks:sys ln -s "$BATS_TEST_TMPDIR/real/a.img" "$BATS_TEST_TMPDIR/link.img"
    MSYS=winsymlinks:sys ln -s "$BATS_TEST_TMPDIR/real" "$BATS_TEST_TMPDIR/linkdir"
    printf 'x\n' > "$BATS_TEST_TMPDIR/run/mnt/inside.img"
    printf 'x\n' > "$BATS_TEST_TMPDIR/pi.img"
    source_keeping_tmp
    IMGFILE="$BATS_TEST_TMPDIR/pi.img"
    OPTIONS=(--exclude=/srv/data.img "--exclude=$BATS_TEST_TMPDIR/real/")
    while IFS=$'\t' read -r spec message; do
        spec="${spec//@T@/$BATS_TEST_TMPDIR}"
        message="${message//@T@/$BATS_TEST_TMPDIR}"
        FREEZE_FILES=("$spec")
        rm -f "$SCRIPT_LOG"
        run preflight_freeze
        if [[ "$status" -ne 75 || "$(normalized_script_log)" != "[ERROR] [TS] ${message//$BATS_TEST_TMPDIR/<TMP>}" ]]; then
            printf 'preflight_freeze %s: status %s, log:\n%s\n' "$spec" "$status" "$(normalized_script_log)" >&2
            return 1
        fi
    done <<'EOF'
srv/app.img	--freeze-copy srv/app.img is not an absolute path
@T@/a*.img	--freeze-copy @T@/a*.img holds one of * ? [ ] \, which rsync reads as a pattern
@T@/a[1].img	--freeze-copy @T@/a[1].img holds one of * ? [ ] \, which rsync reads as a pattern
@T@/missing.img	--freeze-copy @T@/missing.img is not a regular file
@T@/dir	--freeze-copy @T@/dir is not a regular file
@T@/link.img	--freeze-copy @T@/link.img is not a regular file
@T@/linkdir/a.img	--freeze-copy @T@/linkdir/a.img is not the file's real path, @T@/real/a.img; name it by that path
@T@/pi.img	--freeze-copy @T@/pi.img is the image itself
@T@/run/mnt/inside.img	--freeze-copy @T@/run/mnt/inside.img is excluded from the root copy by @T@/run/mnt
@T@/real/a.img	--freeze-copy @T@/real/a.img is excluded from the root copy by @T@/real/
EOF
}

@test "preflight_freeze exits 75 for a file on another filesystem than /, which --one-file-system leaves out" {
    stub_findmnt "    '-n -o TARGET -T '*) echo /srv ;;"
    source_keeping_tmp
    FREEZE_FILES=("$APP")
    IMGFILE=/mnt/backup/pi.img
    run preflight_freeze
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] --freeze-copy <TMP>/srv/app/app.img is on the filesystem mounted at '/srv', not on /, so the root copy does not take it"
}

@test "preflight_freeze exits 75 for a file under one of the root copy's own excludes, such as /tmp" {
    source_script
    FREEZE_FILES=("$APP")
    IMGFILE=/mnt/backup/pi.img
    run preflight_freeze
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] --freeze-copy <TMP>/srv/app/app.img is excluded from the root copy by /tmp"
}

# Run preflight_freeze with TMPDIR, where run_logged makes its temp files, set to $1.
preflight_with_tmpdir() {
    local TMPDIR="$1"
    preflight_freeze
}

# The paths a run writes while a freeze lasts, each moved in turn into FROZEN, the folder that
# lies on the file's filesystem. Each case: which path moves, a tab, what the ERROR calls it.
# None of them exists yet but the temp directory, so each is looked up through FROZEN.
@test "preflight_freeze exits 75 when the filesystem it would freeze holds the log, the rsync list, the run directory, the image's folder or the temp directory" {
    local frozen="$BATS_TEST_TMPDIR/frozen" what name tmp path
    mkdir -p "$frozen/tmp"
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with "/dev/loop7=rw,relatime /srv/app/mnt" "on:$frozen=/dev/loop7"
    source_keeping_tmp
    FREEZE_FILES=("$APP")
    while IFS=$'\t' read -r what name; do
        LOGFILE="$IB_LOGFILE" RSYNC_LIST="$IB_RSYNC_LIST" RUNDIR="$IB_RUNDIR"
        IMGFILE=/mnt/backup/pi.img tmp="$BATS_TEST_TMPDIR"
        case "$what" in
            log) LOGFILE="$frozen/image-backup.log"; path="$LOGFILE" ;;
            list) RSYNC_LIST="$frozen/image-backup.rsync.log"; path="$RSYNC_LIST" ;;
            rundir) RUNDIR="$frozen/run"; path="$RUNDIR" ;;
            image) IMGFILE="$frozen/img/pi.img"; path="$frozen/img" ;;
            tmp) tmp="$frozen/tmp"; path="$tmp" ;;
        esac
        SCRIPT_LOG="$LOGFILE"
        rm -f "$IB_LOGFILE" "$frozen/image-backup.log"
        run preflight_with_tmpdir "$tmp"
        if [[ "$status" -ne 75 || "$(normalized_script_log)" != "[ERROR] [TS] --freeze-copy <TMP>/srv/app/app.img would freeze the filesystem mounted at /srv/app/mnt, which holds $name ${path//$BATS_TEST_TMPDIR/<TMP>}; move that path or the mount" ]]; then
            printf 'preflight_freeze with the %s on it: status %s, log:\n%s\n' "$what" "$status" "$(normalized_script_log)" >&2
            return 1
        fi
    done <<'EOF'
log	the run's log
list	the run's rsync list
rundir	the run directory
image	the image's folder
tmp	the temp directory
EOF
    SCRIPT_LOG="$IB_LOGFILE"
}

# The log's folder does not exist yet, so the look-up goes to FROZEN, which is a subvolume or a
# bind mount of the filesystem: findmnt adds [/data] to its source.
@test "preflight_freeze looks up a path not made yet through the nearest folder that exists, and matches a bind mount or subvolume of the frozen filesystem" {
    local frozen="$BATS_TEST_TMPDIR/frozen"
    mkdir -p "$frozen"
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with "/dev/loop7=rw /srv/app/mnt" "on:$frozen=/dev/loop7[/data]"
    source_keeping_tmp
    FREEZE_FILES=("$APP")
    IMGFILE=/mnt/backup/pi.img
    LOGFILE="$frozen/new/image-backup.log"
    run preflight_freeze
    [ "$status" -eq 75 ]
    [ ! -e "$frozen/new" ]
    grep -qx "findmnt -n -o SOURCE -T $frozen" "$STUB_LOG"
    run grep -c "^findmnt -n -o SOURCE -T $frozen/" "$STUB_LOG"
    [ "$output" -eq 0 ]
}

# Each case leaves the log on the file's filesystem, FROZEN, so only what is frozen decides.
@test "preflight_freeze passes a file that is not attached, not mounted where the run sees it, mounted read-only, or mounted where it holds no path of the run, and one whose look-up fails" {
    local frozen="$BATS_TEST_TMPDIR/frozen"
    mkdir -p "$frozen"
    source_keeping_tmp
    FREEZE_FILES=("$APP")
    IMGFILE=/mnt/backup/pi.img
    LOGFILE="$frozen/image-backup.log"
    SCRIPT_LOG="$LOGFILE"
    stub_findmnt_with "on:$frozen=/dev/loop7"
    run preflight_freeze
    [ "$status" -eq 0 ]
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    run preflight_freeze
    [ "$status" -eq 0 ]
    stub_findmnt_with "/dev/loop7=ro /srv/app/mnt" "on:$frozen=/dev/loop7"
    run preflight_freeze
    [ "$status" -eq 0 ]
    stub_findmnt_with "/dev/loop7=rw /srv/app/mnt"
    run preflight_freeze
    [ "$status" -eq 0 ]
    mkdispatch lsblk <<'EOF'
    '-nrpo NAME /dev/loop7') exit 32 ;;
EOF
    stub_findmnt_with "on:$frozen=/dev/loop7"
    run preflight_freeze
    [ "$status" -eq 0 ]
    [ ! -e "$LOGFILE" ]
    SCRIPT_LOG="$IB_LOGFILE"
}

# Run require_tools with only the stubs on PATH.
tools_on_stubs() {
    local PATH="$STUBS_ONLY_PATH"
    require_tools
}

@test "require_tools also needs fsfreeze and setsid, and only with --freeze-copy" {
    source_script
    make_stubs_only_path
    rm "$STUB_BIN/fsfreeze" "$STUB_BIN/setsid"
    run tools_on_stubs
    [ "$status" -eq 0 ]
    FREEZE_FILES=("$APP")
    run tools_on_stubs
    [ "$status" -eq 75 ]
    assert_log ERROR "Required tool(s) missing from PATH: fsfreeze setsid"
}

@test "freeze_targets finds no filesystem, and says why, for a file not attached, attached and not mounted, or mounted read-only" {
    source_script
    run targets_of "$APP"
    assert_text_equal "$output" "note: it is not attached to a loop device"
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with
    run targets_of "$APP"
    assert_text_equal "$output" "note: no filesystem on its loop device is mounted"
    stub_findmnt_with "/dev/loop7=ro,relatime /srv/app/ro"
    run targets_of "$APP"
    assert_text_equal "$output" "note: its filesystem is mounted read-only"
}

# loop7 holds a plain filesystem mounted twice, read-only by a bind mount first; loop8, a second
# device on the same file, holds a partition table with one partition mounted read-write and one
# read-only.
@test "freeze_targets takes one read-write mount point of each filesystem on each loop device of the file, partitions included" {
    seed_loop /dev/loop7 "$APP"
    seed_loop /dev/loop8 "$APP"
    seed_loop /dev/loop9 /srv/other.img
    stub_lsblk_with /dev/loop7=/dev/loop7 /dev/loop8=/dev/loop8,/dev/loop8p1,/dev/loop8p2
    stub_findmnt_with "/dev/loop7=ro,relatime /srv/bind;rw,relatime /mnt/app;rw,relatime /mnt/app-again" \
        "/dev/loop8p1=rw,noatime /mnt/part one" "/dev/loop8p2=ro /mnt/part2"
    source_script
    run targets_of "$APP"
    assert_text_equal "$output" "/mnt/app
/mnt/part one"
}

@test "copy_frozen starts the watchdog, syncs and freezes each filesystem, copies the file into the image beside where the root pass puts it, then thaws, and adds the frozen time" {
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7,/dev/loop7p1
    stub_findmnt_with "/dev/loop7=rw /mnt/a" "/dev/loop7p1=rw /mnt/b"
    source_script
    : > "$STUB_LOG"
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=0 frozen=0 watchdog=none unfrozen=0"
    assert_text_equal "$(freeze_trace)" "setsid sh -c sleep\\ \\\"\\\$1\\\"\\;\\ :\\ \\>\\ \\\"\\\$2\\\"\\;\\ shift\\ 2\\;\\ for\\ m\\ in\\ \\\"\\\$@\\\"\\;\\ do\\ fsfreeze\\ -u\\ \\\"\\\$m\\\"\\;\\ done watchdog 600 <TMP>/run/freeze-watchdog.fired /mnt/a /mnt/b
sync -f -- /mnt/a
fsfreeze -f /mnt/a
sync -f -- /mnt/b
fsfreeze -f /mnt/b
rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --stats --log-file=<TMP>/image-backup.rsync.log <TMP>/srv/app/app.img <TMP>/run/mnt<TMP>/srv/app/
fsfreeze -u /mnt/a
fsfreeze -u /mnt/b"
    assert_log INFO "Froze /mnt/a for the copy of $APP"
    assert_log INFO "Froze /mnt/b for the copy of $APP"
    [[ "$(normalized_script_log)" =~ \[INFO\]\ +\[TS\]\ Thawed\ /mnt/a\ after\ [0-9]+\ s ]]
    [[ "$(normalized_script_log)" =~ \[INFO\]\ +\[TS\]\ Thawed\ /mnt/b\ after\ [0-9]+\ s ]]
    [ "$(script_log_count ERROR)" -eq 0 ]
}

@test "copy_frozen copies a file with no read-write filesystem as it is, with an INFO and no freeze or watchdog, and compares contents after a cut" {
    source_script
    RECOVER=TRUE
    : > "$STUB_LOG"
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=0 frozen=0 watchdog=none unfrozen=0"
    assert_text_equal "$(normalized_script_log)" "[INFO]  [TS] Copying <TMP>/srv/app/app.img without a freeze: it is not attached to a loop device"
    assert_text_equal "$(freeze_trace)" "rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --checksum --stats --log-file=<TMP>/image-backup.rsync.log <TMP>/srv/app/app.img <TMP>/run/mnt<TMP>/srv/app/"
}

# A mount made in another mount namespace, such as a container's, is invisible here, so a file
# attached to a loop device with no mount in sight may be in use: a WARN, not an INFO.
@test "copy_frozen copies a file attached to a loop device with no mount it can see without a freeze, with a WARN, and counts it in UNFROZEN" {
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with
    source_script
    : > "$STUB_LOG"
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=0 frozen=0 watchdog=none unfrozen=1"
    assert_text_equal "$(normalized_script_log)" "[WARN]  [TS] Copying <TMP>/srv/app/app.img without a freeze: no filesystem on its loop device is mounted; a mount in another mount namespace, such as a container's, is not seen and not frozen"
    assert_text_equal "$(freeze_trace)" "rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --stats --log-file=<TMP>/image-backup.rsync.log <TMP>/srv/app/app.img <TMP>/run/mnt<TMP>/srv/app/"
}

@test "copy_frozen thaws what it froze and keeps the image's earlier copy, with one ERROR, when a freeze fails" {
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7,/dev/loop7p1
    stub_findmnt_with "/dev/loop7=rw /mnt/a" "/dev/loop7p1=rw /mnt/b"
    echo /mnt/b > "$STUB_STATE/freeze-fails"
    source_script
    : > "$STUB_LOG"
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=1 frozen=0 watchdog=none unfrozen=0"
    assert_log ERROR "Could not freeze /mnt/b for the copy of $APP (fsfreeze: /mnt/b: freeze failed: Operation not supported); keeping the image's earlier copy of $APP"
    [ "$(script_log_count ERROR)" -eq 1 ]
    run grep -c '^rsync ' "$STUB_LOG"
    [ "$output" -eq 0 ]
    [ "$(grep -c '^fsfreeze -u /mnt/a$' "$STUB_LOG")" -eq 1 ]
    run grep -c '^fsfreeze -u /mnt/b$' "$STUB_LOG"
    [ "$output" -eq 0 ]
}

@test "copy_frozen logs one ERROR, and still thaws quietly, when the watchdog thawed before the copy ended" {
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with "/dev/loop7=rw /mnt/a"
    : > "$STUB_STATE/watchdog-fires"
    echo /mnt/a > "$STUB_STATE/thaw-fails"
    mkdir -p "$IB_RUNDIR"
    source_script
    # Called without run, so under the test's errexit: the watchdog that has ended and the thaw
    # that finds the filesystem thawed already must not stop the pass. The log exists first, as
    # log's chgrp to adm fails for a user other than root.
    : >> "$IB_LOGFILE"
    copy_frozen "$APP"
    [ "$ERRCOUNT" -eq 1 ]
    [ "${#FROZEN[@]}" -eq 0 ]
    [ -z "$WATCHDOG_PID" ]
    assert_log ERROR "The freeze watchdog thawed /mnt/a after 600 s, before the copy of $APP ended; the image's copy of $APP may be inconsistent"
    [ "$(script_log_count ERROR)" -eq 1 ]
    [ ! -e "$BATS_TEST_TMPDIR/run/freeze-watchdog.fired" ]
}

@test "copy_frozen logs one ERROR for a failed copy and one naming the command for a failed thaw" {
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with "/dev/loop7=rw /mnt/a"
    echo /mnt/a > "$STUB_STATE/thaw-fails"
    mkdispatch rsync <<'EOF'
    '-aHAX '*) exit 11 ;;
EOF
    source_script
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=2 frozen=0 watchdog=none unfrozen=0"
    assert_log ERROR "Rsync of $APP failed (exit 11)"
    assert_log ERROR "Could not thaw /mnt/a (fsfreeze: /mnt/a: unfreeze failed: Invalid argument); thaw it with: fsfreeze -u /mnt/a"
}

# Redefine loop_devices to fail as losetup -j can, then copy APP as copy_app does.
copy_app_losetup_fails() {
    loop_devices() { return 1; }
    copy_app
}

@test "copy_frozen keeps the image's earlier copy, with one ERROR, when losetup or lsblk fails, and never copies the file unfrozen" {
    source_script
    : > "$STUB_LOG"
    run copy_app_losetup_fails
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=1 frozen=0 watchdog=none unfrozen=0"
    assert_log ERROR "Could not tell which filesystems are mounted from $APP (losetup -j could not list its loop devices); keeping the image's earlier copy of $APP"
    seed_loop /dev/loop7 "$APP"
    mkdispatch lsblk <<'EOF'
    '-nrpo NAME /dev/loop7') echo 'lsblk: /dev/loop7: not a block device' >&2; exit 32 ;;
EOF
    rm "$SCRIPT_LOG"
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=1 frozen=0 watchdog=none unfrozen=0"
    assert_log ERROR "Could not tell which filesystems are mounted from $APP (lsblk could not list the devices on /dev/loop7); keeping the image's earlier copy of $APP"
    run grep -cE '^(rsync|setsid|fsfreeze) ' "$STUB_LOG"
    [ "$output" -eq 0 ]
}

# The rsync list lies on the filesystem only from the pass's own look-up on, as when an app mounts
# there after the preflight.
@test "copy_frozen freezes nothing and keeps the image's earlier copy, with one ERROR, when a filesystem it would freeze holds a path the run writes during the copy" {
    local frozen="$BATS_TEST_TMPDIR/frozen"
    mkdir -p "$frozen"
    seed_loop /dev/loop7 "$APP"
    stub_lsblk_with /dev/loop7=/dev/loop7
    stub_findmnt_with "/dev/loop7=rw /srv/app/mnt" "on:$frozen=/dev/loop7"
    source_script
    RSYNC_LIST="$frozen/image-backup.rsync.log"
    : > "$STUB_LOG"
    run copy_app
    [ "$status" -eq 0 ]
    assert_text_equal "${lines[-1]}" "errors=1 frozen=0 watchdog=none unfrozen=0"
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] Not freezing /srv/app/mnt for the copy of <TMP>/srv/app/app.img: it holds the run's rsync list <TMP>/frozen/image-backup.rsync.log, which the run writes during the copy; keeping the image's earlier copy of <TMP>/srv/app/app.img"
    run grep -cE '^(setsid|sync|fsfreeze|rsync) ' "$STUB_LOG"
    [ "$output" -eq 0 ]
}

@test "preflight_freeze exits 75 when findmnt cannot tell the file's filesystem" {
    stub_findmnt "    '-n -o TARGET -T '*) exit 1 ;;"
    source_keeping_tmp
    FREEZE_FILES=("$APP")
    IMGFILE=/mnt/backup/pi.img
    run preflight_freeze
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log)" "[ERROR] [TS] findmnt cannot tell which filesystem holds the --freeze-copy file <TMP>/srv/app/app.img"
}

# The test body runs under errexit, as a caller with set -e would: a killed watchdog's wait status
# (143), or a kill that finds the watchdog gone, must not fail stop_watchdog.
@test "stop_watchdog returns 0 both when it kills the watchdog and when the watchdog has already ended" {
    source_script
    sleep 30 3>&- &
    WATCHDOG_PID=$!
    stop_watchdog
    [ -z "$WATCHDOG_PID" ]
    : 3>&- &
    WATCHDOG_PID=$!
    wait "$WATCHDOG_PID"
    stop_watchdog
    [ -z "$WATCHDOG_PID" ]
}

# A run cut off while a filesystem is frozen ends in cleanup, which thaws before the teardown.
# Leave /mnt/a frozen for the copy of APP, as a run cut off mid-copy does, then call cleanup and
# print how many mount points stay frozen.
cleanup_frozen() {
    FROZEN=(/mnt/a)
    FREEZE_FILE="$APP"
    FREEZE_MARK=$SECONDS
    cleanup
    printf 'frozen=%s\n' "${#FROZEN[@]}"
}

@test "cleanup thaws a filesystem the run left frozen, first, and logs nothing more for a clean thaw" {
    source_script
    run cleanup_frozen
    [ "$status" -eq 0 ]
    assert_text_equal "$output" "frozen=0"
    assert_text_equal "$(normalized_stub_log)" "fsfreeze -u /mnt/a"
    [[ "$(normalized_script_log)" =~ ^\[INFO\]\ +\[TS\]\ Thawed\ /mnt/a\ after\ [0-9]+\ s$ ]]
}

# A whole nightly run with one --freeze-copy file whose filesystem is mounted read-write.
@test "A backup with --freeze-copy leaves the file out of the root pass, copies it frozen right after, and logs freeze_s and unfrozen=0 in the summary" {
    export IB_BOOTSRC=/boot/firmware
    seed_image_fs
    seed_loop /dev/loop9 "$APP"
    stub_lsblk_with /dev/loop9=/dev/loop9
    stub_findmnt_with "/dev/loop9=rw,relatime /mnt/app"
    touch "$BATS_TEST_TMPDIR/pi.img"
    use_driver <<< "$KEEP_TMP"
    run_script -o "--exclude=/srv/app/data.img" --freeze-copy "$APP" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    local root freeze boot
    root="$(grep -n '^rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --one-file-system ' "$STUB_LOG")"
    [[ "$root" == *" --exclude=/srv/app/data.img --exclude $APP / "* ]]
    freeze="$(grep -n "^rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --stats " "$STUB_LOG")"
    boot="$(grep -n '^rsync -rt ' "$STUB_LOG")"
    (( ${root%%:*} < ${freeze%%:*} && ${freeze%%:*} < ${boot%%:*} ))
    assert_log INFO "Froze /mnt/app for the copy of $APP"
    [[ "$(normalized_script_log)" =~ Run\ summary:\ .*\ disk_free_mb=393216\ freeze_s=\<S\>\ unfrozen=0$'\n' ]]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
    [ "$(script_log_count ERROR)" -eq 0 ]
}

# Two files are attached with no mount the run can see, the case a WARN flags, and a third is
# not attached at all, which is safe to copy as it is and so is not counted.
@test "A backup counts in unfrozen each --freeze-copy file it copied while attached with no mount it can see, and still succeeds" {
    local app2="$BATS_TEST_TMPDIR/srv/app/two.img" app3="$BATS_TEST_TMPDIR/srv/app/three.img"
    export IB_BOOTSRC=/boot/firmware
    seed_image_fs
    printf 'two\n' > "$app2"
    printf 'three\n' > "$app3"
    seed_loop /dev/loop7 "$APP"
    seed_loop /dev/loop8 "$app2"
    stub_lsblk_with /dev/loop7=/dev/loop7 /dev/loop8=/dev/loop8
    stub_findmnt_with
    touch "$BATS_TEST_TMPDIR/pi.img"
    use_driver <<< "$KEEP_TMP"
    run_script --freeze-copy "$APP" --freeze-copy "$app2" --freeze-copy "$app3" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 0 ]
    [ "$(script_log_count WARN)" -eq 2 ]
    assert_log INFO "Copying $app3 without a freeze: it is not attached to a loop device"
    [[ "$(normalized_script_log)" =~ Run\ summary:\ .*\ freeze_s=\<S\>\ unfrozen=2$'\n' ]]
    [[ "$(normalized_script_log)" == *$'\n[INFO]  [TS] Backup finished successfully' ]]
    [ "$(script_log_count ERROR)" -eq 0 ]
}

@test "A backup whose freeze fails keeps going, logs the ERROR and withholds the success line" {
    export IB_BOOTSRC=/boot/firmware
    seed_image_fs
    seed_loop /dev/loop9 "$APP"
    stub_lsblk_with /dev/loop9=/dev/loop9
    stub_findmnt_with "/dev/loop9=rw /mnt/app"
    echo /mnt/app > "$STUB_STATE/freeze-fails"
    touch "$BATS_TEST_TMPDIR/pi.img"
    use_driver <<< "$KEEP_TMP"
    run_script --freeze-copy "$APP" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 1 ]
    assert_log ERROR "Could not freeze /mnt/app for the copy of $APP (fsfreeze: /mnt/app: freeze failed: Operation not supported); keeping the image's earlier copy of $APP"
    assert_log ERROR "Backup completed with 1 error(s); withholding the success line"
    refute_log "Backup finished successfully"
}

@test "A backup refuses a --freeze-copy file that is missing with exit 75 before anything is written" {
    touch "$BATS_TEST_TMPDIR/pi.img"
    run_script --freeze-copy "$BATS_TEST_TMPDIR/gone.img" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log | grep ERROR)" "[ERROR] [TS] --freeze-copy <TMP>/gone.img is not a regular file"
    run grep -cE '^(mount|truncate|rsync -aHAX|install) ' "$STUB_LOG"
    [ "$output" -eq 0 ]
}

# The log lies on the file's filesystem from the start: the run stops at the preflight, so the
# filesystem is never frozen and nothing of the image is touched.
@test "A backup refuses with exit 75, before anything is written, a --freeze-copy file whose frozen filesystem would hold the run's log" {
    local frozen="$BATS_TEST_TMPDIR/frozen"
    mkdir -p "$frozen"
    export IB_LOGFILE="$frozen/image-backup.log" SCRIPT_LOG="$frozen/image-backup.log"
    seed_loop /dev/loop9 "$APP"
    stub_lsblk_with /dev/loop9=/dev/loop9
    stub_findmnt_with "/dev/loop9=rw /mnt/app" "on:$frozen=/dev/loop9"
    touch "$BATS_TEST_TMPDIR/pi.img"
    use_driver <<< "$KEEP_TMP"
    run_script --freeze-copy "$APP" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 75 ]
    assert_text_equal "$(normalized_script_log | grep ERROR)" "[ERROR] [TS] --freeze-copy <TMP>/srv/app/app.img would freeze the filesystem mounted at /mnt/app, which holds the run's log <TMP>/frozen/image-backup.log; move that path or the mount"
    run grep -cE '^(mount|truncate|rsync -aHAX|install|setsid|fsfreeze) ' "$STUB_LOG"
    [ "$output" -eq 0 ]
    [ ! -e "$BATS_TEST_TMPDIR/pi.img.inprogress" ]
}

# The rsync list's folder is on the file's filesystem only from the second look-up on, so the
# preflight passes and the freeze pass finds it.
@test "A backup whose freeze would hold the run only through a mount made after the preflight keeps going, freezes nothing, logs the ERROR and withholds the success line" {
    local frozen="$BATS_TEST_TMPDIR/frozen"
    mkdir -p "$frozen"
    export IB_BOOTSRC=/boot/firmware IB_RSYNC_LIST="$frozen/image-backup.rsync.log"
    seed_image_fs
    seed_loop /dev/loop9 "$APP"
    stub_lsblk_with /dev/loop9=/dev/loop9
    stub_findmnt_with "/dev/loop9=rw /mnt/app" "late:$frozen=/dev/loop9"
    touch "$BATS_TEST_TMPDIR/pi.img"
    use_driver <<< "$KEEP_TMP"
    run_script --freeze-copy "$APP" "$BATS_TEST_TMPDIR/pi.img"
    [ "$status" -eq 1 ]
    assert_log ERROR "Not freezing /mnt/app for the copy of $APP: it holds the run's rsync list $frozen/image-backup.rsync.log, which the run writes during the copy; keeping the image's earlier copy of $APP"
    assert_log ERROR "Backup completed with 1 error(s); withholding the success line"
    refute_log "Backup finished successfully"
    run grep -cE '^(setsid|fsfreeze -f|rsync -aHAX --numeric-ids --sparse --inplace --no-whole-file --stats) ' "$STUB_LOG"
    [ "$output" -eq 0 ]
}
