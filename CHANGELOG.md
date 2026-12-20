# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Each version is a published GitHub
release `vX.Y.Z`, sealed from 3.2.1 on; `CONTRIBUTING.md` describes how one is made.

Versions before 3.2.0 were not released publicly: [docs/history.md](docs/history.md) lists them.

## [Unreleased]

### Changed

- README, CONTRIBUTING, SECURITY and the pages under `docs/` say each fact in one place, and the
  others link to it. The install steps, not every host, are what take only signed releases, as
  `SECURITY.md`, Sealed releases, says.

### Fixed

- `docs/image.md` says that `[FSTRIM]` and `trimmed_mb` count what the trim discarded, not what
  the backup disk got back, as `docs/logging.md` already did.

## [3.2.2] - 2026-12-20

### Changed

- The tests hold `image-backup` to no ShellCheck findings, as they already held `ci/`. The stale
  baseline that allowed two kinds of finding, `tests/shellcheck-baseline.txt`, is removed.

### Fixed

- A backup disk too full for the copy now stops the run with an `ERROR` and exit 1, before the copy
  and before any grow. The copy used to run out of room part-way through (`docs/image.md`, Room
  on the backup disk).
- `docs/image.md` no longer says that a copy that stops midway leaves every file whole. rsync
  writes in place, so it can leave the files it was writing half written.
- `docs/testing.md` names `standard-check` (`VERSION_COPY`), not `release-meta`, as the check of
  the script's `VERSION=` line.

## [3.2.1] - 2026-12-19

### Added

- CI's system stage also runs on GitHub's arm64 runner, the Pi's architecture: all four container
  suites on Debian bookworm arm64, on every pull request. `ci/system` builds the image for the
  runner's own architecture and stops if it would run through emulation.

### Changed

- Releases follow the standard's flow: GitHub Actions builds and drafts them, and the maintainer
  publishes and seals each with `seal/vX.Y.Z`, which hosts verify from 3.2.1 on
  ([docs/install.md](docs/install.md), `CONTRIBUTING.md`, Release contract).

### Removed

- `tools/release-tag`, `tools/release-gate` and `tools/release-meta`, with their tests. The
  standard's release workflow and tools do their work.

## [3.2.0] - 2026-12-17

The first public release, under the MIT licence. The script works as in 3.1.0; the documents are
new.

### Added

- `LICENSE`: the MIT licence.
- Pages under `docs/` for install, update, roll back and removal, the image and its weekly copies,
  the checks, `--freeze-copy`, the log and exit status, and the tests.
- A restore from the backup disk alone, for a host that no longer runs.
- CI's system stage runs seven nights on one image on Debian bookworm's real disk tools, from the
  first weekly copy to a killed run and its recovery.

### Changed

- The README, CONTRIBUTING and SECURITY are shorter and plainer, with tables, lists and diagrams.
- Repository standard 2.2.2, for a public repository.

[Unreleased]: https://github.com/Ochsyp/image-backup/compare/v3.2.2...HEAD
[3.2.2]: https://github.com/Ochsyp/image-backup/compare/v3.2.1...v3.2.2
[3.2.1]: https://github.com/Ochsyp/image-backup/compare/v3.2.0...v3.2.1
[3.2.0]: https://github.com/Ochsyp/image-backup/releases/tag/v3.2.0
