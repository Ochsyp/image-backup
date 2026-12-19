# Checking the image

After each copy, image-backup checks the finished image without writing to it. This page covers:

- [Checks before anything is written](#checks-before-anything-is-written): the host and the target.
- [The verification](#the-verification): the ten checks, in order.
- [How root= and fstab sources are read](#how-root-and-fstab-sources-are-read).
- [What a failed check does](#what-a-failed-check-does).
- [Repairing the boot filesystem](#repairing-the-boot-filesystem), in each backup and by hand.
- [Checking an image with --verify](#checking-an-image-with---verify).

## Checks before anything is written

The run checks the host and the target, and exits 75 on the first problem:

- The host must have one GPT disk with boot as partition 1 and an ext4 root as partition 2, and
  valid GUIDs for both PARTUUIDs and the PTUUID.
- The image path must end in a file name and must not be a symlink.
- Its directory must exist, and must not lie on the host's root or boot partition or on a loop
  device. So an unmounted backup disk stops the run instead of filling the root filesystem.
- Root must own that directory and every directory above it. Group and others must not be able to
  write to that directory, nor to a directory above it unless that one is sticky, like `/tmp`.
- Without `-i`, the image must be a regular file whose disk id is the host's PTUUID.
- Each `--freeze-copy FILE` must be one that the root pass would copy, and its frozen filesystem
  must hold no path that the run writes during its copy.

## The verification

The run attaches each partition read-only to a loop device of its own, at the partition's offset
and size and without a partition scan. So no partition node or PARTUUID of the image reaches
udev. It mounts both filesystems read-only where a backup mounts them. The checks run in this
order:

1. **Partition table.** `sgdisk -v` must report `No problems found`.
2. **Ids.** The image's disk id must be the host's PTUUID, and partitions 1 and 2 must carry the
   host's boot and root PARTUUIDs.
3. **Partitions.** `partx` must give each partition's start and size. The loop device attached
   there must have exactly that size as `blockdev` reports it; a file that ends inside a partition
   fails here.
4. **Filesystems.** `e2fsck -fn -E no_optimize_extents` on the root filesystem and `fsck.fat -n`
   on the boot filesystem must exit 0.
   - `no_optimize_extents` keeps e2fsck from reporting an extent tree only because it could be
     narrower or shallower.
   - Neither writes. Their output reaches the log tagged `[E2FSCK]` and `[FSCK-FAT]`.
   - Each backup repairs the boot filesystem before it copies into it
     ([Repairing the boot filesystem](#repairing-the-boot-filesystem)).
5. **Mounts.** The root filesystem is mounted at `/run/image-backup/mnt` with
   `ro,noload,nosuid,nodev,noexec`; `noload` keeps its journal from being replayed. The boot
   filesystem is mounted inside it with `ro,nosuid,nodev,noexec`, at the host's boot mount point,
   `/boot/firmware` or `/boot`. The image's root filesystem must hold that directory.
6. **Boot files.** The boot partition must hold a `cmdline.txt` and a `config.txt`, neither of
   them empty, and at least one `kernel*.img`, the name under which Raspberry Pi OS installs a
   kernel. A kernel that `config.txt` loads under another name with `kernel=` does not count
   ([the README, What you need](../README.md#what-you-need)).
7. **Kernel command line.** The `root=` in `cmdline.txt` must name partition 2. Only the file's
   first line counts, and on it the last `root=`, as the kernel reads it. A `cmdline.txt` without
   one fails.
8. **fstab.** In the image's `/etc/fstab`, each line whose mount point is `/` must name partition
   2, and each line whose mount point is the boot mount point partition 1.
   - Comments, blank lines and the lines for any other mount point, such as a data disk mounted by
     `UUID=`, are skipped.
   - A missing `fstab`, or one with no line for `/` or for the boot mount point, fails.
9. **Kernel modules.** The image should hold `/lib/modules/RELEASE` for the running kernel, with
   `RELEASE` as `uname -r` prints it. A missing one logs a `WARN` only. After a kernel update that
   the host has not rebooted into, the running release's modules are gone, and the image boots the
   new kernel.
10. **Teardown.** Both filesystems are unmounted and both loop devices detached. A mount or a loop
    device that stays fails.

## How root= and fstab sources are read

A `root=` value or an `fstab` source passes when it names the partition in one of these forms:

| Form | X is |
|---|---|
| `PARTUUID=X` | the host's PARTUUID of that partition, which the image carries |
| `UUID=X` or `LABEL=X` | the UUID or the label of the image's own filesystem on that partition, as `blkid -p` reads it from the read-only loop device |

- PARTUUIDs and UUIDs compare in either case, labels exactly, case included.
- Any other form, such as `/dev/mmcblk0p2`, cannot be checked against the image and logs a `WARN`
  only.
- An `ERROR` or a `WARN` about a `root=` value or an `fstab` source quotes it as the file spells
  it.

Each `fstab` source is read as `mount` reads it:

- an octal escape such as `\040` for a blank is decoded;
- one pair of quotes, single or double, around the value of `PARTUUID=`, `UUID=` or `LABEL=` is
  dropped, so `PARTUUID="X"` passes;
- a value that lacks its closing quote names no partition and fails.

A `root=` value is compared as `cmdline.txt` writes it.

An image that `-i` creates has new filesystems, with UUIDs other than the host's. So a host whose
`fstab` or `cmdline.txt` names its root or boot partition by `UUID=` gets an image that cannot
boot, and every backup into it fails the verification. Naming both partitions by `PARTUUID=`,
which the image keeps, passes.

## What a failed check does

Each failed check logs an `ERROR`. The verification goes on with every check that the failure does
not block, so one run reports every problem it can reach. Without a mounted root filesystem, for
example, the checks of the files in it cannot run.

Any `ERROR` withholds the success line. The run then:

- logs its [run summary](logging.md#run-summary) and
  `Backup completed with N error(s); withholding the success line`;
- makes and removes no weekly copy;
- exits 1.

The image stays as the backup left it. A `WARN` changes nothing.

`e2fsck -f` reads all of the root filesystem's metadata, so the verification adds to the time of
each run; `verify_s` in the run summary shows how much. Nothing stays attached or mounted after
it. An exit through an error or a signal during the verification unmounts and detaches through the
same cleanup as a backup. The next run releases what a killed one left.

## Repairing the boot filesystem

Each backup repairs the image's boot filesystem with `fsck.fat -a` on its partition 1, right after
it attaches the image and before it mounts it read-write. Linux never clears a FAT dirty bit that
it finds at mount, and the verification's `fsck.fat -n` exits 1 on one. So a crash or a power loss
while a backup has the image mounted would otherwise fail every later run.

| `fsck.fat -a` exits | The run |
|---|---|
| 0 | logs only its output, tagged `[FSCK-FAT]` |
| 1: it repaired something, or hit a fatal error | also logs the first line below as a `WARN` and goes on; the verification's `fsck.fat -n` then decides |
| 2 or more | logs the second line below as an `ERROR`, detaches the loop device and exits 1 before anything is mounted or copied |

```text
fsck.fat -a on partition 1 of IMGFILE returned 1 (errors found and corrected, or a fatal error)
fsck.fat -a on partition 1 of IMGFILE failed (exit N)
```

The boot rsync that follows a repair recopies any file that the repair truncated or removed.

### Repairing by hand

`--verify` never repairs, and the next backup repairs the image itself. An image that no backup
touches, such as a weekly copy that version 2.0.0 made, can be repaired by hand while no backup
runs.

1. Open a root shell that holds the lock:

   ```bash
   sudo flock -n /run/image-backup.lock bash
   ```

   While a backup runs, `flock -n` exits 1 at once; try again later. A backup that starts while
   the shell is open exits 75, so leave the shell once you are done.

2. In that shell, set `img` to the image's path and read the start and the size of its partition
   1, in 512-byte sectors:

   ```bash
   img=/mnt/backup/.image-backup/pi.2000-01-01.img
   read -r start sectors < <(partx -g -o START,SECTORS -n 1 "$img")
   echo "$start $sectors"
   ```

   Go on only if it prints two numbers, such as `2048 1048576`.

3. Attach the partition to a loop device of its own, repair it, detach it and leave the shell:

   ```bash
   dev=$(losetup -f --show --offset $((start * 512)) --sizelimit $((sectors * 512)) "$img")
   fsck.fat -a "$dev"
   losetup -d "$dev"
   exit
   ```

4. After you leave the shell, `image-backup --verify` with the image's path checks it. Inside the
   shell, which holds the lock, it would exit 75.

## Checking an image with --verify

`image-backup --verify IMGFILE` runs the verification alone on an existing image of this host, for
example one you are about to restore:

```text
sudo image-backup --verify /mnt/backup/.image-backup/pi.img
```

- It runs as root and under the lock, so it exits 75 while a backup runs.
- It makes the same host, target and run directory checks as a backup, with exit 75 on a refusal.
- Then it releases what an earlier run left mounted or attached, runs the checks and stops.
- A `.inprogress` marker beside the image makes it log a `WARN` first: a backup into the image
  stopped before it finished, so the image may be partly updated.
- It never changes the image, not even its owner or mode, or a dirty bit on its boot filesystem.
- It copies nothing, leaves the rsync file list alone, makes and removes no weekly copy and logs no
  run summary.
- A weekly generation, named in place of the image, is checked the same way, since it is a copy of
  the image with the host's ids.

| Result | Last log line | Exit |
|---|---|---|
| every check passes | `Verify finished successfully` | 0 |
| a check fails | `Verify completed with N error(s)`, as an `ERROR` | 1 |
| together with `-i`, `-g`, `-o`, `-k` or `--freeze-copy` | a usage error | 64 |

It never logs `Backup finished successfully`.
