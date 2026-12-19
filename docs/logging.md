# Log, exit status and interface

What a run writes, what it exits with, and what stays stable between releases:

- [The log](#the-log): its path, line format, levels and tags.
- [Run summary](#run-summary): the `INFO` line with the run's figures.
- [The rsync file list](#the-rsync-file-list).
- [Exit status](#exit-status).
- [The stable interface](#the-stable-interface).

## The log

The script's own messages and the output of rsync, sfdisk, e2fsck, fsck.fat, resize2fs and fstrim
go to `/var/log/image-backup.log`:

```text
[INFO]  [2000-01-01 03:00:00] Backup finished successfully
```

- **Levels** are `INFO`, `WARN` and `ERROR`.
- **Tags.** Output of the tools it runs carries a tag such as `[RSYNC]`, `[RSYNC-BOOT]`,
  `[SFDISK]`, `[E2FSCK]`, `[FSCK-FAT]`, `[RESIZE2FS]` or `[FSTRIM]`. `[FSCK-FAT]` tags the output
  of both the repair of the image's boot filesystem in each backup and its check in the
  verification. A repair that exits 1 also logs a `WARN`
  ([Repairing the boot filesystem](checks.md#repairing-the-boot-filesystem)).
- **Terminal.** Each line also goes to stdout, its level in colour, when stdout is a terminal, as
  when you run the script by hand. Under cron it is not, so a run writes no log line to stdout.
- **Tool versions.** Each run that gets the lock and finds its tools logs the versions of rsync,
  e2fsck, sgdisk and sfdisk in one `INFO` line, before it checks the host.
- **Usage errors** from parsing the command line are logged as `ERROR` lines, with the help text
  on stderr.
- **No line per copied file.** Each rsync pass logs its `--stats` summary instead: the number of
  files, of created, deleted and transferred ones, the sizes, and the bytes sent and received.

### The success lines

The final `Backup finished successfully` line is written only when the run logged no error, so a
monitor can alert on its absence. An image that fails the [verification](checks.md) logs such an
error.

A `--verify` run never writes it. Once its checks have run, it ends with
`Verify finished successfully` or `Verify completed with N error(s)`. A monitor that reads only the
log's last line sees that until the next backup.

### What is not logged

The raw stderr of some commands is not logged:

| Kind | Commands |
|---|---|
| mounts and devices | `mount`, `umount`, `losetup`, `blkid`, `findmnt`, `lsblk`, `partx`, `blockdev` |
| files | `truncate`, `stat`, `install`, `mkdir`, `chown`, `chmod`, `cp`, `sync`, `mv`, `rm` |
| other | `uname`, `df`, `du` |

Under cron, that stderr goes only to cron's
mail; the step's own `ERROR` line still goes to the log.

### Owner, mode and rotation

- A log file that the run creates gets owner root, group `adm` and mode `0640`. So a log shipper
  in group `adm`, which Debian lets read the logs in `/var/log`, can read it. Where no group `adm`
  exists, the file stays in group root.
- The run never changes the owner, group or mode of an existing log.
- Rotate the log with logrotate, using `copytruncate`, so a log shipper's read position stays
  valid. A rotated log holds no success line until the next run, which a monitor of the last line
  sees. `copytruncate` also keeps the owner, group and mode.

## Run summary

Each backup that reaches its end logs one `INFO` line just before its last one, also when it
logged an error:

```text
[INFO]  [2000-01-01 03:24:10] Run summary: total_s=900 grow_s=5 rsync_s=600 trim_s=20 verify_s=250 generation_s=5 grown_mb=0 free_mb=5000 trimmed_mb=1000 alloc_mb=60000 apparent_mb=64000 disk_free_mb=400000 freeze_s=0 unfrozen=0
```

| Key | Value |
|---|---|
| `total_s` | the seconds since the run started |
| `grow_s` | the seconds of the size check, with its dry run and any grow |
| `rsync_s` | the seconds of the rsync passes, the `--freeze-copy` pass included |
| `trim_s` | the seconds of the trim |
| `verify_s` | the seconds of the verification |
| `generation_s` | the seconds of the weekly generation, with its removals |
| `grown_mb` | the MB the image grew by, `0` when it did not |
| `free_mb` | the MB free in the image's root filesystem right after the root rsync |
| `trimmed_mb` | the MB the trim discarded in the image's two filesystems, `-` when the run did not trim |
| `alloc_mb` | the MB that the image this run backed up occupies on its disk, before the weekly generation |
| `apparent_mb` | that image's size as a file, before the weekly generation |
| `disk_free_mb` | the MB available on that disk at the end of the run |
| `freeze_s` | the seconds filesystems stayed frozen for `--freeze-copy`, `0` without it |
| `unfrozen` | the `--freeze-copy` files copied while attached to a loop device with no mount the run can see, `0` without `--freeze-copy` |

- Each `_s` value is `0` for a step that did not run.
- Each value is a whole number without a unit, or `-` when it cannot be read.
- `free_mb` counts root's reserved blocks as free, as the grow does, so it compares with the
  reserve. `df` on the mounted image shows about 5% of the filesystem less as available.
- The first trim after a mount discards all of a filesystem's free space, most of which is already
  a hole in the image file. So `trimmed_mb` is not what the backup disk got back. The change in
  `alloc_mb` from one run to the next shows that, except across a night that recycled a weekly
  generation.
- A night that recycles the oldest generation gives the image's name to that older file. So the
  next night backs up into it, and that night's `alloc_mb` and `apparent_mb` can jump from the
  night before.
- `unfrozen` counts the `WARN` case of [Freeze copy](freeze-copy.md#how-the-file-is-copied), whose
  copy may be inconsistent. A file copied with an `INFO` is not counted, as no filesystem is
  mounted read-write from it. A monitor can alert when `unfrozen` is above `0`. The key is not part
  of the stable interface, so check after each update that it still exists.
- A run that an error or a signal ends early logs no summary, and neither does `--verify`.

The line is for information only: its keys and values are not part of the stable interface.

## The rsync file list

The root pass writes one line for every path it changes, in rsync's itemized format, to
`/var/log/image-backup.rsync.log`.

- Each backup empties that file and sets its mode to `0600` before it mounts the image. So the
  file holds the latest backup's changes, and only root can read it.
- A backup that cannot do either exits 1 before anything mounts.
- The root pass excludes the file from the copy, it needs no rotation, and `--verify` never
  touches it.

## Exit status

| Status | Meaning |
|---|---|
| `0` | Success, `-h` or `--version`; for `--verify`, every check passed |
| `1` | A runtime failure, such as a caller that is not root, or a run that logged an error; for `--verify`, a check failed |
| `64` | A usage error: see the list below |
| `75` | A run that cannot or must not start: see the list below |
| `128+n` | Stopped by signal n: `130` for INT, `143` for TERM, `129` for HUP |

A run that logged an error is, for example, an image that fails the [verification](checks.md), or a
failed weekly copy.

Exit 64, a usage error:

- an unknown option, or a missing or invalid option value;
- an argument holding a newline;
- no image path, or more than one;
- `--verify` together with `-i`, `-g`, `-o`, `-k` or `--freeze-copy`;
- a file that `--freeze-copy` names twice;
- `-i` naming an image that exists.

Exit 75:

- another copy holds the lock, or the lock file cannot be opened;
- a required tool is missing;
- the host fails a check;
- the target is refused. This includes:
  - an image with a second name that is no weekly generation;
  - an image directory that root does not own, or that group or others can write to;
  - a directory above it that root does not own, or that group or others can write to without the
    sticky bit;
  - an image, or the `.partial` that `-i` builds, that does not stay root:root `0600` after
    `chown` and `chmod`;
- the run directory `/run/image-backup` is a symlink, or cannot be made a root-owned `0700`
  directory;
- a `--freeze-copy` file is refused ([Freeze copy](freeze-copy.md#files-that-are-refused)).

`-h` prints the help and `--version` the version, and neither runs anything else.

Every non-zero exit logs an `ERROR` line, except one caused by:

- a signal other than INT, TERM and HUP;
- any signal before the traps are set, just after the lock is taken.

Once the traps are set, an exit through an error, INT, TERM or HUP still tries to unmount the image
and detach its loop devices, the verification's read-only ones included. It logs an `ERROR` if it
cannot. A teardown that does not complete stops the run before anything else writes to the image.

## The stable interface

These stay stable between releases:

- the command-line options, `-k` and its default of 3 and `--verify` included, and the exit codes
  above;
- the targets the script accepts, as the README's [Use it](../README.md#use-it) and
  [Where the image lives](image.md#where-the-image-lives) describe them:
  - without `-i`, an image of this host that exists; with `-i`, a path that does not;
  - in either case, in a directory on a backup disk that root owns and that group and others
    cannot write to;
  - below directories that root owns and that group and others cannot write to unless they are
    sticky;
  - on a filesystem that keeps the image root:root `0600`;
- the weekly generations: their names, `BASE.YYYY-MM-DD.img` beside the image, one at most every 7
  days, and `-k N` keeping the newest N;
- `image-backup -h` and `image-backup --version`, each given alone, print to stdout and exit 0
  without root, without the lock and without writing the log. So a host can run either as a smoke
  test at any time, even while a backup runs;
- the `flock` on `/run/image-backup.lock`, held for the whole run: a second copy logs an error and
  exits 75 without touching the image;
- the log at `/var/log/image-backup.log`, its line format, and a last line whose message is
  exactly:
  - `Backup finished successfully` in a backup that succeeded;
  - `Verify finished successfully` in a `--verify` run whose checks all passed;
- the script sources no other file and reads no configuration file, so it runs from a checkout or
  as a single copied file.

A log shipper and alert rules that read the log can depend on its path, line format and success
lines. The other messages, the run summary among them, and the rsync file list are not part of the
interface.

Versions follow [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html). A change to any
of these, to the meaning of an option, or to how the script stores the image and its generations
needs a new major version. `image-backup --version` prints the version of the copy it runs.
