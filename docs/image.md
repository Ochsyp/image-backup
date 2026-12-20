# The image and its weekly copies

How image-backup sizes the image, where it may live, and how it keeps weekly copies:

- [Image size](#image-size): the reserve, the grow, the size of a new image and what `-i` lays
  out.
- [Sparse file and trim](#sparse-file-and-trim): the room the image takes on the backup disk.
- [A run that stops midway](#a-run-that-stops-midway): the `.inprogress` marker.
- [Where the image lives](#where-the-image-lives): the folder checks and the owner and mode.
- [Weekly generations](#weekly-generations): the dated copies beside the image.
- [How the copy treats files](#how-the-copy-treats-files): links, attributes, I/O errors and
  priority.

## Image size

The image keeps its size from run to run, so the rsync updates the files in it in place and each
run writes only what changed. Its root filesystem holds a reserve of free space for the files the
next copies add: 4096 MB, unless `-g` sets another.

### What the run measures

Before each copy the run reads how much is free in the image, and measures what the copy will
write:

1. It mounts the image's root filesystem read-only.
2. An rsync dry run with the copy's own excludes counts the bytes of the files that are new or
   changed (`Total transferred file size`), no more than the space `/` takes.
3. The log shows it as `The copy will write up to N MB into IMAGE (measured in S s)`.

The copy removes old files from the image only after it has written all new ones. So the image
needs room for the new files while the old ones are still there.

- A dry run that fails logs a `WARN`, and the run sizes from the reserve alone.
- A night after a cut-off run measures without `--checksum`. A file that the quick check takes as
  unchanged keeps its size, and the copy rewrites it in place.
- The dry run reads every file's metadata on both sides once more. So it adds to `grow_s` about the
  time rsync needs to list the files; the `INFO` line of the measurement gives its seconds.
- `-g 0` neither measures nor starts a grow; it still finishes one that a cut-off run left. A copy
  that does not fit then fails with rsync's error, and nothing checks the
  [room on the backup disk](#room-on-the-backup-disk).

### When and how much the image grows

The run grows the image when less than the reserve is free, or less than what the copy will write
plus the reserve. It grows it until the larger of these is free, rounded up to a whole GiB:

- twice the reserve;
- what the copy will write plus the reserve.

The `INFO` line of the grow names which of the two it lacked. The new space's own ext4 metadata,
about 1.6 % of it, is not counted. So a grow leaves a little less free than that, but always far
more than the reserve. Nothing ever makes the image smaller.

On most nights the copy writes a few hundred MB, and the reserve decides. After a weekly
generation is recycled, the copy goes into a file some weeks old and writes far more; the grow
makes room for it. With the default reserve a grow adds more than 4 GiB and takes a minute or two.

A grow takes four steps, each logged:

1. `truncate` makes the file larger.
2. One `sfdisk -N 2` moves the backup partition table to the new end and extends partition 2 up
   to it.
3. `e2fsck -f -y` checks the root filesystem.
4. `resize2fs` grows it to fill the partition.

Before the filesystem is touched, the run reads the table again. It stops with an `ERROR` unless
only the last usable sector and the size of partition 2 changed and `sgdisk -v` finds no problem.

A run stopped during a grow leaves an image that is larger than its table, or a filesystem
smaller than its partition. The next run sees either, logs a `WARN` and finishes the grow before
its copy.

### A grow that is refused

| Refused when the grow would | Because |
|---|---|
| make the image larger than the host's own disk | the image could then not be restored to it |
| add more than the backup disk has free | the copies would fill that room |

Either way the run:

- logs an `ERROR` before the copy, which names what the copy will write when that is what the
  grow was for;
- copies into the room there is, unless the backup disk cannot hold the copy
  ([Room on the backup disk](#room-on-the-backup-disk));
- withholds the success line, so a monitor sees it.

The image is left as it was, so the next run has nothing to recover. Move data off the host, give
the image a larger disk to restore to, or free room on the backup disk.

### Room on the backup disk

Before the copy, and before a grow, the run checks that the backup disk can hold what the copy may
newly take there. The image is sparse: a write takes new room only where the file has a hole, and a
block the file already has is rewritten in place. So the copy may newly take what it will write,
but no more than the image file's holes and what a grow about to run adds.

That figure is an upper bound, so the check can stop a copy that would have fitted
([What the run measures](#what-the-run-measures)). A changed file counts whole though only its
changed blocks are written, and new files can land on blocks the image already has.

When the backup disk has less free than that, the run:

- logs `ERROR` `DIR has only N MB free, less than the M MB the copy into IMAGE may newly take there;
  stopping before the copy`;
- exits 1 before the copy and before a new grow, so the image stays as it was, unless this run
  first finished a grow that a cut-off run left;
- removes the image's `.inprogress` marker if this run made it and wrote nothing to the image, so
  the next run is an ordinary one. Any other marker stays.

Free room on the backup disk, or exclude more with `-o`, then run again.

- The check needs what the copy will write. So it does not run with `-g 0`, on the run with `-i`
  that makes the image, or when the dry run fails.
- A free space or an image size on the backup disk that cannot be read logs a `WARN`, and the run
  goes on without the check.
- On a filesystem that copies on write, such as Btrfs, a block rewritten in place can take new room
  too. The check does not count that.

### The size of a new image

`-i` makes partition 2 as large as `SIZE_MB`. Without it, partition 2 is as large as what the
copy will hold, plus a tenth for the filesystem's own needs, plus twice the reserve.

What the copy will hold is what an rsync dry run with the same excludes counts, but no more than
the space `/` takes. rsync counts a sparse file at its full length, while the copy keeps its
holes.

Either size is cut, with a `WARN`, to the largest that keeps the image within the host's own
disk, so that it can be restored to it. The reserve then starts smaller, and the first grows are
refused until data leaves the host. When even the copy and its tenth do not fit, `-i` stops with
an `ERROR` and creates nothing.

### What -i lays out

`-i` lays out the image like the host's own disk:

- the host's partition table, with its disk id;
- its partition 1 as it is;
- its partition 2 at the same start, sized as
  [the size of a new image](#the-size-of-a-new-image) says.

- It builds the image as `PATH.partial` and renames it to `PATH` as the last step of building it,
  before the copy. So a run that fails while building leaves only the `.partial`, which the next
  `-i` run replaces. A run that fails later leaves `PATH`: run the same command without `-i`.
- The image takes the host's boot and root filesystem labels, or `boot` and `rootfs` where the
  host has none.

## Sparse file and trim

The image file is sparse: blocks that hold no data take no room on the backup disk. After each
copy the run runs `fstrim` on both of the image's filesystems. That gives the blocks of deleted
files back to the backup disk, so the file takes about as much room as its data.

- A trim that fails logs a `WARN`. The image then keeps those blocks until a later trim succeeds;
  nothing else is wrong.
- Each backup logs what its trim gave back, tagged `[FSTRIM]`, and its run summary the total as
  `trimmed_mb`.

The backup disk's filesystem must punch holes for the trim to free anything, as ext4, XFS and
Btrfs do. One that cannot, such as vfat or exFAT, refuses every trim with "the discard operation
is not supported":

1. That `WARN` comes once: the run leaves the empty file `IMAGE.notrim` beside the image, such as
   `/mnt/backup/pi.img.notrim`.
2. While that file is there, later runs log the refusal as `INFO`.
3. A run whose trims work again, with none refused, removes the file. So can you, to see the
   `WARN` once more.

To check that the backup disk punches holes, run this in a root shell (`sudo -i`) while no backup
runs. It makes a small test filesystem in the image's directory, fills and empties it, and shows
the room its file takes before and after a trim. First set `f` to a new file name in the image's
directory, one that does not exist yet. Never the image's own name: these commands overwrite and
delete `f`.

```bash
f=/mnt/backup/.image-backup/trim-test.img
truncate -s 1G "$f" && mkfs.ext4 -q -F "$f"
dev=$(losetup -f --show "$f") && mkdir /run/trim-test && mount "$dev" /run/trim-test
dd if=/dev/urandom of=/run/trim-test/data bs=1M count=200 status=none && sync && du -BM "$f"
rm /run/trim-test/data && fstrim -v /run/trim-test && sync && du -BM "$f"
umount /run/trim-test && losetup -d "$dev" && rmdir /run/trim-test && rm "$f"
```

The second `du` should show about 200 MB less than the
first. If a line fails, undo what ran before it: `umount /run/trim-test`, `losetup -d "$dev"`,
`rmdir /run/trim-test` and `rm "$f"`.

## A run that stops midway

From before its first write into the image until the image passes its
[verification](checks.md), a backup keeps a marker file beside the image. It is named after the
image with `.inprogress` added, such as `/mnt/backup/pi.img.inprogress`.

A run that finds the marker:

1. logs a `WARN`, because the last run stopped while the image was half updated;
2. checks the root filesystem with `e2fsck -f -y` before it mounts it;
3. has rsync compare the contents of every file rather than only their sizes and dates. A file
   that rsync was updating in place can keep its old size and date. That copy reads every file
   and takes longer.

A run that logs an error keeps the marker, so the run after it does the same. One error is an
exception: a grow that is refused because of the host's disk size or the backup disk's free space.
The image is then unchanged, so the marker is still removed once the image passes its
verification.

## Where the image lives

Only root may own or write to the directory that holds the image. So no other user can swap the
image for another file between the run's checks and its writes. The same goes for every
directory above it, up to `/`: whoever can write to one of them can move the image's directory
aside and put another in its place.

A directory above it may be writable by group or others only when it is sticky, like `/tmp`,
because then only root can move what root owns in it.

Before it writes anything, with or without `-i`, the run checks each of these directories. It
exits 75 with an `ERROR` that names the first one that fails, its owner and mode, and how to fix
it: mode `0755` passes, `0775` does not. On a standard host `/` and `/mnt` pass, and so does
`/mnt/backup`, the mount point in the nightly example, when root owns it with mode `0755`.

A root-owned `0700` directory also keeps other users from listing the image and its generations.
To move the image into one:

1. List what belongs to the image: `ls /mnt/backup/pi.*`. Besides `pi.img` that can be its weekly
   generations `pi.YYYY-MM-DD.img`, a `pi.img.inprogress` marker and a `pi.img.notrim` file.
2. Move them all together, naming each file in place of `FILES`:

   ```bash
   sudo install -d -m 0700 -o root -g root /mnt/backup/.image-backup &&
   sudo flock -n /run/image-backup.lock mv FILES /mnt/backup/.image-backup/
   ```

   While a backup runs, `flock -n` exits 1 and moves nothing; try again later. A generation left
   behind is never removed again, and a marker left behind loses its meaning.
3. In the same sitting, before the next run, name `/mnt/backup/.image-backup/pi.img` in root's
   crontab. A run in between exits 75 with `Image ... is missing - create it with -i`: do not
   follow that hint, as `-i` would make a second full image.

These checks assume that only root mounts and unmounts the backup disk, for example through an
entry in `/etc/fstab`. A desktop session that mounts it under `/media` for its user breaks that.

Keeping the directory away from the host's other services, for example out of any directory
mounted into containers or shared over the network, is up to you.

### Owner and mode of the image

The image itself is root's alone: owner and group root, mode `0600`.

- Without `-i`, the run sets an image with any other owner, group or mode to root:root `0600`
  before it attaches it, and logs one `WARN` naming what it had.
- `-i` sets the `.partial` that it builds the image in the same way, right after creating it.

After each change, the run reads the owner and mode back. They do not stay set on vfat, exFAT or a
CIFS share mounted with default options. Then the run exits 75 before anything is written into the
image or attached. Its `ERROR` names the owner, group and mode it finds, the filesystem's type and
the mount options that keep them ([the README, What you need](../README.md#what-you-need)). `-i`
then leaves only the `.partial`, which the next `-i` run replaces.

## Weekly generations

A run whose backup and verification logged no error also keeps weekly generations of the image.
They are copies in its directory named `BASE.YYYY-MM-DD.img`, where `BASE` is the image's file
name without a trailing `.img`. For `/mnt/backup/pi.img` they are `/mnt/backup/pi.2000-01-01.img`,
`/mnt/backup/pi.2000-01-08.img` and so on.

Two images in one directory need different `BASE` names: `pi` and `pi.img` would share their
generations.

```mermaid
flowchart TD
  A[Backup and verification logged no error, -k not 0] --> T{Newest dated after today?}
  T -->|yes| Q[ERROR, no copy]
  Q --> R
  T -->|no| B{Newest generation 7 or more days old, or none?}
  B -->|no| R[Remove all but the newest N]
  B -->|yes| C{N or more generations exist?}
  C -->|no| D[Copy the image to BASE.YYYY-MM-DD.img]
  C -->|yes| E[Hard-link the image under its dated name]
  E -->|no hard links| D
  E --> F[Rename the oldest generation to the image's name]
  D --> R
  F --> R
```

1. A run checks whether a copy is due: when there is no generation yet, or the newest is 7 or more
   days old. With `-k 0` it does nothing at all: no copy, no removal. A newest one dated after the
   host's date means no copy and an `ERROR`; the removals still run.
2. Until N generations exist, the new one is a copy of the image, made only when the free space is
   at least 105% of the space the image occupies.
3. Once N or more exist, the finished image becomes the new generation through a hard link
   under its dated name, and the oldest generation is renamed to the image's name. A backup disk
   without hard links gets a copy instead, and the oldest generation is removed.
4. Last, the run removes all but the newest N.

### When a copy is due

- A copy is made when there is no generation yet, or the newest is 7 or more days old, by the date
  in its name and the host's date. A run on the same day as the newest never copies.
- While the newest is dated after the host's date, as a wrong clock leaves, each run logs an
  `ERROR` naming it and makes no copy. It withholds the success line and exits 1, though it still
  removes old generations. Correct the clock, then rename or remove that copy.

### How many are kept

`-k N` keeps the newest N, 0 to 99, 3 by default. After its copy step, also when no copy was due
or the copy failed, the run removes all but the newest N. So a lower N takes effect at the next
run. `-k 0` turns generations off: the run makes no copy and removes none, and the generations
that exist stay until you remove them.

### Recycling, once N exist

Once N or more generations exist, the run copies nothing:

1. The finished image itself becomes the new generation, through a hard link under its dated name.
2. The oldest generation is renamed to the image's name. The next run brings that one up to date,
   which takes as long as a week's changes.

The image's name never goes missing. A run stopped between the two steps leaves the image with a
second name, which the next run sees and completes with a `WARN`. If the image has a second name that
is not a weekly generation, the run exits 75.

A backup disk without hard links, such as vfat or exFAT, refuses the link. The run then logs an
`INFO`, copies the image instead, as below, and removes the oldest generation.

### Copies

- Until N generations exist, each new one is a copy, written before the oldest is removed. So the
  directory needs room for the image and N+1 copies.
- The run copies only when the free space is at least 105% of the space the image occupies.
- A copy is sparse like the image, and root's alone: mode `0600`.
- A copy is written as `BASE.YYYY-MM-DD.img.tmp`, synced, renamed and its directory synced, so none
  is ever half written under its final name.
- An interrupted run can leave such a `.tmp` file behind. Before it copies, the run removes every
  regular file that root owns there under such a name.

### Which files the run may remove

Every regular file that root owns in the image's directory and that is named `BASE.YYYY-MM-DD.img`
counts as a generation, and the run may remove it. Only root can create files there.

So this includes a copy that you make there by hand under such a name, such as `pi.2000-01-01.img`
before an upgrade. Such a copy can put off the next weekly copy, and the run removes it once N
newer generations exist. Give a copy that you keep another name, such as
`pi.manual-2000-01-01.img`, or keep it in another directory.

The run never replaces or removes any other file. It logs an `ERROR` instead of copying when the
name it needs is taken by one.

### Errors

A failed copy or removal, or too little room, logs an `ERROR`. The run then withholds the success
line and exits 1, although the image itself is complete.

## How the copy treats files

- **What it keeps.** The root pass, `rsync -aHAX --numeric-ids`, copies hard links, ACLs and
  extended attributes, file capabilities among them, and keeps numeric owner and group ids. So a
  restored system matches the host.
- **A copy that stops midway.** rsync writes each changed file in place, so a cut leaves the
  image a mix of old and new files, and the files rsync was writing half written. The image keeps
  its `.inprogress` marker, and the next run checks it and compares every file's contents
  ([A run that stops midway](#a-run-that-stops-midway)). Until a run finishes, restore from the
  newest generation ([Restore it](../README.md#restore-it)).
- **I/O errors.** It never runs with `--ignore-errors`. So after an I/O error on the host, rsync
  deletes nothing from the image; it then exits 23, and the run stops with exit 1.
- **Files in use** are copied live
  ([the README, What can go wrong](../README.md#what-can-go-wrong)).
- **Priority.** Each run that gets the lock lowers its CPU priority with `renice -n 10` and its I/O
  priority with `ionice -c 2 -n 7`, the lowest best-effort level. Every command it starts inherits
  them, so the run yields to the host's own work. Neither tool is required: when either is missing
  or fails, the run goes on as before and logs nothing about it.
