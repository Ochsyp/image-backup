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

## Releases

- **The tag.** Each release is a GitHub release, published by the maintainer, of an annotated tag
  `vX.Y.Z` with the message `image-backup vX.Y.Z`. The tag is signed with the maintainer's
  passphrase-protected SSH key, the same for the releases of all their repositories. Its public
  key is the only SSH signing key of the GitHub account that owns this repository.
- **GitHub's check.** GitHub verifies a tag's signature against the signing keys of the account on
  which the tagger email is verified. That ties the tag to an account, not to the release key: a
  tag that another account with push access signs with its own key shows as verified too.
- **Signing.** `tools/release-tag` signs a tag only on the merge commit of a release pull request
  on `main`, after the release metadata there passes. Before it pushes the tag, it checks that the
  signature verifies for the principal `maintainer` in the maintainer's allowed signers file.
- **The release workflow** checks every pushed tag through the GitHub API before it creates a
  draft release. It accepts any tag that GitHub verifies, so it does not check which key signed it.
- **Immutable releases** are turned on before the first release. Once a release is published:
  - its tag cannot be moved, nor deleted while the release exists;
  - files attached to it cannot change;
  - its tag name can never be used again, even after the release is deleted.

  Its title, its notes and its pre-release mark can still be edited, and the release itself can be
  deleted.
- **Hosts** install only published releases that are not marked as pre-releases, never `main`
  ([docs/install.md](docs/install.md)). Before a host installs one, `git verify-tag` must verify
  its tag against the release key in the host's own allowed signers file. Only this check ties a
  release to the release key. A host takes that key from GitHub, where it is the account's only
  signing key, and confirms its fingerprint with the maintainer outside GitHub.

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

The script makes no network connection. Installing and updating fetch signed tags from this
repository over git, and the host checks each tag's signature ([docs/install.md](docs/install.md)).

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
