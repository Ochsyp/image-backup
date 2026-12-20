# Install, update and roll back

<!-- doc-check: runbook -->

How a host installs a release of image-backup, updates it and rolls it back, by hand, as root
through `sudo`. Install the newest published release. The examples install `v3.2.1` and update to
`v3.3.0`: put the version you install in their place, with its leading `v` where the example has
one.

| Task | Steps |
|---|---|
| A first install | [Install from a release](#install-from-a-release), steps 1 to 5 |
| A newer release | [Update](#update) |
| Back to an earlier release | [Roll back](#roll-back) |
| No more backups on this host | [Remove it](#remove-it) |

## What a release is

These steps install a published release, never `main`, so that root runs only code that was
reviewed and sealed. A release is:

- a GitHub release `vX.Y.Z` of this repository that the maintainer published and did not mark as
  a pre-release;
- from 3.2.1 on, sealed with the tag `seal/vX.Y.Z`, with the message `image-backup vX.Y.Z`, that
  [SECURITY.md, Sealed releases](../SECURITY.md#sealed-releases) describes. The seal, not the tag
  `vX.Y.Z`, carries the maintainer's signature, and these steps install such a release only once
  its seal verifies;
- up to 3.2.0, before the seal: the tag `vX.Y.Z` itself is annotated, with the message
  `image-backup vX.Y.Z`, and signed with the maintainer's release-signing SSH key, which also
  signs the seals.

A host keeps a release as a git checkout in `/opt/image-backup` and runs it through the symlink
`/usr/local/sbin/image-backup`. image-backup ships no updater.

## Install from a release

1. Install git and ssh-keygen: `sudo apt install git openssh-client`. You need git 2.34 or later
   and ssh-keygen from OpenSSH 8.2p1 or later (`git --version`, `ssh -V`), because the host checks
   the seal's SSH signature with `git verify-tag`.

2. Put the maintainer's release-signing public key into a root-owned allowed signers file.

   - It is the only SSH signing key of the GitHub account that owns this repository.
     `https://api.github.com/users/<owner>/ssh_signing_keys` lists it, where `<owner>` is the
     account in the repository's URL.
   - If that lists more than one key, stop and ask the maintainer.
   - Confirm the key's fingerprint by a channel other than GitHub:
     `echo 'ssh-ed25519 AAAA...' | ssh-keygen -lf -` must print the `SHA256:` fingerprint that the
     maintainer gives you.

   Then write the file, with that key in place of `ssh-ed25519 AAAA...`:

   ```bash
   sudo install -d -m 0755 /etc/image-backup &&
   echo 'maintainer namespaces="git" ssh-ed25519 AAAA...' | sudo tee /etc/image-backup/allowed_signers &&
   sudo chmod 0644 /etc/image-backup/allowed_signers
   ```

3. Clone the repository without checking anything out:

   ```bash
   sudo git clone --no-checkout https://github.com/Ochsyp/image-backup.git /opt/image-backup
   ```

4. Verify the release.

   First check that the repository's Releases page on GitHub lists `v3.2.1` as published and not
   marked as a pre-release. Never install a draft, a pre-release or a tag the page does not list.
   A tag in your clone does not prove that a release exists: when a tag is deleted on GitHub, your
   clone keeps it, and `git fetch --tags` does not tell you.

   Then verify its seal:

   ```bash
   cd /opt/image-backup &&
   sudo git -c gpg.ssh.allowedSignersFile=/etc/image-backup/allowed_signers verify-tag seal/v3.2.1 &&
   sudo git cat-file tag seal/v3.2.1 | sed -n 's/^tag //p' &&
   sudo git tag --list --format='%(contents:subject)' seal/v3.2.1 &&
   sudo git rev-parse 'seal/v3.2.1^{commit}' 'v3.2.1^{commit}' &&
   sudo git merge-base --is-ancestor v3.2.1 refs/remotes/origin/main && echo 'v3.2.1 is on main' &&
   sudo git show v3.2.1:VERSION
   ```

   Go on only if every check holds:

   | Command | Must show |
   |---|---|
   | `verify-tag` | exit 0 and `Good "git" signature for maintainer with ED25519 key SHA256:...` |
   | `git cat-file` | exactly `seal/v3.2.1`, the seal's own name |
   | `git tag --list` | exactly `image-backup v3.2.1`, which the signature covers |
   | `git rev-parse` | the same commit twice: the seal and the release name one commit |
   | `git merge-base` | `v3.2.1 is on main` |
   | `git show` | exactly `3.2.1` |

   - The words `for maintainer` show that the key is the one in the allowed signers file.
   - A signature by any other key prints `Good "git" signature with ...` without them, then
     `No principal matched.`, and exits 1.
   - A missing seal fails with `error: tag 'seal/v3.2.1' not found.`: the release is not sealed
     yet, so do not install it.
   - The `git merge-base` command names `refs/remotes/origin/main` in full, because git would read
     a tag named `origin/main` before the branch.

   **A release up to 3.2.0**: verify its own tag in place of a seal, here for `v3.2.0`:

   ```bash
   cd /opt/image-backup &&
   sudo git -c gpg.ssh.allowedSignersFile=/etc/image-backup/allowed_signers verify-tag v3.2.0 &&
   sudo git tag --list --format='%(contents:subject)' v3.2.0 &&
   sudo git merge-base --is-ancestor v3.2.0 refs/remotes/origin/main && echo 'v3.2.0 is on main'
   ```

   `verify-tag` must show `Good "git" signature for maintainer`, `git tag --list` exactly
   `image-backup v3.2.0`, and `git merge-base` `v3.2.0 is on main`.

5. Check the tag out, link the script and run it once:

   ```bash
   sudo git -C /opt/image-backup checkout --detach v3.2.1 &&
   sudo ln -s /opt/image-backup/image-backup /usr/local/sbin/image-backup &&
   /usr/local/sbin/image-backup --version
   ```

   The last command prints `image-backup 3.2.1`.

Then set up the nightly run: [the README, Use it](../README.md#use-it).

## Update

1. Read the release notes of every version in between first. A major version lists the steps a
   host needs under Migration.

2. Fetch the tags:

   ```bash
   sudo git -C /opt/image-backup fetch --tags origin
   ```

   A fetch that fails with `would clobber existing tag` means that a tag moved on GitHub, which a
   published release's tag and a seal must never do
   ([SECURITY.md, Release checks](../SECURITY.md#release-checks) and
   [Sealed releases](../SECURITY.md#sealed-releases)). Stop, do not install your copy of that tag,
   and ask the maintainer.

3. Verify the new release as in [step 4 of the install](#install-from-a-release), with `v3.3.0`.

4. Check it out while no backup runs, and check the result:

   ```bash
   sudo flock -n /run/image-backup.lock git -C /opt/image-backup checkout --detach v3.3.0 &&
   bash -n /usr/local/sbin/image-backup && /usr/local/sbin/image-backup -h > /dev/null &&
   /usr/local/sbin/image-backup --version
   ```

   - `flock -n` takes the lock that a backup holds for its whole run, so the checkout never swaps
     the script under a running backup. While a backup runs, it exits 1 and changes nothing; try
     again later.
   - `bash -n` checks the syntax.
   - `-h` runs the script as a smoke test without root, the lock or the log, as
     [the stable interface](logging.md#the-stable-interface) promises.
   - `--version` prints the new version, here `image-backup 3.3.0`.

5. After the next night, check that the log ends with `Backup finished successfully`. `-h` stops
   before the script looks for its tools or at the host, so only a real run shows that.

## Roll back

1. Pick the highest earlier version that the Releases page lists as published and not marked as
   a pre-release. Read the release notes of every version you roll back across: a major version
   lists under Migration what changed for hosts.
2. Verify it as in [step 4 of the install](#install-from-a-release).
3. Before the checkout, take every option out of root's crontab line (`sudo crontab -e`) that the
   older version does not know. It would end every night's run with exit 64 and no backup. The
   Added lists in `CHANGELOG.md`, and [docs/history.md](history.md) for older versions, say which
   version brought each option.
4. Check it out under the lock as an update does, and run the same checks:

   ```bash
   sudo flock -n /run/image-backup.lock git -C /opt/image-backup checkout --detach v3.2.0 &&
   bash -n /usr/local/sbin/image-backup && /usr/local/sbin/image-backup -h > /dev/null &&
   /usr/local/sbin/image-backup --version
   ```

5. After the next night, check that the log ends with `Backup finished successfully`.

## Remove it

From then on, the host has no backups.

1. Remove the image-backup line from root's crontab: `sudo crontab -e`.
2. Wait until no backup runs: `sudo flock /run/image-backup.lock true` returns once none does.
3. Remove the link, the checkout and the settings folder:

   ```bash
   sudo rm /usr/local/sbin/image-backup &&
   sudo rm -r /opt/image-backup /etc/image-backup
   ```

4. Remove the logs, if you do not want them: `sudo rm /var/log/image-backup.log*
   /var/log/image-backup.rsync.log*`, and the logrotate file you added for them.

Keep the image and its weekly generations on the backup disk: they are the last backups. Delete
them by hand once you no longer need them.
