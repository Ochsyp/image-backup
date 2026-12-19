# Security

image-backup has one maintainer. It runs as root on a Raspberry Pi and writes raw disk images
of the whole system.

<!-- standard:begin reporting -->
## Reporting a vulnerability

Report a vulnerability through GitHub's private vulnerability reporting: the **Security** tab,
then **Report a vulnerability**. Do not open a public issue.
<!-- standard:end reporting -->

## Trust model

- The script runs as root and writes raw disk images. Review every change to it before it is
  released.
- It reads no secrets, but the images it writes contain the whole system, keys and databases
  included. Store them on trusted storage, and never commit or upload them; `.gitignore` blocks
  `*.img`.

<!-- standard:begin sealed-releases -->
## Sealed releases

The maintainer seals each release of this repository, and the maintainer's own hosts install a
release only when it is sealed. Anyone else downloads and installs a release without a seal: the
seal guards the maintainer's hosts and is no condition for using the software.

A seal is an annotated tag `seal/vX.Y.Z` on the commit of the published release `vX.Y.Z`. Its
message is `<repository> vX.Y.Z`, and it is signed with the maintainer's offline SSH key.

The maintainer seals after the publish, with a seal tool that first checks the release:

- it is published and immutable, neither a draft nor a pre-release;
- GitHub Actions drafted it;
- its commit is on `main`, and its `verify` run is green;
- `SEAL=yes` is set once in `.github/standard.conf` at that commit. The tool refuses a release
  made before the repository set `SEAL=yes`.

Each of the maintainer's hosts checks the seal with `git verify-tag` against its own root-owned
list of allowed signers. It also checks:

- the seal's message;
- that the seal and `vX.Y.Z` name the same commit, and that this commit is on `main`;
- that no tag it has seen has moved;
- that the version is newer.

It needs no GitHub token for any of these checks and calls no API.

A host that runs a release pinned in its own files may instead have the seal verified on the
reviewed change that moves the pin, before the pin moves. The Release contract in
`CONTRIBUTING.md` then says how.

How the seal protects the hosts:

- A stolen GitHub token or session can publish a release but cannot seal it, so none of the
  maintainer's hosts installs that release.
- A seal never moves and is never deleted. A tag ruleset on GitHub refuses to delete or move any
  `seal/*` tag, for every login, and the maintainer's regular audit checks that it is in place.
- A release that the maintainer's hosts must not install stays unsealed, or is held on them as
  the Release contract in `CONTRIBUTING.md` says.
<!-- standard:end sealed-releases -->

## Release checks

- **The release tag.** GitHub creates `vX.Y.Z` when the maintainer publishes the draft that the
  release workflow made. The maintainer's signature is the seal `seal/vX.Y.Z`, not the release tag.
- **Immutable releases** are on. Once a release is published, its tag cannot be moved, nor deleted
  while the release exists, and its assets cannot change.
- **Releases up to 3.2.0** came before the seal. Each is the annotated tag `vX.Y.Z` with the
  message `image-backup vX.Y.Z`, signed with the same key that signs the seals; a host checks it
  with `git verify-tag` ([docs/install.md](docs/install.md)).
- **The key.** A host takes the key from GitHub, where it is the account's only signing key, and
  confirms its fingerprint with the maintainer outside GitHub.

## What the run protects

The image holds the whole system, keys, passwords and secrets files included. The run keeps it
root-only and checks it read-only. Where the image is stored, and who can reach that disk, is up
to the host.

- **Root-only image.** The run keeps the image and the generations it makes readable by root only,
  where the filesystem keeps Unix owners and modes. It stops when the image's owner and mode do
  not stay set.
- **Root-only folders.** It refuses a directory for them that anyone but root can change, or
  replace through a directory above it
  ([Where the image lives](docs/image.md#where-the-image-lives)). Keeping that directory from the
  host's other services is up to the host.
- **The mount point.** The image is mounted at `/run/image-backup/mnt`. Before anything mounts,
  each run makes `/run/image-backup` a directory that root owns with mode `0700`, so no other user
  reaches the mounted files. It exits 75 when that path is a symlink or cannot be made so. The
  lock file, `/run/image-backup.lock`, lies outside that directory.
- **Inert while mounted.** Both partitions are mounted `nosuid,nodev,noexec`, so the setuid
  programs and device nodes in the image stay inert while it is mounted. The verification mounts
  them read-only as well.
- **umask 077.** Every file and directory that the run creates without a mode of its own is root's
  alone:
  - the `.partial` that `-i` builds the image in, which the run also sets to root:root `0600`
    itself;
  - the generations and their `.tmp` files, and the mount point;
  - the rsync file list and the lock file, when the run creates them.

  The mount points it creates inside the image get the modes a host gives them instead: `0755`,
  and `1777` for `tmp`. A log file that the run creates gets mode `0640` and group `adm`
  ([Owner, mode and rotation](docs/logging.md#owner-mode-and-rotation)).
- **The rsync file list**, `/var/log/image-backup.rsync.log`, names every path that the root pass
  changes. So it is root's alone: each backup sets it to mode `0600` before the copy, an existing
  one included.

## Network

The script makes no network connection. Installing and updating fetch the release and seal tags
from this repository over git, and the host checks the signature before it installs
([docs/install.md](docs/install.md)).

## Data that stays private

Images, logs and the host's ids never reach the repository, a log of CI or a release:

- `.gitignore` blocks `*.img`;
- the tests use synthetic values only
  ([CONTRIBUTING.md, Test data](https://github.com/Ochsyp/image-backup/blob/main/CONTRIBUTING.md#test-data));
- the hooks and the secret scan refuse private values.

Never paste logs that contain host details or credentials into issues, pull requests or commits.

<!-- standard:begin automated-checks -->
## Automated checks

- **Secret scan.** The `secret-scan` workflow runs gitleaks and this repository's rule packs over
  the commits of each pull request and each push to `main`. It scans the whole history every
  Monday and when run by hand.
  - Gitleaks (MIT) is pinned by version and SHA-256, and always runs with its default rules.
  - Positive controls run first, so a scanner that finds nothing fails.
  - Findings are redacted.
  - GitHub's secret scanning and push protection are on as well.
  - GitHub turns the Monday run off after 60 days without activity in this repository; the
    maintainer's audit, below, reports it.
- **Hooks.** The hooks in `.githooks/` check every commit and push on the maintainer's machine.
  They check content, path names, messages, ref names and identities against the rule packs and
  a denylist that never leaves that machine.
- **Audit.** The maintainer regularly audits every repository of the standard on GitHub, and
  checks what reached it, pull request texts and release notes included.
- **CI and releases.** The `ci` workflow runs the tests and checks the standard's copies, the
  privacy rules over the tree, the version, the changelog and the pull request. Unless
  `.github/standard.conf` sets `RELEASE_KIND=legacy`, the `release` workflow builds, attests and
  drafts each release, and verifies it once it is published.
- **Dependencies.** Dependabot watches the ecosystems in `.github/dependabot.yml`, with security
  updates on.

If a secret is ever committed, rotate it first, then remove it from the history.
<!-- standard:end automated-checks -->
