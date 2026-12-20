# image-backup

image-backup makes a live, incremental backup of a running Raspberry Pi into a single disk image
that you can write to an SD card or SSD and boot. It is for a Pi that runs Raspberry Pi OS or
Debian and backs itself up every night, from root's crontab, onto an external disk.

Hosts install published, sealed releases only, never `main` ([Get it](#get-it)).

## What it does

Each run copies the running root filesystem and the boot partition with rsync into a sparse
`.img` file on external storage. Later runs only transfer what changed.

- **Bootable.** The image carries the host's PTUUID and PARTUUIDs, so it can be written straight
  to an SD card or SSD and booted.
- **Fixed size.** The image keeps its size from run to run, with a reserve of free space for the
  next copies. It grows only when the reserve runs low or the copy will write more than the room
  there is ([Image size](docs/image.md#image-size)).
- **Checked.** After each copy it checks the finished image read-only: its partition table and
  filesystems, the boot files, and the root partition that `cmdline.txt` and `fstab` name
  ([Checking the image](docs/checks.md)).
- **Weekly copies.** Once a week a run also copies the finished image to a dated generation beside
  it, and keeps the newest three by default ([Weekly generations](docs/image.md#weekly-generations)).
- **Success line.** It reports success only when every step and check passed.

```mermaid
flowchart TD
  S[Read the options; check for root] -->|a wrong option| U[Exit 64]
  S -->|not root| V[Exit 1]
  S --> A[Take the lock]
  A -->|another copy holds it| Y[Exit 75]
  A --> B[Check tools, host and target]
  B -->|a check fails| X[Exit 75, or 64 for -i on an existing path; nothing written]
  B --> C[Release what a killed run left]
  C --> D[Measure the copy and the backup disk's room; grow the image if needed]
  D --> E[Copy / and the boot partition; trim]
  E --> F[Verify the image read-only]
  C & D & E -->|a step cannot go on| Z[ERROR, exit 1 or 75, no run summary]
  F --> G{Any error so far, or -k 0?}
  G -->|no| H[Weekly generation]
  H --> I[Run summary]
  G -->|yes| I
  I --> J{Any error logged?}
  J -->|no| K[Backup finished successfully, exit 0]
  J -->|yes| L[No success line, exit 1]
```

1. The run reads its options and checks that it runs as root. A wrong option exits 64, a caller
   other than root exits 1. Then it takes the lock, so only one copy runs at a time.
2. It checks its tools, the host and the target, and exits 75 before writing anything when one
   fails.
3. It releases mounts and loop devices that a killed run left.
4. It measures what the copy will write. It stops when the backup disk cannot hold that, and grows
   the image when the reserve is too small.
5. It copies `/` and the boot partition into the image, and gives the blocks of deleted files back
   to the backup disk.
6. It checks the image read-only.
7. Without an error so far, and unless `-k 0`, it makes or recycles a weekly generation.
8. It logs a run summary, then the success line only if no step logged an error. Otherwise it
   exits 1.

A step after the checks that cannot go on stops the run early. It logs an `ERROR` and no run
summary, and exits:

- 75 when the image has other names than a weekly copy's, or its disk does not keep root's owner
  and mode `0600` on it;
- 1 for any other step, such as a failed copy ([Exit status](docs/logging.md#exit-status)).

## What you need

| Need | Details |
|---|---|
| A Raspberry Pi | Raspberry Pi OS or Debian, with the `/boot/firmware` or legacy `/boot` layout and a `kernel*.img` in the boot partition, as Raspberry Pi OS installs it |
| Its system disk | GPT-partitioned, with the boot partition as partition 1 and an ext4 root as partition 2 |
| Root | the run needs root privileges |
| Debian packages | `rsync`, `gdisk`, `dosfstools`, `e2fsprogs`, `fdisk`, `mount`, `util-linux` and `udev` |
| To install and update it | git 2.34 or later, and ssh-keygen from OpenSSH 8.2p1 or later (`openssh-client`) |
| A backup disk | room for the image and N+1 weekly generations, where N is `-k`, 3 by default; root-only folders and a filesystem that keeps Unix owners, below |

Install the packages: `sudo apt install rsync gdisk dosfstools e2fsprogs fdisk mount util-linux udev`.

To see whether the system disk is GPT, run `lsblk -o NAME,PTTYPE`: its line must show `gpt`.

Hosts that are refused, or whose backups always fail:

- **A kernel under another name.** A host that boots a kernel under another name, such as the
  `vmlinuz-*` that Debian's `raspi-firmware` package names with `kernel=` in `config.txt`, fails
  the verification. Every backup then exits 1 without the success line or a weekly copy.
- **MBR and other layouts** are refused: the image is always GPT and cannot carry an MBR disk's
  PTUUID and PARTUUIDs.
- **f2fs roots** are refused: the image root is always ext4, which the copied `fstab` and
  `cmdline.txt` would not match.
- **`UUID=` in fstab or cmdline.txt.** An image that `-i` creates has new filesystem UUIDs. A host
  that names its root or boot partition by `UUID=` gets an image that cannot boot, and every backup
  fails the verification. Name both by `PARTUUID=`
  ([How root= and fstab sources are read](docs/checks.md#how-root-and-fstab-sources-are-read)).

Tools:

- `fsck.fat` from `dosfstools` repairs the image's boot filesystem in each backup and checks it in
  the verification. The verification also uses `blockdev` from `util-linux`.
- A run that cannot find one of the disk, filesystem, mount, copy or check tools it runs on PATH
  exits 75 and names it. It never prompts and installs nothing.
- `--freeze-copy` also needs `fsfreeze` and `setsid` from `util-linux`.
- git and ssh-keygen check the SSH signature of each release's seal with `git verify-tag`.

The backup disk:

- Root must own the image's directory and every directory above it. Group and others must not be
  able to write to them; only a sticky directory above it, like `/tmp`, may be writable
  ([Where the image lives](docs/image.md#where-the-image-lives)).
- The filesystem must keep the image root:root `0600`, so that only root can read it. That is:
  - ext4, or another filesystem that stores Unix owners and modes;
  - vfat or exFAT mounted with `uid=0,gid=0,fmask=0177,dmask=0077`;
  - a CIFS share without Unix extensions, mounted with
    `uid=0,gid=0,file_mode=0600,dir_mode=0700`.
- Never mount a CIFS share with `dynperm` or `noperm`: the owner and mode it then shows do not
  protect the file, and the run cannot tell.

## Get it

A host keeps a release as a git checkout in `/opt/image-backup` and runs it through the symlink
`/usr/local/sbin/image-backup`. Install it by hand, as root through `sudo`, with the steps in
[Install, update and roll back](docs/install.md):

1. Install git and ssh-keygen.
2. Put the maintainer's release-signing key, its fingerprint confirmed outside GitHub, into
   `/etc/image-backup/allowed_signers`. If GitHub lists more than one signing key, stop and ask the
   maintainer.
3. Clone the repository to `/opt/image-backup` without checking anything out.
4. Check that the release is published, and verify its seal `seal/vX.Y.Z`; a release up to 3.2.0
   has none, and its own tag is verified instead. Never install a draft, a pre-release or a tag
   that the Releases page does not list. Go on only if every check holds.
5. Check the tag out, link the script and run `image-backup --version`.

The same page says how to [update](docs/install.md#update), [roll back](docs/install.md#roll-back)
and [remove it](docs/install.md#remove-it).

## Use it

```text
image-backup [options] IMGFILE
image-backup [options] -i PATH[,SIZE_MB]
image-backup --verify IMGFILE
image-backup -h | --version
```

Only `-i` creates an image. Without it, `IMGFILE` must already exist and be an image of this host.

| Option | Effect |
|---|---|
| `-i`, `--initial PATH[,SIZE_MB]` | Create a new image at `PATH`, given in place of `IMGFILE`, then back up into it. `SIZE_MB`, 1 to 16777216, sets the root partition's size ([size of a new image](docs/image.md#the-size-of-a-new-image)) |
| `-g`, `--grow MB` | Keep at least MB, 0 to 1048576, free in the image's root filesystem; default 4096. `0` starts no grow ([Image size](docs/image.md#image-size)) |
| `-o`, `--option EXCLUDE` | `--exclude=PATTERN` or `--exclude-from=/FILE` for the root pass; repeatable. Not applied to the boot partition |
| `-k`, `--keep N` | Keep the newest N, 0 to 99, [weekly generations](docs/image.md#weekly-generations); default 3. `0` turns them off: no copy, no removal |
| `--freeze-copy FILE` | Copy `FILE`, an image file that an app has attached to a loop device and mounted, while its filesystems are frozen; repeatable, long form only ([Freeze copy](docs/freeze-copy.md)) |
| `--verify` | Check the image read-only and exit without a backup ([--verify](docs/checks.md#checking-an-image-with---verify)) |
| `-h`, `--help` | Show the help and exit 0 |
| `--version` | Print `image-backup` and the version, as in `image-backup 1.2.3`, and exit 0 |

Limits on the arguments:

- `-i` is refused with exit 64 when `PATH` exists, or 75 when it is a symlink. Without `SIZE_MB`,
  the size is what the copy will hold plus a tenth, plus twice the reserve.
- `-o` refuses any other rsync option, and a `PATTERN` that rsync would read as a rule: `!`, or one
  starting with `+ ` or `- `.
- `--verify` is refused with exit 64 together with `-i`, `-g`, `-o`, `-k` or `--freeze-copy`.
- Exactly one image path is allowed, the values of `-i`, `-g` and `-k` cannot start with `-`, and
  no argument may contain a newline.

### Create the image once

Mount the backup disk first, as [What you need](#what-you-need) says. Then run `-i` once by hand,
as root, with the path of the image to create:

```bash
sudo /usr/local/sbin/image-backup -o "--exclude=/srv/app/data.img" -i /mnt/backup/pi.img
```

- Give it the same `-o` and `--freeze-copy` options as the crontab line will. rsync never deletes
  an excluded file from the image, so a file copied before it was excluded stays there.
- It copies the whole system, so it takes much longer than a nightly run. It also makes the first
  weekly generation, a second full copy.
- It ends with `Backup finished successfully`.
- The image gets its name as soon as it is built, before the copy. If the copy then fails or is
  stopped, run the same command without `-i`.
- Never put `-i` into the crontab: once the image exists, `-i` exits 64.

### Run it every night

Add a line to root's crontab with `sudo crontab -e`, for example:

```text
0 3 * * * /usr/local/sbin/image-backup -o "--exclude=/srv/app/data.img" /mnt/backup/pi.img
```

Only one copy runs at a time. Each run holds an `flock` on `/run/image-backup.lock` until it
exits. A second copy started meanwhile logs an error and exits 75 without touching the image. The
lock file is never removed.

Files in use are copied live: see [What can go wrong](#what-can-go-wrong) before you choose `-o` or
`--freeze-copy`.

### Before anything is written

The run checks the host and the target first, and exits 75 on the first problem. The checks are
in [Checks before anything is written](docs/checks.md#checks-before-anything-is-written); what
`-i` lays out is in [What -i lays out](docs/image.md#what--i-lays-out).

### See that it worked

- The log `/var/log/image-backup.log` ends with `Backup finished successfully` only when the run
  logged no error. A monitor can alert on its absence ([The log](docs/logging.md#the-log)).
- The exit status is 0 ([Exit status](docs/logging.md#exit-status)).
- `sudo image-backup --verify IMGFILE` checks an image again without changing it. It exits 75 while
  a backup runs. Until the next backup, the log then ends with `Verify finished successfully`
  instead of `Backup finished successfully`, so a monitor that watches for the success line
  alerts.

## Restore it

This works from the backup disk alone, also when the Pi is dead.

1. Pick the newest finished backup. List the image and its weekly generations, as root:
   `sudo ls -l --time-style=long-iso /mnt/backup/`.
   - A `pi.img.inprogress` file beside the image: its last backup stopped midway, even when
     `--verify` passes. Take the newest generation. With `-k 0` there is none, and no finished
     backup is left.
   - Otherwise take the image only if its time is on or after the date in the newest
     generation's name. A night that recycles a generation gives the image's name to an older
     file, which keeps its older time until the next run brings it up to date.
   - The newest generation is always a finished image that passed its checks, as it was on the
     date in its name. It restores the same way as the image.
2. Check it read-only.
   - On the host it comes from: `sudo image-backup --verify` with its path
     ([--verify](docs/checks.md#checking-an-image-with---verify)).
   - On another Linux computer `--verify` refuses to run. Check the partition table and the root
     filesystem instead, putting partition 2's `Start` sector from the first command in place of
     `START`:

     ```bash
     sudo sfdisk -l /mnt/backup/pi.img
     sudo e2fsck -fn "/mnt/backup/pi.img?offset=$((START * 512))"
     ```

     `e2fsck -fn` changes nothing, and exit 0 means it found no fault. This checks less than
     `--verify`: not the boot partition, its files or the PARTUUIDs.
3. Never leave the restored disk and the original attached to one Pi, also not while you write
   it. Both have the same PTUUID and PARTUUIDs, and `fstab` and `cmdline.txt` find the boot and
   root partitions by PARTUUID.
4. Find the target before you write: everything on it is lost. Run
   `lsblk -o NAME,SIZE,TYPE,TRAN,RM,MODEL,MOUNTPOINTS`. A card in a USB reader, or a USB disk,
   shows `usb` under `TRAN`, with its size and model. It shows none of the running system's mount
   points, such as `/` or `/boot/firmware`.
5. Write the image or the generation to the target with Raspberry Pi Imager (*Use custom*) or
   `dd`. Both files are readable by root only. Run the tool as root, or copy the file as root to
   the machine that writes the card; keep that copy as private as the original.
6. After the first boot, expand the root filesystem, for example with `raspi-config`. The image's
   root partition holds the data and the reserve, usually less than the card or SSD.

Until you expand it, users other than root may find little or no space available. ext4 keeps about
5% of the filesystem for root, and the reserve that the grow keeps counts those blocks as free.

## What can go wrong

| What you see | What it means, and what to do |
|---|---|
| Exit 75, `ERROR` naming a directory, its owner and mode | a folder of the image fails the root-only check: fix it as the line says ([Where the image lives](docs/image.md#where-the-image-lives)) |
| Exit 75, `ERROR` naming owner, mode, filesystem type and mount options | the backup disk does not keep root:root `0600`: mount it with the options in [What you need](#what-you-need) |
| Exit 75, a tool named as missing | install its Debian package |
| Exit 75, `ERROR` that another copy holds the lock | a backup is running: try again once it has ended. The same exit comes when the lock file cannot be opened |
| Exit 75, `ERROR` about `/run/image-backup` | the run directory is a symlink, or cannot be made a root-owned `0700` directory |
| `Backup completed with N error(s); withholding the success line` | a step or a check failed: read the `ERROR` lines above it ([What a failed check does](docs/checks.md#what-a-failed-check-does)) |
| `ERROR` that a grow is refused | the host's disk or the backup disk lacks room ([A grow that is refused](docs/image.md#a-grow-that-is-refused)) |
| Exit 1, `ERROR` that the backup disk has less free than the copy may newly take | the run stopped before the copy and before any grow: free room on the backup disk, or exclude more with `-o`, then run again ([Room on the backup disk](docs/image.md#room-on-the-backup-disk)) |
| `ERROR` that a weekly copy is dated after today | the clock was wrong: correct it, then rename or remove that copy ([When a copy is due](docs/image.md#when-a-copy-is-due)) |
| `WARN` that the trim is not supported | the backup disk's filesystem cannot punch holes; nothing else is wrong ([Sparse file and trim](docs/image.md#sparse-file-and-trim)) |
| `WARN` that the last run stopped midway | the run checks the filesystem and compares every file this time ([A run that stops midway](docs/image.md#a-run-that-stops-midway)) |

Files in use are copied live. Databases, and loop images mounted from `/`, can restore in an
inconsistent state. Exclude them with `-o`, stop their services first, or, for a loop image, name
it with `--freeze-copy` ([Freeze copy](docs/freeze-copy.md)).

## Repository layout

- `image-backup`: the script, the one file a host runs.
- `docs/`: the details pages.
- `tests/`: the bats suites, their stubs, fixtures and golden files.
- `ci/`: the scripts CI runs, and the Debian image of the system stage.
- `.github/`: the workflows and the repository standard's copies.
- `.githooks/`: the hooks that check every commit and push.

## Where the details are

| Page | What it says |
|---|---|
| [docs/install.md](docs/install.md) | install, update, roll back, remove |
| [docs/image.md](docs/image.md) | image size and grows, trim, a stopped run, where the image lives, weekly generations |
| [docs/checks.md](docs/checks.md) | the verification, repairing the boot filesystem, `--verify` |
| [docs/freeze-copy.md](docs/freeze-copy.md) | `--freeze-copy` |
| [docs/logging.md](docs/logging.md) | the log, the run summary, exit status, the stable interface |
| [docs/testing.md](docs/testing.md) | the test suites, how to run them, and what they cannot show |
| [docs/history.md](docs/history.md) | what changed in the versions before 3.2.0 |
| [SECURITY.md](SECURITY.md) | the trust model, releases, and what the run protects |
| [CHANGELOG.md](CHANGELOG.md) | what changed in each release |
| [CONTRIBUTING.md](https://github.com/Ochsyp/image-backup/blob/main/CONTRIBUTING.md) | how to change the repository, test it and release it |

## Licence

MIT: see [LICENSE](LICENSE).
