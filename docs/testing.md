# Testing

How the tests of image-backup work, for someone who changes the repository. The checks to run
before a push are in CONTRIBUTING.md, Checks. This page covers:

- [The unit suite](#the-unit-suite): `bats tests/`, its stubs and its golden files.
- [The container suites](#the-container-suites): the real disk tools, in CI only.
- [What the tests cannot show](#what-the-tests-cannot-show).

## The unit suite

The tests use [bats-core](https://github.com/bats-core/bats-core) 1.5 or later with stub commands,
so they need neither root nor a real disk. Run them from the repository root, in Git Bash or on
Linux:

```bash
bats tests/
```

| File | What it holds |
|---|---|
| `tests/characterize.bats` | whole runs of the real script, pinned to golden command traces and log messages |
| `tests/fullrun.bats` | whole runs, `--verify` among them, through the grow, backup, verification, run summary, success gate and early exits |
| `tests/units.bats` | single functions of the sourced script, against the stubs |
| `tests/freeze.bats` | `--freeze-copy`: its checks, how a run finds the file's filesystems, and the frozen copy |
| `tests/interface.bats` | the stable interface a test can see: `-h`, `--version`, exit codes |
| `tests/sourcing.bats` | that sourcing the script only sets globals and defines functions, and the `IB_*` variables |
| `tests/grow.bats` | the functions that keep the image at its size, against stubs that keep the image's size, partition table and root filesystem in the test's state |
| `tests/gates.bats` | the tool sets, hosts and targets the script must refuse; each refusal writes nothing |
| `tests/verify.bats` | the verification's functions, against stubs that attach each partition at its offset and mount a seeded tree |
| `tests/workflows.bats` | the workflows, held to pinned actions, unpersisted credentials and the system stage's settings |
| `tests/lint.bats` | syntax and ShellCheck of the script and `ci/` |
| `tests/harness.bats` | the test helpers on their own |
| `tests/ci-system.bats` | `ci/system`, with stub `git`, `docker` and `uname` |

More on some of them:

- `tests/grow.bats` covers:
  - the size check and the grow, and the finish of a cut-off grow;
  - the cap at the host's disk;
  - the check that the backup disk holds the copy;
  - the run marker and the trim;
  - the sizing of a new image with `-i`.
- `tests/gates.bats`: its symlink cases use `MSYS=winsymlinks:sys`, so Git Bash makes a link that
  its own `[[ -L ]]` sees.
- `tests/verify.bats` seeds the tree that it mounts as a filesystem through `image_fs` and
  `seed_image_fs`. It holds each check to its `ERROR` or `WARN`, every attach and mount to
  read-only, and every way out to a full teardown.

### Golden files

`UPDATE_GOLDEN=1 bats tests/characterize.bats tests/fullrun.bats` regenerates the expected
command traces and log messages in `tests/golden/`. Review that diff before committing it.

| In | Shown as |
|---|---|
| the traces | the test's temp directory as `<TMP>`; the process ID that ends a `renice` or `ionice` line as `<PID>` |
| the traces | a run of commands on the directories above the temp directory, whose number depends on where it lies, as one line ending in `-- <ABOVE-TMP>` |
| the log messages | each timestamp as `[TS]`, the temp directory as `<TMP>`, each number of seconds on the run summary line as `<S>` |

### ShellCheck

ShellCheck findings must not grow beyond `tests/shellcheck-baseline.txt`, and the scripts under
`ci/` must have none. The checks are skipped when `shellcheck` is not on PATH.

### Release metadata

`git tag --list 'v*' | .github/standard/bin/release-meta check`, the standard's tool, checks that
these agree:

- the `VERSION` file;
- the version sections and links in `CHANGELOG.md`;
- the release tags.

It prints `version=`, `latest=` and `state=` lines, or exits 1 with one line per problem.

- It reads the tags of the local clone, so run `git fetch --tags` first.
- The link references must form one block at the end of the changelog.
- With `--release vX.Y.Z` it also requires that release: `VERSION` is X.Y.Z, the tag is among the
  tags read, `[Unreleased]` is empty and the version's section has notes.
- `release-meta notes X.Y.Z` prints the body of that version's section.

The `VERSION=` line in `image-backup` is not among them: `sh .github/standard/bin/standard-check
--local` checks it against `VERSION`, through `VERSION_COPY` in `.github/standard.conf`.
`tests/interface.bats` holds the script to exactly one such line.

### How the script meets the stubs

- **PATH.** The script appends `/usr/local/sbin`, `/usr/local/bin`, `/usr/sbin` and `/sbin` only
  when PATH lacks them. So the stubs that the tests put first on PATH win on Linux too, and a test
  that runs the script or calls its functions fails if one does not.
- **Test variables.** These are for tests only; production never sets them:

  | Variable | Redirects or sets |
  |---|---|
  | `IB_LOGFILE` | the log |
  | `IB_RSYNC_LIST` | the rsync file list |
  | `IB_RUNDIR` | the run directory that holds the mount point |
  | `IB_BOOTSRC` | the boot source |
  | `IB_PROC_MOUNTS` | the mount table |
  | `IB_LOCKFILE` | the lock file |
  | `IB_TODAY` | the date that names and ages the weekly generations |
  | `IB_TTY` | each log line written to stdout, as on a terminal |
  | `IB_FREEZE_MAX` | the seconds after which the `--freeze-copy` watchdog thaws, 600 by default |

- **stdout.** Under bats stdout is no terminal, so a run writes no log line there unless a test
  sets `IB_TTY`.
- **What is stubbed.** `flock`, `renice` and `ionice` are stubbed like the disk tools. Text and
  file tools such as `awk`, `sed`, `mkdir`, `chmod` and `chgrp` stay real.

## The container suites

CI follows the repository standard (`.github/workflows/ci.yml`). It runs on every pull request and
every push to `main`, makes the checks that SECURITY.md, Automated checks, lists, and runs two
stages:

| Stage | Runs |
|---|---|
| test, `ci/test` | this suite, with the pinned bats and the ShellCheck version the baseline was made with |
| system, `ci/system` | the suites in `tests/container`, on the real disk tools of a Debian bookworm image, once on amd64 and once on arm64 |

The system stage builds the image from `ci/bookworm`, pinned by digest; Dependabot refreshes it
monthly. It runs on the real tools because stubs cannot show what they do.

The stage runs once on amd64 and once on GitHub's arm64 runner, the Pi's architecture. The arm64
job covers the arm64 disk tools and rsync, and an arm64 kernel's loop devices, ext4, vfat and
fsfreeze. It does not cover the Pi's own kernel or SD card. Each job builds the image for its
own architecture, and `ci/system` stops before any run if the image would run through emulation.

| Suite | Container | What it runs |
|---|---|---|
| `files.bats` | without privileges or loop devices | the real GPT tools on image files: the stubs' fixtures against what the tools print, the table reads, and the grow's table steps |
| `integration.bats` | privileged | the real loop, mount, freeze and check tools under the script's verification and `--freeze-copy` pass, as listed below |
| `wholerun.bats` | privileged, its own | one whole backup with `--freeze-copy`, from the tool check to the success line, as listed below |
| `nights.bats` | privileged, its own | nine nights on one image, with the date stepped through `IB_TODAY`, as listed below |

`integration.bats`:

- attaches loop devices at an offset of a test image, and mounts ext4 and vfat from them;
- freezes a filesystem with `fsfreeze`;
- runs the script's verification on them;
- runs its `--freeze-copy` pass, watchdog included, on a loop-mounted file image under a writer.

`wholerun.bats` replaces only the host check. It backs up a test image on a tmpfs target, with an
app's loop-mounted file image under a writer.

The nine nights of `nights.bats`:

1. the first weekly copy;
2. an incremental copy;
3. a real grow that keeps the disk ids;
4. the recycling of the weekly copy;
5. a backup into the recycled older image;
6. a run killed with SIGKILL during its root copy;
7. the night that releases what it left, checks the filesystem, compares file contents and
   succeeds;
8. a night on a backup disk with less free than the copy may take, which stops before the copy
   and leaves the image unchanged and without its marker;
9. the next night, with room again, an ordinary backup with no recovery.

Every night but the killed one and the one on the full disk must end with the success line and a
clean `e2fsck -fn`.

- Every run has no network and a read-only checkout. The privileged ones see the runner's device
  nodes, as any privileged container does.
- Each stage fails when a test is skipped.
- The container suites need root and Docker, so they run only in CI, never on a workstation.
  `bats tests/` does not enter `tests/container`, and outside the container their guard skips
  them.
- A check that compares real output with a file under `tests/fixtures/` prints a diff and a base64
  copy of the real output, from which that file is refreshed.

The release workflow (`.github/workflows/release.yml`) runs all of `ci.yml`, both system jobs
included, on the release commit before it builds the release; CONTRIBUTING.md, Releasing,
describes it.

## What the tests cannot show

The stubs prove the script's logic only. The container suites add real loop devices and the real disk
tools of Debian bookworm, which Raspberry Pi OS 12 is based on. They run on GitHub's runner, whose
kernel and processor differ from a Pi's. What depends on a Pi's own kernel, image and data still needs a run on a Pi.
