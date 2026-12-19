#!/usr/bin/env bats
# -------------------------------------------------------
# image-backup sourcing tests
#
# Checks that sourcing the script only sets globals and defines functions, that the
# IB_* seams and not their plain-named twins move the log and mount point, how the
# script extends PATH, and that executing it still runs main.
# -------------------------------------------------------

load helpers

# Stubs for every external command and the IB_* seams, so anything the script ran
# would show in the stub log or the temp log.
setup() {
    stub_init
    stub_host
    export_seams
}

teardown() {
    assert_clean_run
}

# Source image-backup in a fresh bash whose $0 is not the script, with the stubs
# first on PATH, then evaluate the shell code in $1 there.
source_in_fresh_shell() {
    PATH="$STUB_BIN:$PATH" "$BASH" -c "source \"\$1\"; eval \"\$2\"" sourcing-probe \
        "$REPO_DIR/image-backup" "$1"
}

# Print PATH as the script leaves it when sourced in a fresh bash started with PATH $1.
path_after_sourcing() {
    PATH="$1" "$BASH" -c "source \"\$1\"; printf '%s\n' \"\$PATH\"" sourcing-probe \
        "$REPO_DIR/image-backup"
}

# Print the INT, TERM, HUP and EXIT dispositions of a fresh bash with the stubs first on
# PATH, a line holding ---, then the same dispositions once it has sourced image-backup.
traps_around_sourcing() {
    PATH="$STUB_BIN:$PATH" "$BASH" -c "trap -p INT TERM HUP EXIT; echo ---; source \"\$1\"
        trap -p INT TERM HUP EXIT" sourcing-probe "$REPO_DIR/image-backup"
}

# Compared with the dispositions the shell inherited, because one started in the
# background or under nohup already ignores INT or HUP.
@test "Sourcing the script in a fresh shell runs no command, writes no log and changes no INT, TERM, HUP or EXIT trap" {
    local before after
    run --separate-stderr traps_around_sourcing
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [[ "$output" == *---* ]]
    before="${output%%---*}"
    after="${output#*---}"
    assert_text_equal "${after#$'\n'}" "${before%$'\n'}"
    [ ! -s "$STUB_LOG" ]
    [ ! -e "$SCRIPT_LOG" ]
}

# Print the umask of a fresh bash with the stubs first on PATH that sets umask 0022, a line
# holding ---, then its umask once it has sourced image-backup.
umask_around_sourcing() {
    PATH="$STUB_BIN:$PATH" "$BASH" -c "umask 0022; umask; echo ---; source \"\$1\"; umask" \
        sourcing-probe "$REPO_DIR/image-backup"
}

# main sets umask 077 as its first statement; sourcing, which never calls main, leaves it alone.
@test "Sourcing the script in a fresh shell leaves its umask as it was" {
    run --separate-stderr umask_around_sourcing
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    assert_text_equal "$output" $'0022\n---\n0022'
    [ ! -s "$STUB_LOG" ]
}

@test "Sourcing the script defines main and its steps and takes LOGFILE, RSYNC_LIST, RUNDIR, PROC_MOUNTS, LOCKFILE, BOOTSRC and TODAY from the seams" {
    source_script
    declare -F main detect_host parse_args require_root take_lock require_tools \
        cleanup on_signal usage_error assert_image_detached preflight_target create_initial_image \
        host_table copy_size read_geometry table_signature table_short finish_table fs_info \
        grow_fs size_image start_marker end_marker root_filters trim_fs forget_notrim backup \
        prepare_rundir make_root_only secure_image rotate_generations copy_generation \
        recycle_generation finish_rotation prune_generations dated_root_files verify_image \
        part_geometry attach_part detach_part_loops check_source check_boot_files \
        check_cmdline_root fstab_source check_fstab log_run_summary mb_reading free_mb_of \
        measure_image preflight_freeze freeze_targets freeze_holds_run start_watchdog stop_watchdog \
        end_freeze copy_frozen
    [ "$LOGFILE" = "$IB_LOGFILE" ]
    [ "$RSYNC_LIST" = "$IB_RSYNC_LIST" ]
    [ "$RUNDIR" = "$IB_RUNDIR" ]
    [ "$MNTPATH" = "$IB_RUNDIR/mnt" ]
    [ "$PROC_MOUNTS" = "$IB_PROC_MOUNTS" ]
    [ "$LOCKFILE" = "$IB_LOCKFILE" ]
    [ "$BOOTSRC" = /boot ]
    [ "$TODAY" = "$IB_TODAY" ]
    [ "$KEEP" = 3 ]
    [ "$FREEZE_MAX" = 600 ]
    [ "$UNFROZEN" = 0 ]
    [ ! -s "$STUB_LOG" ]
    [ ! -e "$SCRIPT_LOG" ]
}

@test "Sourcing the script runs nothing even when \$0 names the script itself" {
    run --separate-stderr env PATH="$STUB_BIN:$PATH" "$BASH" -c ". \"\$0\"" "$REPO_DIR/image-backup"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -s "$STUB_LOG" ]
    [ ! -e "$SCRIPT_LOG" ]
}

# IB_MNTPATH is no seam: the mount point follows IB_RUNDIR alone.
@test "An inherited LOGFILE, RSYNC_LIST, RUNDIR, MNTPATH, PROC_MOUNTS, LOCKFILE, BOOTSRC, TODAY or IB_MNTPATH is ignored when the IB_* seams are unset" {
    unset IB_LOGFILE IB_RSYNC_LIST IB_RUNDIR IB_PROC_MOUNTS IB_LOCKFILE IB_BOOTSRC IB_TODAY
    export LOGFILE=/x/log RSYNC_LIST=/x/list RUNDIR=/x/run MNTPATH=/x/mnt PROC_MOUNTS=/x/mounts \
        LOCKFILE=/x/lock BOOTSRC=/x/boot TODAY=1999-12-31 IB_MNTPATH=/x/seam
    run --separate-stderr source_in_fresh_shell \
        "printf '[%s]\n' \"\$LOGFILE\" \"\$RSYNC_LIST\" \"\$RUNDIR\" \"\$MNTPATH\" \"\$PROC_MOUNTS\" \"\$LOCKFILE\" \"\$BOOTSRC\" \"\$TODAY\""
    [ "$status" -eq 0 ]
    assert_text_equal "$output" \
        $'[/var/log/image-backup.log]\n[/var/log/image-backup.rsync.log]\n[/run/image-backup]\n[/run/image-backup/mnt]\n[/proc/mounts]\n[/run/image-backup.lock]\n[]\n[]'
}

@test "Sourcing the script sets VERSION from its VERSION line, over an inherited one, and runs nothing" {
    export VERSION=9.9.9
    run --separate-stderr source_in_fresh_shell "printf '%s\n' \"\$VERSION\""
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [ -n "$output" ]
    [ "$output" = "$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$REPO_DIR/image-backup")" ]
    [ ! -s "$STUB_LOG" ]
    [ ! -e "$SCRIPT_LOG" ]
}

@test "Sourcing leaves PATH unchanged when it already holds all four sbin directories" {
    local path=/opt/first:/usr/sbin:/usr/bin:/sbin:/usr/local/bin:/usr/local/sbin:/bin
    run path_after_sourcing "$path"
    [ "$status" -eq 0 ]
    [ "$output" = "$path" ]
}

@test "Sourcing appends the four sbin directories in order when PATH holds none of them" {
    run path_after_sourcing /opt/first:/usr/bin:/bin
    [ "$status" -eq 0 ]
    [ "$output" = /opt/first:/usr/bin:/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin ]
}

@test "Sourcing appends only the sbin directories PATH lacks, after its existing entries" {
    run path_after_sourcing /usr/sbin:/opt/first
    [ "$status" -eq 0 ]
    [ "$output" = /usr/sbin:/opt/first:/usr/local/sbin:/usr/local/bin:/sbin ]
}

# bash records the full path it found as BASH_SOURCE but keeps the bare name as $0,
# so a guard comparing the two would skip main here. Only main prints the usage text.
@test "Executing the script by a bare name that bash finds on PATH still runs main" {
    assert_stubs_win
    cd "$BATS_TEST_TMPDIR"
    SCRIPT=image-backup PATH="$REPO_DIR:$PATH" run_script -h
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "Usage: image-backup [options] IMGFILE" ]
    [ ! -s "$STUB_LOG" ]
}

# Write $BATS_TEST_TMPDIR/guard-probe: a main that returns $1, followed by every line
# of image-backup after main's closing brace, which is the guard that calls main.
write_guard_probe() {
    printf 'main() { return %d; }\n' "$1" > "$BATS_TEST_TMPDIR/guard-probe"
    awk '{ line[NR] = $0 } /^}$/ { last = NR } END { for (i = last + 1; i <= NR; i++) print line[i] }' \
        "$REPO_DIR/image-backup" >> "$BATS_TEST_TMPDIR/guard-probe"
}

@test "The closing guard passes the status main returns on as the script's exit status" {
    local rc
    for rc in 0 7; do
        write_guard_probe "$rc"
        run bash "$BATS_TEST_TMPDIR/guard-probe"
        [ "$status" -eq "$rc" ]
    done
}
