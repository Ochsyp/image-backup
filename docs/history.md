# Versions before 3.2.0

These versions were not released publicly. This page lists what changed in each of them for a
host that runs image-backup; the newer versions are in [CHANGELOG.md](../CHANGELOG.md).

- [3.1.0](#310): `--freeze-copy`.
- [3.0.1](#301): a grow for what the copy will write.
- [3.0.0](#300): a fixed-size image with a reserve, trim, and recovery of a stopped run.
- [2.1.0](#210): the read-only verification and `--verify`.
- [2.0.0](#200): a root-only image and weekly generations.
- [1.0.0](#100): the first release.

## 3.1.0

`--freeze-copy FILE` copies an image file that an app has loop-mounted while its filesystems are
frozen, so the backup holds that file as it stood at one moment.

- **The option.** `--freeze-copy FILE` is repeatable and long form only. The file is copied in a
  pass of its own after the root pass, while every filesystem mounted read-write from it is
  frozen. It needs `fsfreeze` and `setsid` from `util-linux`.
- **The watchdog.** A watchdog in a session of its own thaws after 600 s, even if the run is
  killed.
- **Failures.** A failed freeze, copy or thaw, and a watchdog that fired, each log an `ERROR` and
  withhold the success line. A failed freeze keeps the image's earlier copy of the file.
- **No mount.** A file attached to a loop device with no mount the run can see is copied without
  a freeze, with a `WARN`.
- **Refused files, exit 75.** A file that the root pass would not copy as one regular file is
  refused. So is one whose frozen filesystem would also hold the log, the rsync list, the run
  directory, the image's folder or the temp directory.
- **With `--verify`** the option is a usage error, exit 64.
- **Run summary.** It ends in `freeze_s`, the seconds filesystems stayed frozen, then `unfrozen`,
  the number of files copied unfrozen. Both are `0` without `--freeze-copy`.

Without `--freeze-copy` a run does what 3.0.1 did. A reader of the run summary that expects
`disk_free_mb` last must allow the two new keys.

## 3.0.1

- **A grow for what the copy will write.** Each run measures, with an rsync dry run of the root
  copy against the image mounted read-only, what the copy will write. It grows the image until
  that plus the reserve is free, never less than twice the reserve.
- **Before 3.0.1** a run grew only when less than the reserve was free. A copy that wrote more
  than the room beside the files it deletes at its end could run out of space.
- **Errors.** A grow that the host's disk or the backup disk cannot allow is an `ERROR` before the
  copy. A dry run that fails is a `WARN`, and the run then sizes from the reserve alone.
- **Run summary.** `alloc_mb` and `apparent_mb` are measured before the weekly generation, so they
  always describe the image the run backed up. `disk_free_mb` is still read at the end.
- **How much a grow leaves free.** A grow adds what is missing to twice the reserve, rounded up to
  a whole GiB. The new space's filesystem metadata takes about 1.6 % of it, so a little less than
  twice the reserve can be free after it.

## 3.0.0

The image keeps a fixed size with a reserve of free space, and rsync updates it in place. Each
run trims it, and the next run recovers a run that stopped midway.

### What changed

- **Fixed size.** The image keeps its size from run to run, with a reserve of free space in its
  root filesystem: 4096 MB by default, set with `-g`. It grows when less is free. The shrink after
  each run is gone.
- **The grow.** A grow extends the file with `truncate`, moves the backup partition table and
  extends partition 2 with `sfdisk -N 2`. It then checks and grows the filesystem with
  `e2fsck -f -y` and `resize2fs`.
- **Refused grows.** A grow that would make the image larger than the host's disk, or add more
  than the backup disk has free, is one `ERROR`, and the copy goes on.
- **Trim.** Each run trims the image's root and boot filesystems with `fstrim -v` after the copy.
  A failed trim is one `WARN`. On a backup disk that cannot punch holes, the empty file
  `IMGFILE.notrim` records it, and later runs log the refusal as `INFO`.
- **A stopped run.** The marker `IMGFILE.inprogress` exists while a run changes the image. The
  next run then checks the root filesystem with `e2fsck -f -y`, copies with `--checksum`, and
  finishes a grow that was cut off.
- **In place.** rsync writes into the image in place (`--inplace --no-whole-file`), so a changed
  file needs no room for a second copy.
- **Attached at offsets.** The partitions are attached with `losetup --offset --sizelimit`, so no
  partition node or PARTUUID of the image reaches udev.
- **A new image.** `-i` without `SIZE_MB` sizes the root partition from what the copy will hold,
  plus a tenth, plus twice the reserve. When the copy alone does not fit, `-i` stops with an
  `ERROR` and creates nothing.
- **Recycling.** Once `-k` weekly copies exist, a hard link gives the finished image its dated
  name, and the oldest copy is renamed to be the image. The next run brings it up to date.
- **Required tool.** `fstrim` is required: a host without it exits 75.

### Migration from 2.x

- Drop `-g` from root's crontab unless you want a reserve other than 4096 MB. `-g 0` never grows
  the image.
- Make room on the backup disk for the image at its full size: it no longer shrinks.
- Change whatever reads the run summary: `shrink_s` is gone, and `trim_s` and `trimmed_mb` are new.
  `free_mb` counts root's reserved blocks as free, so it reads about 5% higher.

## 2.1.0

Each finished image is checked read-only before the success line and the weekly copy, and
`--verify` runs that check alone.

### What changed

- **Verification.** Each partition is attached read-only and both filesystems are mounted
  read-only. The run checks the partition table, the ids, the partition sizes, both filesystems,
  the boot files, and that `cmdline.txt` and `fstab` name the image's own partitions.
- **A failed check** logs an `ERROR`: the run makes no weekly copy, withholds the success line and
  exits 1. A source that cannot be checked, such as `/dev/mmcblk0p2`, logs a `WARN` only.
- **`--verify`** runs the verification alone on an existing image of this host, under the lock,
  and never changes the image. It logs `Verify finished successfully` and exits 0, or logs
  `Verify completed with N error(s)` and exits 1.
- **Boot filesystem repair.** Each backup repairs the image's boot filesystem with `fsck.fat -a`
  before it mounts it. A status of 1 logs a `WARN`; 2 or more logs an `ERROR` and exits 1.
- **Run summary.** One `INFO` line, `Run summary: KEY=VALUE ...`, just before the last line of each
  backup that gets that far. It is for information only.
- **The rsync file list.** The root pass writes one line per changed path to
  `/var/log/image-backup.rsync.log`. The log keeps one `--stats` summary per pass instead.
- **ACLs and extended attributes.** The root rsync runs with
  `-aHAX --numeric-ids --sparse --one-file-system --delete-delay --stats`. The first run of 2.1.0
  writes the ACLs and extended attributes to every file that has them, so it takes longer.
- **Terminal.** Log lines go to stdout only when it is a terminal.
- **Log owner.** A log file that the run creates gets owner root, group `adm` and mode `0640`.
- **Priority.** Each run lowers its priority with `renice -n 10` and `ionice -c 2 -n 7`.
- **Required tools.** `fsck.fat` and `blockdev` are required: a host without them exits 75.
- **Removed.** The root rsync no longer excludes any file of its own accord: name each exclude
  with `-o`.

### Backups that fail from 2.1.0 on

- A host whose `fstab` or `cmdline.txt` names its root or boot partition by `UUID=`: an image
  that `-i` creates has new UUIDs, so it cannot boot. Name both by `PARTUUID=`.
- A host whose boot partition holds its kernel under a name other than `kernel*.img`, such as
  Debian's `vmlinuz-*` named with `kernel=` in `config.txt`.

## 2.0.0

The image becomes root's alone, is mounted in a private directory, and gains weekly generations.

### What changed

- **Weekly generations.** A run whose backup logged no error copies the image to
  `BASE.YYYY-MM-DD.img` beside it when none exists or the newest is 7 or more days old. It then
  removes all but the newest N.
- **`-k`, `--keep N`.** The number of weekly generations to keep: 0 to 99, 3 by default. With 0 the
  run makes and removes none.
- **Room for a copy.** A copy is made only when the directory has 105% of the image's allocated
  size free. Otherwise the run logs an `ERROR` and exits 1.
- **A clock in the future.** A newest copy dated after today logs an `ERROR`, and the run makes no
  copy.
- **Files counted as generations.** Every regular file that root owns beside the image and is
  named `BASE.YYYY-MM-DD.img` counts, a copy made by hand included, and the run may remove it.
- **Folder checks.** The image's directory and every directory above it must be owned by root and
  not writable by group or others; a directory above it may be sticky. Otherwise exit 75.
- **Owner and mode.** The image is set to root:root `0600` before it is attached, with one `WARN`
  naming what it had. A filesystem that does not keep them stops the run with exit 75.
- **umask.** The run sets `umask 077`, so what it creates is root's alone.
- **Mount point.** The image is mounted at `/run/image-backup/mnt`, with `nosuid,nodev,noexec`.
  `/run/image-backup` must be a root-owned `0700` directory, and a symlink there exits 75.

### Migration from 1.0.0

- Keep the image in a folder that passes the folder checks, and name its new path in root's
  crontab.
- Keep the image on a filesystem that stores Unix owners and modes, or mount a vfat, exFAT or
  CIFS one with the options that [What you need](../README.md#what-you-need) gives.
- Make room for N+1 weekly copies, or add `-k 0`. The first run makes a copy at once.
- 1.0.0 never set the image's mode, so an image it created under umask `022` was readable by
  every local user. If other users could read it, treat the secrets in it as exposed.

## 1.0.0

The first release.

- **Option checks.** Each refusal exits 64. `SIZE_MB` is 1 to 16777216 and `-g` 0 to 1048576. No
  value of `-i` or `-g` may start with `-`, exactly one image path is allowed, and no argument may
  hold a newline.
- **`-o`** accepts only `--exclude=PATTERN` and `--exclude-from=/FILE`, and refuses a pattern that
  rsync would read as a rule.
- **Missing tools.** A missing tool exits 75 with one error that names every missing tool. Nothing
  reads stdin.
- **Labels.** The image's filesystems take the host's labels, or `boot` and `rootfs`.
- **The lock.** An `flock` on `/run/image-backup.lock` for the whole run. A second copy logs an
  error and exits 75.
- **Exit codes.**
  - 0 on success, `-h` or `--version`;
  - 1 on a runtime failure, and 64 on a usage error;
  - 75 for a held lock, a missing tool or a refused host or target;
  - 128+n on signal n.
- **Cleanup.** One cleanup at exit unmounts the image and detaches its loop device, on errors and
  signals too.
- **Host and target checks** before anything is written. A refused host or target exits 75, and
  nothing is created.
- **Tool versions.** One `INFO` line per run with the versions of rsync, e2fsck, sgdisk and sfdisk.
- **`--version`** prints `image-backup` and the version, and exits 0 without root, the lock or a
  log line.
- **Releases.** Hosts install signed, published releases as a verified tag checkout.
