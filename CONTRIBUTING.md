# Contributing

image-backup has one maintainer. Hosts install only signed, published releases
([docs/install.md](docs/install.md)), so merged work reaches them only through a release.

<!-- standard:begin workflow -->
## Workflow

Every change reaches `main` through a pull request that the maintainer reviews and merges. This
holds for the maintainer too.

1. Branch from an up-to-date `main`: `fix/`, `feat/`, `docs/` or `chore/` plus a short slug.
2. Write commit messages and the pull request title as Conventional Commits (`feat:`, `fix:`,
   `docs:`, `chore:`, `ci:`, `test:`, `refactor:`).
3. Add a line under `## [Unreleased]` in `CHANGELOG.md`. Three kinds of pull request add none
   there:

   | Pull request | Where its change is listed |
   |---|---|
   | a release, `chore/release-X.Y.Z` | it moves the lines into the new version |
   | the fix of a draft release, `fix/release-X.Y.Z-<slug>` | its line goes into that version's section |
   | a Dependabot update | the next release pull request sums it up |

4. Run the checks in Checks below, and fix what they find.
5. Push the branch and open a pull request against `main`. Before every `gh pr create` and
   `gh pr edit`, run `.github/standard/bin/pr-text` on the title and the body. It refuses
   denylist terms and rule pack hits, and never prints them.

One pull request holds one change.

The maintainer works on this repository only on a machine with the maintainer's git
configuration, never in a hosted environment such as a codespace or a cloud workspace. Guard rails
below says what that configuration does, and what any other clone of this repository needs, such
as one made from a local path.

An outside contributor's pull request is reviewed in the browser and through CI. Hooks run from
the checked-out tree with the maintainer's credentials, even during a fetch, so:

- never check out a fork's pull request branch in a clone with the hooks on;
- clone a fork only with `git clone <fork URL>` or `gh repo clone <fork> <folder> --no-upstream`,
  into a scratch folder, and never add a remote for this repository there.
<!-- standard:end workflow -->

<!-- standard:begin guard-rails -->
## Guard rails

GitHub's ruleset on `main` blocks direct pushes, force pushes and its deletion, and the merge
of a pull request whose `all-passed` or `scan` check failed.

The hooks in `.githooks/` guard every commit and push. They refuse:

- **`pre-commit`**, and `pre-merge-commit` for a merge:
  - a commit while `main` or `master` is checked out;
  - a changed copy of the standard, or a staged file above `MAX_BLOB_KB`;
  - staged content, path names, author or committer that hold a denylist term or a rule pack hit.
- **`commit-msg`:** such a term or hit in the message.
- **`pre-push`:**
  - a push to `main` or `master`;
  - every tag push except a `v*` tag under `RELEASE_KIND=legacy`;
  - a branch or tag name with a term or hit;
  - a term or hit in what the pushed commits bring in, which covers rebase, cherry-pick and `am`
    too;
  - a line that the branch adds to `CHANGELOG.md` in a form CI would refuse. A branch without its
    line still goes through, and CI asks for it;
  - under `DOC_CHECK=fail`, a `doc-check` finding that the pushed branch brings;
  - what this repository's own `ci/pre-push` refuses, where there is one.

Two sources say what is private:

- **The denylists** hold names that must never be committed. They never leave the maintainer's
  machine.
- **The rule packs** in `.githooks/rules/` hold patterns: private addresses, local host names,
  MAC addresses, home paths and e-mail addresses. Disk and VM identifiers count where the config
  turns on their packs.

A refusal names the file, the line and the kind of finding, never the value.

The maintainer's git configuration turns the hooks on and loads the denylists for every clone of
this repository's GitHub URL. In any other clone of this repository, such as one made from a
local path, the hooks are off. Turn them on once, right after cloning:

```sh
git config core.hooksPath .githooks
```

Without the maintainer's configuration they may find no denylist; then they say so and run only
the rule packs. Never use `--no-verify`.
<!-- standard:end guard-rails -->

<!-- standard:begin standard -->
## The repository standard

Some files here are copies from repo-standard, the standard that these repositories share:

- the files that `.github/standard/MANIFEST` lists;
- each block between `standard:begin` and `standard:end` markers, such as this one.

Never edit them here. A change to them takes this way:

```mermaid
flowchart LR
  A["Change merged<br>in repo-standard"] --> B["Release vX.Y.Z<br>published"]
  B --> C["Sync: a pull request<br>from chore/standard-X.Y.Z"]
  C --> D["CI checks the copies<br>against the MANIFEST"]
  D --> E["Maintainer reviews<br>and merges"]
```

1. The change is merged in repo-standard, which publishes it in a release `vX.Y.Z`.
2. The maintainer makes a branch `chore/standard-X.Y.Z` from an up-to-date `main`. A sync writes
   that release's copies and blocks into it, for one pull request.
3. CI fails when a copy or block differs from the MANIFEST, or changes on a branch other than
   `chore/standard-*`.
4. The maintainer reviews and merges the pull request.

Some changes need a branch of their own kind:

| A pull request that | comes from |
|---|---|
| switches `VISIBILITY` or `SEAL`, or moves off `RELEASE_KIND=legacy` | a `chore/standard-*` branch, since it changes blocks or copies |
| loosens a check by rule 10 in `.github/standard/README.md`, such as a switch to `RELEASE_KIND=legacy` | a `chore/privacy-*` branch, in a pull request of its own |

`.github/standard/README.md`, Sync, gives the order of the steps when `VISIBILITY` switches.
<!-- standard:end standard -->

## Checks

Run these from the repository root, in Git Bash on Windows or on Linux, before every push:

| Check | Passes when |
|---|---|
| `bats tests/` | every test passes and none is skipped |
| `git tag --list 'v*' \| tools/release-meta check` | it exits 0 |
| `sh .github/standard/bin/standard-check --local` | it reports nothing |
| `sh .githooks/privacy-scan --tracked` | it reports nothing |
| `.github/standard/bin/doc-check` | it reports nothing |

- **ShellCheck** must be on PATH, or `tests/lint.bats` skips its checks. Findings may not grow
  beyond `tests/shellcheck-baseline.txt`, and the scripts under `tools/` and `ci/` may have none.
- **Golden files.** Regenerate one only with `UPDATE_GOLDEN=1`, and review its diff.
- [docs/testing.md](docs/testing.md) describes the suites.

CI runs on every pull request and every push to `main` (`ci.yml`). SECURITY.md, Automated checks,
says what it checks.

- Its test stage `ci/test` runs `bats tests/` with the pinned bats and ShellCheck.
- Its system stage `ci/system` runs `tests/container` on Debian bookworm's real disk tools, on
  amd64 and on arm64, the Pi's architecture. It needs root and Docker, so it runs only in CI.
- Both fail on any skipped test.
- The release workflow runs only the test stage. The system stage runs on every pull request and
  every push to `main` through `ci.yml`.

## Test data

The tests use synthetic values only, never a real machine's:

- disk and partition ids, filesystem UUIDs and FAT serials from the `5ca1ab1e` range, for example
  `5ca1ab1e-0000-4000-8000-000000000001`, and `5ca1-ab1e` for a FAT serial;
- the documentation addresses `192.0.2.x`;
- names starting with `example-`, and the domain `*.invalid`;
- neutral paths such as `/mnt/backup`.

Values that look private are built from fragments at run time. The privacy rule packs `base` and
`disk` run on every commit and push (`.github/standard.conf`).

## Releasing

A release is a GitHub release, published by the maintainer, of the annotated tag `vX.Y.Z` on the
merge commit of a release pull request. The tag has the message `image-backup vX.Y.Z` and is
signed with the maintainer's release-signing SSH key.

Pushing the tag runs `.github/workflows/release.yml`. It checks the tag, runs the tests at it and
creates a draft release whose notes are the version's changelog section. The maintainer publishes
the draft.

### One-time setup

1. **The key.** The maintainer signs the releases of all their repositories with one SSH key: an
   ed25519 key protected by a passphrase and used only for signing.
   - It is the only SSH signing key of the GitHub account that owns this repository (Settings,
     SSH and GPG keys, key type Signing Key). So GitHub verifies the tags.
   - Hosts take the key from there without a choice to make. They confirm its fingerprint with
     the maintainer outside GitHub ([docs/install.md](docs/install.md)).
2. **The clone you release from.** Have git sign with the key through an ssh-agent. Have it check
   signatures against an allowed signers file that lists only this key, for the principal
   `maintainer` that the hosts' files use. With the key at `~/.ssh/release_signing`:

   ```text
   printf 'maintainer namespaces="git" %s\n' \
     "$(cut -d ' ' -f 1,2 ~/.ssh/release_signing.pub)" > ~/.ssh/release_allowed_signers
   git config --local gpg.format ssh
   git config --local user.signingkey "$HOME/.ssh/release_signing.pub"
   git config --local gpg.ssh.allowedSignersFile "$HOME/.ssh/release_allowed_signers"
   git config --local gpg.ssh.program ssh-keygen
   ```

   - `tools/release-tag` reads `gpg.format`, `user.signingkey` and `gpg.ssh.allowedSignersFile`
     from the clone's own configuration only, never from the global one. It accepts only a
     signature that verifies for `maintainer`.
   - `user.signingkey` names the public key, so git signs through the agent that each release
     starts (step 3 of Each release).
   - The last line makes git run the `ssh-keygen` on `PATH`, the one that comes with that agent,
     even where the global configuration names another one.
   - The tagger email, git's `user.email` in that clone, must be verified on the GitHub account
     that holds the signing key, or be that account's GitHub-provided noreply address. Otherwise
     GitHub does not verify the tag, and the release workflow stops.
3. **Immutable releases.** Turn them on under Settings, General, Releases before the first
   release.

### Each release

1. **The release pull request**, on the branch `chore/release-X.Y.Z`:
   - it sets `VERSION="X.Y.Z"` in `image-backup`;
   - it moves every `[Unreleased]` entry under a new `## [X.Y.Z] - YYYY-MM-DD` section, and
     updates the link references;
   - for a major version, it lists the steps a host needs under `### Migration` in that section.

   The section becomes the release notes. `tools/release-meta` refuses one that holds only
   headings, and any text but link references after the first link reference.
2. **Merge it.** Right before merging, bring its branch up to date with `main`, fetch the tags and
   run this on it:

   ```text
   { git tag --list 'v*'; echo vX.Y.Z; } | tools/release-meta check --release vX.Y.Z
   ```

   The check fails while `[Unreleased]` holds an entry, such as one that `main` gained since the
   branch started. Then merge it with Squash and merge, so that one commit on `main` sets
   `VERSION` and holds the section and the links. `tools/release-tag` runs the same check at that
   commit, which cannot change.
3. **Sign and push the tag.** In a terminal in the clone set up above, load the key into an agent,
   run `tools/release-tag vX.Y.Z`, then stop the agent:

   ```text
   eval "$(ssh-agent -s)"
   ssh-add ~/.ssh/release_signing
   tools/release-tag vX.Y.Z
   ssh-agent -k
   ```

   `tools/release-tag` must run in a terminal, and its answers cannot be piped. It:
   - fetches from origin, finds the commit that set `VERSION` and checks it;
   - shows the commits the release adds, and asks before it signs the tag;
   - verifies the signature, and asks before it pushes the tag.

   It refuses while a local release tag of any version is missing on origin: push that tag, or
   delete it with `git tag -d` if it is left over. When the push fails, it deletes the local tag,
   so it can simply be run again.
4. **The draft.** The release workflow verifies the tag, runs the tests at it and creates the draft
   release. Review the draft under Releases, then publish it.
5. **The audit.** Publishing starts the workflow's audit, which must pass. If it fails on an API
   error (`cannot read ...`), a `gpgverify_` reason or a release that is not immutable yet,
   re-run the audit job. If it fails again, mark the release as a pre-release and supersede it
   with a patch release.

### Rules

- **Never type a new tag name into GitHub's release form.** Publishing that release creates an
  unsigned lightweight tag, which immutability then locks, and the tag name can never be used
  again.
- **Never delete a published release, and never move or delete its tag.** A bad release is marked
  as a pre-release and superseded by a patch release.
- **A cause outside the release commit.** A release that is not published yet is signed again
  when it fails for a cause outside its commit:
  - a signing key or tagger email that GitHub does not verify;
  - a tag that `tools/release-tag` did not make.

  Fix the cause, delete the draft release if there is one, and delete the tag with
  `git push origin :refs/tags/vX.Y.Z` and `git tag -d vX.Y.Z`. Then run `tools/release-tag`
  again. On a host that fetched the old tag, the next fetch fails with `would clobber existing tag`
  until the host's copy is deleted ([docs/install.md, Update](docs/install.md#update)).
- **A run that failed only** on an API error, a `gpgverify_` reason or a runner fault needs just a
  re-run of its failed jobs.
- **A failure in the release commit itself,** such as a failing test or a changelog that
  `tools/release-meta` refuses, cannot be fixed by signing again. `tools/release-tag` always picks
  the commit that set `VERSION`. So:
  1. delete the draft release and the tag as above, if they exist;
  2. merge the fix;
  3. release the next patch version, in a release pull request that renames the untagged section
     to that version and fixes the changelog.

### One-time rehearsal

Once this workflow is on `main`, run it once by hand: Actions, release, Run workflow. Its
rehearsal job:

1. checks that `gh release create --verify-tag` refuses a tag that does not exist;
2. creates a draft release named `rehearsal-RUN_ID` for `main` without a tag;
3. checks that the release list the draft job reads shows it;
4. reads it back and deletes it.

Check afterwards that the repository holds no release and no tag of that name.
