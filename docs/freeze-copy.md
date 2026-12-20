# Freeze copy

`--freeze-copy FILE` is for an image file that an app keeps its data in and has attached to a loop
device and mounted, such as `/srv/app/app-data.img`. Copied live, such a file can change while
rsync reads it, and the copy can hold a filesystem that no moment of the host ever had. This page
covers:

- [How the file is copied](#how-the-file-is-copied)
- [What the freeze promises](#what-the-freeze-promises), and what an app sees
- [Thaw and failure](#thaw-and-failure)
- [Files that are refused](#files-that-are-refused)

Name the file in root's crontab line, for example:

```text
0 3 * * * /usr/local/sbin/image-backup --freeze-copy /srv/app/app-data.img /mnt/backup/pi.img
```

The README gives the option's form in [Use it](../README.md#use-it) and the tools it needs in
[What you need](../README.md#what-you-need).

## How the file is copied

1. The root pass leaves each such file out. rsync keeps an excluded file's copy in the image, so
   the copy from the night before stays.
2. Right after the root pass, the run copies each file into the image with the root pass's own
   rsync options.
3. During that copy, every filesystem mounted read-write from the file's loop devices, their
   partitions included, is frozen with `fsfreeze`. The run logs `Froze MOUNT for the copy of FILE`
   and `Thawed MOUNT after N s`.

Some files are copied without a freeze:

| The file | Copied | Logged |
|---|---|---|
| has no filesystem mounted read-write from it: not attached to a loop device, or mounted read-only | the same way, without a freeze | an `INFO` line that says why |
| is attached to a loop device with no mount the run can see | without a freeze | a `WARN` |

A mount made in another mount namespace, such as a container's, is not visible to the run and is
not frozen: mount the file where the host sees it. To alert on the `WARN` case, see `unfrozen` in
the [run summary](logging.md#run-summary).

## What the freeze promises

The copy is the filesystem as it stood at one moment, as after a power cut at that moment.

- ext4's journal recovers from that, and so does a database that keeps its own log, such as SQLite
  or PostgreSQL.
- It does not promise more than a power cut would: data an app holds in memory and has not written
  is not in the copy.

What an app sees: while its filesystem is frozen, reads go on and every write waits until the
thaw. The freeze lasts as long as the copy of that file, which rsync keeps short by writing only
the blocks that changed.

## Thaw and failure

The filesystems are thawed right after the copy, and on every way the run ends, a signal included.

- A watchdog that runs in a session of its own thaws them after 600 s even if the run is killed
  outright. The run then logs an `ERROR`, because its copy was not frozen to the end.
- If a filesystem is still frozen after both the run and the watchdog have ended, thaw it by hand
  with `fsfreeze -u MOUNT`.

Each of these logs an `ERROR`:

- a freeze that fails: the run thaws what it froze and keeps the image's copy from the night
  before;
- a look-up of what is mounted from the file that fails: the same;
- a failed copy or thaw.

Each such `ERROR` withholds the success line and the weekly generation, and the run still completes
its other steps.

## Files that are refused

Before anything is written, the run exits 75 for a `FILE` that:

- is not an absolute path;
- holds one of `* ? [ ] \`;
- is not a regular file, is a symlink, or is reached through one;
- is the image itself;
- is not on the root filesystem;
- lies under one of the root pass's excludes, `-o`'s plain paths included.

Do not also exclude it with an `-o` pattern: the run checks only plain paths.

A file that `--freeze-copy` names twice is a usage error, exit 64.

The run also exits 75 for a `FILE` whose filesystem, frozen, would also hold one of these:

- the run's log;
- its rsync list;
- its run directory;
- the image's folder;
- the temp directory (`$TMPDIR`, else `/tmp`).

The run writes to each of them during the copy, so it would wait on its own write until the
watchdog thaws. The `ERROR` line names the path and the mount; move one of them.

A mount that appears after the run started is found right before the freeze: the run logs an
`ERROR` and freezes nothing, as for a failed freeze. Only a path that lies on
the frozen filesystem itself, a bind mount of it included, is found. One on a filesystem stacked on
it, such as an overlay, is not.
