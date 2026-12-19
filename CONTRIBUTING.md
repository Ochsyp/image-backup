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
| `git tag --list 'v*' \| .github/standard/bin/release-meta check` | it exits 0 |
| `sh .github/standard/bin/standard-check --local` | it reports nothing |
| `sh .githooks/privacy-scan --tracked` | it reports nothing |
| `.github/standard/bin/doc-check` | it reports nothing |

- **ShellCheck** must be on PATH, or `tests/lint.bats` skips its checks. Findings may not grow
  beyond `tests/shellcheck-baseline.txt`, and the scripts under `ci/` may have none.
- **Golden files.** Regenerate one only with `UPDATE_GOLDEN=1`, and review its diff.
- [docs/testing.md](docs/testing.md) describes the suites.

CI runs on every pull request and every push to `main` (`ci.yml`). SECURITY.md, Automated checks,
says what it checks.

- Its test stage `ci/test` runs `bats tests/` with the pinned bats and ShellCheck.
- Its system stage `ci/system` runs `tests/container` on Debian bookworm's real disk tools, on
  amd64 and on arm64, the Pi's architecture. It needs root and Docker, so it runs only in CI.
- Both fail on any skipped test.
- The release workflow runs all of `ci.yml` on the release commit before it builds the release.

## Test data

The tests use synthetic values only, never a real machine's:

- disk and partition ids, filesystem UUIDs and FAT serials from the `5ca1ab1e` range, for example
  `5ca1ab1e-0000-4000-8000-000000000001`, and `5ca1-ab1e` for a FAT serial;
- the documentation addresses `192.0.2.x`;
- names starting with `example-`, and the domain `*.invalid`;
- neutral paths such as `/mnt/backup`.

Values that look private are built from fragments at run time. The privacy rule packs `base` and
`disk` run on every commit and push (`.github/standard.conf`).

<!-- standard:begin releasing -->
## Releasing

GitHub Actions builds each release, and only the maintainer publishes it, in the browser, then
seals it. `SECURITY.md`, Sealed releases, says what the seal is for.

```mermaid
flowchart TD
  A["Pull request chore/release-X.Y.Z<br>with release-prepare's changes"] --> B["Maintainer reviews<br>and squash-merges it"]
  B --> C["release workflow: checks, build,<br>draft release vX.Y.Z"]
  C --> D{"Is the draft right?"}
  D -->|no| E["Fix pull request<br>fix/release-X.Y.Z-slug, rerun"]
  E --> C
  D -->|yes| F["Maintainer publishes it;<br>GitHub creates the tag"]
  F --> G["verify job checks<br>the published release"]
  G --> H["Maintainer seals it:<br>tag seal/vX.Y.Z"]
```

1. On a branch `chore/release-X.Y.Z` from an up-to-date `main`, run
   `.github/standard/bin/release-prepare X.Y.Z`. It writes `VERSION`, the `VERSION_COPY` files
   and the `CHANGELOG.md` section with its links. It prints the pull request's body, which names
   the dependency updates since the last release. Commit, push and open the pull request with
   that body. CI checks the version, the date and the links.

   For a zip, tar or stack release, the dry run of the `release` workflow builds it twice and
   compares the builds. It runs on every pull request that touches the release files:
   `VERSION`, `.gitattributes`, the config, the `release` and `image` workflows,
   `.github/standard/bin/release-*`, the `lib.bash` and `conf` they use, or `ci/release-*`.
2. The maintainer reviews and squash-merges it. The push to `main` that changes `VERSION` runs
   the `release` workflow on that commit:
   - the checks of `ci`;
   - the build;
   - an attestation, in a public repository;
   - a draft release `vX.Y.Z` of that commit.
3. The maintainer checks the draft: notes, assets, target commit, image digest. For a zip, tar or
   stack release, `gh release download` puts the draft's assets into a folder `DIR`. Then
   `.github/standard/bin/release-build --compare DIR`, run at the target commit, compares them
   with a local build, file by file. Then the maintainer clicks **Publish release**, and GitHub
   creates the tag and the immutable release. The `verify` job then checks the published release,
   and the maintainer looks for it to pass.
4. Then the maintainer seals the release with the seal tool, from its install folder. The tool
   comes from a published release of repo-standard, never from a clone:
   - On Linux, in a terminal of the desktop session, run
     `./release-seal check --repo OWNER/NAME --version X.Y.Z`. Read what it prints: each check
     the tool ran, the release's commit and pull request, and the commits since the last seal.
     Then run the same line with `seal` in place of `check`, and type the passphrase of the
     offline signing key into the tool's passphrase prompt.
   - On Windows, double-click this repository's seal shortcut and check the same in the dialog.
     Click **Seal** and type the passphrase there.

   The tool pushes the annotated, SSH-signed tag `seal/vX.Y.Z` on the release's commit, from a
   mirror of its own; `pre-push` refuses `refs/tags/seal/*` from every clone.
5. To fix a draft, merge a pull request from `fix/release-X.Y.Z-<slug>`; its `CHANGELOG.md` line
   goes into `## [X.Y.Z]`. Then run the `release` workflow on `main` (Actions, release, Run
   workflow). Merge nothing else until the draft is published: CI says so on every pull request
   while a release waits.
6. Never delete a published release, and never move or delete a seal: a host stops on a seal
   that moved.
   - A tag ruleset enforces it: target tags, `refs/tags/seal/*`, the rules deletion and update,
     no bypass. It leaves creating a seal open. The maintainer sets it once, when the repository
     starts to seal.
   - To stop a release before its seal, leave it unsealed and tick **Set as a pre-release**, so
     the maintainer's regular audit stops asking for its seal. Then ship X.Y.Z+1.
   - To stop a sealed release, use the hold that the Release contract names, and ship X.Y.Z+1.
   - For a container image, the pre-release tick also moves `latest` back.

No one creates a release tag or a seal by hand, and no script or automation publishes a release,
or edits or deletes a published one.
<!-- standard:end releasing -->

## Release contract

- **What a release is.** The GitHub release `vX.Y.Z` of the commit on `main` that set `VERSION`.
  Its assets are the standard's archive `image-backup-X.Y.Z.tar.gz` and `SHA256SUMS`.
  - The archive holds the script, `VERSION`, `LICENSE`, README, CHANGELOG, SECURITY and `docs/`,
    under the folder `image-backup-X.Y.Z/`, plus the standard's release manifest
    `image-backup-release.json`.
  - The files that `.gitattributes` marks `export-ignore` stay out: the tests, `ci/`, `.github/`,
    `.githooks/`, `CONTRIBUTING.md`, `docs/writing.md` and the dotfiles.
  - The archive is attested in this public repository.
- **Where it is installed.** A host installs a release as a git checkout of its tag in
  `/opt/image-backup`, never `main`, and cron runs the script through the link
  `/usr/local/sbin/image-backup` ([docs/install.md](docs/install.md)). The archive is for reading
  and for other installs; a host does not need it.
- **What a host checks.** From 3.2.1 on, the seal `seal/vX.Y.Z`, as `SECURITY.md`, Sealed
  releases, lists. It checks out `vX.Y.Z` only after the seal passes, while no backup holds
  `/run/image-backup.lock`, and then runs `bash -n`, `-h` and `--version`. Releases up to 3.2.0
  have no seal: their annotated tag `vX.Y.Z` is signed with the same key instead, and a host checks
  that tag with `git verify-tag`.
- **The hold.** A release that a host must not install stays unsealed.
  - A sealed one is held on the host: a host that installs by hand leaves it out.
  - A host whose updater installs image-backup lists it in that updater's skip list, or holds the
    updater until a later sealed release replaces it.
  - Then X.Y.Z+1 ships.
