#!/usr/bin/env bats
# -------------------------------------------------------
# release-gate tests
#
# Runs tools/release-gate tag and published in a throwaway clone whose origin/main holds the
# release commit, against a gh stub that answers from JSON fixtures written below in the shape
# of GitHub's REST responses, and holds it to its output lines, one stderr line per problem,
# its warnings and its exit status.
# -------------------------------------------------------

load helpers

RELEASE_GATE="$REPO_DIR/tools/release-gate"
# The tag object id of the fixtures, and an object id that the clone does not hold.
TAG_OBJECT_ID=1111111111111111111111111111111111111111
UNKNOWN_ID=2222222222222222222222222222222222222222

# One clone for the whole file, which the tests only read: two commits on main, the second
# the release commit, with origin/main naming it, and a commit on a branch that origin/main
# does not hold. git reads no user or system configuration and no repository from the
# environment.
setup_file() {
    clear_git_repo_env
    export GIT_CONFIG_GLOBAL="$BATS_FILE_TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1
    export CLONE="$BATS_FILE_TMPDIR/clone"
    printf '[user]\n\tname = Maintainer\n\temail = maintainer@example.com\n' > "$GIT_CONFIG_GLOBAL"
    git init -q -b main "$CLONE"
    git -C "$CLONE" commit -q --allow-empty -m "chore: start"
    git -C "$CLONE" commit -q --allow-empty -m "chore: release v1.0.0 (#1)"
    git -C "$CLONE" update-ref refs/remotes/origin/main main
    git -C "$CLONE" switch -q -c side
    git -C "$CLONE" commit -q --allow-empty -m "feat: never merged"
    RELEASE_COMMIT="$(git -C "$CLONE" rev-parse main)"
    SIDE_COMMIT="$(git -C "$CLONE" rev-parse side)"
    export RELEASE_COMMIT SIDE_COMMIT
}

# A fresh gh stub and fixtures for each test, describing a signed annotated tag v1.0.0 on the
# release commit and its immutable published release. A test changes the fields below and
# calls write_fixtures again. GITHUB_ACTIONS and GITHUB_SHA are cleared because CI sets both
# for every step.
setup() {
    stub_init
    stub_gh
    export GH_FIXTURES="$BATS_TEST_TMPDIR/github"
    export GITHUB_REPOSITORY=example/image-backup
    unset GITHUB_ACTIONS GITHUB_SHA
    REF_TYPE=tag
    REF_SHA="$TAG_OBJECT_ID"
    TAG_NAME=v1.0.0
    TAG_TARGET_TYPE=commit
    TAG_TARGET="$RELEASE_COMMIT"
    TAG_MESSAGE='image-backup v1.0.0\n'
    VERIFIED=true
    REASON=valid
    RELEASE_TAG=v1.0.0
    DRAFT=false
    PRERELEASE=false
    IMMUTABLE=true
    write_fixtures
    cd "$CLONE"
}

teardown() {
    assert_no_stub_errors
}

# Write a gh stub that answers "gh api ENDPOINT --jq FIELDS" as gh does, from the fixture
# GH_FIXTURES/ENDPOINT.json: the value of each comma-separated path on a line of its own, a
# string as it is, true or false, and null or a missing key as an empty line. Without a
# fixture it answers as gh does on a 404: the error body on stdout, "gh: Not Found (HTTP 404)"
# on stderr and exit 1. Any other call is a stub error.
stub_gh() {
    mkdispatch gh <<'EOF'
    'api '*' --jq '*)
        if [[ $# -ne 4 || "$3" != --jq ]]; then
            stub_error "unexpected arguments: $*"
            exit 99
        fi
        fixture="${GH_FIXTURES:?}/$2.json"
        if [[ ! -f "$fixture" ]]; then
            echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest","status":"404"}'
            echo 'gh: Not Found (HTTP 404)' >&2
            exit 1
        fi
        perl -MJSON::PP -e '
            my $doc = JSON::PP->new->decode(do { local $/; <STDIN> });
            for my $path (split /\s*,\s*/, $ARGV[0]) {
                $path =~ /\A(?:\.\w+)+\z/ or die "unsupported path $path\n";
                my $value = $doc;
                for my $key (split /\./, substr($path, 1)) {
                    $value = ref $value eq "HASH" ? $value->{$key} : undef;
                }
                if (!defined $value) { print "\n" }
                elsif (JSON::PP::is_bool($value)) { print $value ? "true\n" : "false\n" }
                elsif (ref $value) { print JSON::PP->new->canonical->encode($value), "\n" }
                else { print "$value\n" }
            }' "$4" < "$fixture" || { stub_error "cannot answer --jq $4 from $fixture"; exit 99; }
        ;;
EOF
}

# Write the answer to GET PATH, given less its .json, from stdin into GH_FIXTURES.
write_fixture() {
    mkdir -p "$GH_FIXTURES/${1%/*}"
    cat > "$GH_FIXTURES/$1.json"
}

# Write the answers for refs/tags/v1.0.0, its tag object and its published release from the
# fields setup sets, in the shape of GitHub's REST responses. An empty IMMUTABLE leaves the
# key out, as the API may.
write_fixtures() {
    local repo="$GITHUB_REPOSITORY" api="https://api.github.com/repos/$GITHUB_REPOSITORY"
    local immutable=""
    [[ -n "$IMMUTABLE" ]] && immutable="\"immutable\": $IMMUTABLE,"
    write_fixture "repos/$repo/git/ref/tags/v1.0.0" <<EOF
{
  "ref": "refs/tags/v1.0.0",
  "node_id": "REF_kwDOAAAAAa9yZWZzL3RhZ3MvdjEuMC4w",
  "url": "$api/git/refs/tags/v1.0.0",
  "object": {
    "sha": "$REF_SHA",
    "type": "$REF_TYPE",
    "url": "$api/git/tags/$REF_SHA"
  }
}
EOF
    write_fixture "repos/$repo/git/tags/$TAG_OBJECT_ID" <<EOF
{
  "node_id": "TA_kwDOAAAAAdoAKDExMTExMTExMTExMTExMTExMTEx",
  "sha": "$TAG_OBJECT_ID",
  "url": "$api/git/tags/$TAG_OBJECT_ID",
  "tagger": {
    "name": "Maintainer",
    "email": "maintainer@example.com",
    "date": "2000-01-01T00:00:00Z"
  },
  "object": {
    "sha": "$TAG_TARGET",
    "type": "$TAG_TARGET_TYPE",
    "url": "$api/git/commits/$TAG_TARGET"
  },
  "tag": "$TAG_NAME",
  "message": "$TAG_MESSAGE",
  "verification": {
    "verified": $VERIFIED,
    "reason": "$REASON",
    "signature": "-----BEGIN SSH SIGNATURE-----\nU1NIU0lHAAAAAQ==\n-----END SSH SIGNATURE-----\n",
    "payload": "object $TAG_TARGET\ntype $TAG_TARGET_TYPE\ntag $TAG_NAME\ntagger Maintainer <maintainer@example.com> 946684800 +0000\n\nimage-backup v1.0.0\n",
    "verified_at": "2000-01-01T00:00:00Z"
  }
}
EOF
    write_fixture "repos/$repo/releases/tags/v1.0.0" <<EOF
{
  "url": "$api/releases/1",
  "html_url": "https://github.com/$repo/releases/tag/v1.0.0",
  "id": 1,
  "node_id": "RE_kwDOAAAAAc4AAAAB",
  "tag_name": "$RELEASE_TAG",
  "target_commitish": "main",
  "name": "v1.0.0",
  "body": "### Added\n\n- The first release.",
  "draft": $DRAFT,
  "prerelease": $PRERELEASE,
  $immutable
  "created_at": "2000-01-01T00:00:00Z",
  "published_at": "2000-01-01T00:00:00Z",
  "author": {
    "login": "maintainer",
    "id": 1,
    "type": "User"
  },
  "assets": []
}
EOF
}

# Run release-gate with the arguments through bats `run --separate-stderr`, with the gh stub
# first on PATH and an empty stub log, so gh_calls lists this run's calls only.
run_gate() {
    : > "$STUB_LOG"
    run --separate-stderr _exec_gate "$@"
}

# Execute release-gate with $STUB_BIN prepended to PATH for this command only.
_exec_gate() {
    PATH="$STUB_BIN:$PATH" "$RELEASE_GATE" "$@"
}

# Print the endpoint of each gh api call in the stub log, one per line.
gh_calls() {
    local line
    while IFS= read -r line; do
        [[ "$line" == 'gh api '* ]] || continue
        line="${line#gh api }"
        printf '%s\n' "${line%% *}"
    done < "$STUB_LOG"
}

# Fail unless the run exited 0 with nothing on stderr and printed exactly the tag_object= and
# commit= lines of the fixtures.
assert_passed() {
    if [[ "$status" -ne 0 || -n "$stderr" ]]; then
        printf 'exit status %s, stderr:\n%s\n' "$status" "$stderr" >&2
        return 1
    fi
    assert_text_equal "$output" "tag_object=$TAG_OBJECT_ID"$'\n'"commit=$RELEASE_COMMIT"
}

# Fail unless the run exited 1 with nothing on stdout and one stderr line that reads exactly
# "release-gate: " and $1.
assert_problem() {
    local line
    if [[ "$status" -eq 1 && -z "$output" ]]; then
        for line in "${stderr_lines[@]}"; do
            [[ "$line" == "release-gate: $1" ]] && return 0
        done
    fi
    printf 'exit status %s, stdout %s; no stderr line: release-gate: %s\nstderr:\n%s\n' \
        "$status" "$output" "$1" "$stderr" >&2
    return 1
}

# Run release-gate with the arguments after MESSAGE and fail unless it exits 64 with nothing on
# stdout, "release-gate: MESSAGE" as its first stderr line and the usage after it, having run
# no gh.
expect_usage_error() {
    local message="$1"
    shift
    run_gate "$@"
    if [[ "$status" -ne 64 || -n "$output" || "${stderr_lines[0]-}" != "release-gate: $message" \
        || "${stderr_lines[1]-}" != "Usage: "*" tag vX.Y.Z" || -s "$STUB_LOG" ]]; then
        printf 'release-gate %s: exit status %s, stderr:\n%s\n' "$*" "$status" "$stderr" >&2
        return 1
    fi
}

@test "tag passes a signed annotated tag on origin/main, prints tag_object= and commit= and reads no release" {
    run_gate tag v1.0.0
    assert_passed
    assert_text_equal "$(gh_calls)" "repos/example/image-backup/git/ref/tags/v1.0.0
repos/example/image-backup/git/tags/$TAG_OBJECT_ID"
}

@test "tag passes when GITHUB_SHA is the commit of the tag" {
    GITHUB_SHA="$RELEASE_COMMIT" run_gate tag v1.0.0
    assert_passed
}

# GitHub may keep the signature in the message; only the first line is held.
@test "tag passes a message whose first line is image-backup vX.Y.Z and that has more lines" {
    TAG_MESSAGE='image-backup v1.0.0\n\nThe first release.\n-----BEGIN SSH SIGNATURE-----\nU1NIU0lHAAAAAQ==\n-----END SSH SIGNATURE-----\n'
    write_fixtures
    run_gate tag v1.0.0
    assert_passed
}

@test "tag exits 1 when GitHub has no such tag, and names any other error of gh" {
    rm "$GH_FIXTURES/repos/example/image-backup/git/ref/tags/v1.0.0.json"
    run_gate tag v1.0.0
    assert_problem "example/image-backup has no tag v1.0.0 on GitHub"
    [ "${#stderr_lines[@]}" -eq 1 ]
    mkdispatch gh <<'EOF'
    *) echo 'gh: Server Error (HTTP 502)' >&2; exit 1 ;;
EOF
    run_gate tag v1.0.0
    assert_problem "cannot read refs/tags/v1.0.0 of example/image-backup: gh: Server Error (HTTP 502)"
}

@test "tag exits 1 for a lightweight tag or a ref to another object, without reading further" {
    REF_TYPE=commit
    REF_SHA="$RELEASE_COMMIT"
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "v1.0.0 is a lightweight tag on commit $RELEASE_COMMIT; a release tag is an annotated tag that tools/release-tag signs"
    [ "${#stderr_lines[@]}" -eq 1 ]
    assert_text_equal "$(gh_calls)" "repos/example/image-backup/git/ref/tags/v1.0.0"
    REF_TYPE=blob
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "refs/tags/v1.0.0 names a blob object '$RELEASE_COMMIT', not a tag object"
}

@test "tag exits 1 when the tag object cannot be read" {
    rm "$GH_FIXTURES/repos/example/image-backup/git/tags/$TAG_OBJECT_ID.json"
    run_gate tag v1.0.0
    assert_problem "cannot read tag object $TAG_OBJECT_ID of v1.0.0: gh: Not Found (HTTP 404)"
    [ "${#stderr_lines[@]}" -eq 1 ]
}

@test "tag exits 1 for a tag object named another tag" {
    TAG_NAME=v0.9.0
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "tag object $TAG_OBJECT_ID is named 'v0.9.0', not v1.0.0"
}

@test "tag exits 1 for a tag object that points at a tree, and checks no commit then" {
    TAG_TARGET_TYPE=tree
    TAG_TARGET="$UNKNOWN_ID"
    write_fixtures
    GITHUB_SHA="$RELEASE_COMMIT" run_gate tag v1.0.0
    assert_problem "tag v1.0.0 points at a tree object '$UNKNOWN_ID', not a commit"
    [ "${#stderr_lines[@]}" -eq 1 ]
}

@test "tag exits 1 for a message whose first line is not exactly image-backup vX.Y.Z" {
    local message
    for message in 'image-backup v1.0.1' 'Release v1.0.0' 'image-backup v1.0.0 ' 'image-backup  v1.0.0' ''; do
        TAG_MESSAGE="$message\\n"
        write_fixtures
        run_gate tag v1.0.0
        assert_problem "the message of tag v1.0.0 starts '$message', not 'image-backup v1.0.0'"
    done
}

@test "tag exits 1 naming GitHub's reason and the fix when GitHub does not verify the signature" {
    local prefix="GitHub does not verify the signature of tag v1.0.0"
    VERIFIED=false
    REASON=unknown_key
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "$prefix (reason: unknown_key): add the release-signing public key to the maintainer's GitHub account as a signing key (Settings, SSH and GPG keys)"
    REASON=unsigned
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "$prefix (reason: unsigned): sign the release tag with tools/release-tag"
    REASON=unverified_email
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "$prefix (reason: unverified_email): make the tagger email a verified email address of the GitHub account that holds the signing key"
    REASON=gpgverify_unavailable
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "$prefix (reason: gpgverify_unavailable): GitHub could not run the verification; run this check again later"
    REASON=invalid
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "$prefix (reason: invalid): sign with the key that the maintainer's GitHub account holds as a signing key"
}

@test "tag exits 1 when the commit of the tag is not GITHUB_SHA" {
    GITHUB_SHA="$SIDE_COMMIT" run_gate tag v1.0.0
    assert_problem "tag v1.0.0 points at commit $RELEASE_COMMIT, but the workflow runs at GITHUB_SHA $SIDE_COMMIT"
}

@test "tag exits 1 for a commit that is not on origin/main, or that the clone cannot check" {
    TAG_TARGET="$SIDE_COMMIT"
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "commit $SIDE_COMMIT of tag v1.0.0 is not on origin/main; tag the merge commit of the release pull request"
    TAG_TARGET="$UNKNOWN_ID"
    write_fixtures
    run_gate tag v1.0.0
    assert_problem "cannot check that commit $UNKNOWN_ID of tag v1.0.0 is on origin/main: this clone lacks the commit or origin/main"
    TAG_TARGET="$RELEASE_COMMIT"
    write_fixtures
    git init -q "$BATS_TEST_TMPDIR/other"
    cd "$BATS_TEST_TMPDIR/other"
    run_gate tag v1.0.0
    assert_problem "cannot check that commit $RELEASE_COMMIT of tag v1.0.0 is on origin/main: this clone lacks the commit or origin/main"
}

@test "Several problems are all reported, one stderr line each, in the order found" {
    TAG_NAME=v0.9.0
    TAG_TARGET="$SIDE_COMMIT"
    TAG_MESSAGE='Release v1.0.0\n'
    VERIFIED=false
    REASON=unsigned
    write_fixtures
    GITHUB_SHA="$RELEASE_COMMIT" run_gate tag v1.0.0
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" "release-gate: tag object $TAG_OBJECT_ID is named 'v0.9.0', not v1.0.0
release-gate: the message of tag v1.0.0 starts 'Release v1.0.0', not 'image-backup v1.0.0'
release-gate: GitHub does not verify the signature of tag v1.0.0 (reason: unsigned): sign the release tag with tools/release-tag
release-gate: tag v1.0.0 points at commit $SIDE_COMMIT, but the workflow runs at GITHUB_SHA $RELEASE_COMMIT
release-gate: commit $SIDE_COMMIT of tag v1.0.0 is not on origin/main; tag the merge commit of the release pull request"
}

@test "Under GITHUB_ACTIONS=true each problem line starts with ::error::" {
    VERIFIED=false
    REASON=unsigned
    TAG_NAME=v0.9.0
    write_fixtures
    GITHUB_ACTIONS=true run_gate tag v1.0.0
    [ "$status" -eq 1 ]
    assert_text_equal "$stderr" "::error::release-gate: tag object $TAG_OBJECT_ID is named 'v0.9.0', not v1.0.0
::error::release-gate: GitHub does not verify the signature of tag v1.0.0 (reason: unsigned): sign the release tag with tools/release-tag"
}

@test "published passes an immutable published release of a good tag and prints the same lines" {
    GITHUB_SHA="$RELEASE_COMMIT" run_gate published v1.0.0
    assert_passed
    assert_text_equal "$(gh_calls)" "repos/example/image-backup/git/ref/tags/v1.0.0
repos/example/image-backup/git/tags/$TAG_OBJECT_ID
repos/example/image-backup/releases/tags/v1.0.0"
}

@test "published warns about a pre-release, with ::warning:: under GITHUB_ACTIONS=true, and exits 0" {
    PRERELEASE=true
    write_fixtures
    run_gate published v1.0.0
    [ "$status" -eq 0 ]
    assert_text_equal "$stderr" "release-gate: the release of v1.0.0 is marked as a pre-release"
    assert_text_equal "$output" "tag_object=$TAG_OBJECT_ID"$'\n'"commit=$RELEASE_COMMIT"
    GITHUB_ACTIONS=true run_gate published v1.0.0
    [ "$status" -eq 0 ]
    assert_text_equal "$stderr" "::warning::release-gate: the release of v1.0.0 is marked as a pre-release"
}

# The API returns only published releases by tag, so a draft answers 404 there.
@test "published exits 1 when no release is published for the tag, and names any other error" {
    rm "$GH_FIXTURES/repos/example/image-backup/releases/tags/v1.0.0.json"
    run_gate published v1.0.0
    assert_problem "example/image-backup has no published release for v1.0.0"
    [ "${#stderr_lines[@]}" -eq 1 ]
    mkdispatch gh <<'EOF'
    *) echo 'gh: Bad credentials (HTTP 401)' >&2; exit 1 ;;
EOF
    run_gate published v1.0.0
    assert_problem "cannot read the release of v1.0.0: gh: Bad credentials (HTTP 401)"
}

@test "published exits 1 for a draft, a release of another tag, or a release that is not immutable" {
    DRAFT=true
    write_fixtures
    run_gate published v1.0.0
    assert_problem "the release of v1.0.0 is a draft"
    DRAFT=false
    RELEASE_TAG=v0.9.0
    write_fixtures
    run_gate published v1.0.0
    assert_problem "the release read for v1.0.0 is for tag 'v0.9.0'"
    RELEASE_TAG=v1.0.0
    IMMUTABLE=false
    write_fixtures
    run_gate published v1.0.0
    assert_problem "the release of v1.0.0 is not immutable; turn on immutable releases under Settings, General, Releases"
    IMMUTABLE=''
    write_fixtures
    run_gate published v1.0.0
    assert_problem "the release of v1.0.0 is not immutable; turn on immutable releases under Settings, General, Releases"
}

@test "published runs every tag check, and checks the release after a tag problem" {
    VERIFIED=false
    REASON=unknown_key
    IMMUTABLE=false
    write_fixtures
    run_gate published v1.0.0
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    assert_text_equal "$stderr" "release-gate: GitHub does not verify the signature of tag v1.0.0 (reason: unknown_key): add the release-signing public key to the maintainer's GitHub account as a signing key (Settings, SSH and GPG keys)
release-gate: the release of v1.0.0 is not immutable; turn on immutable releases under Settings, General, Releases"
    REF_TYPE=commit
    REF_SHA="$RELEASE_COMMIT"
    write_fixtures
    run_gate published v1.0.0
    assert_text_equal "$stderr" "release-gate: v1.0.0 is a lightweight tag on commit $RELEASE_COMMIT; a release tag is an annotated tag that tools/release-tag signs
release-gate: the release of v1.0.0 is not immutable; turn on immutable releases under Settings, General, Releases"
}

@test "A missing or malformed GITHUB_REPOSITORY exits 1 before any call to gh" {
    unset GITHUB_REPOSITORY
    run_gate tag v1.0.0
    assert_problem "GITHUB_REPOSITORY is not set; it names the repository as OWNER/REPO"
    [ ! -s "$STUB_LOG" ]
    GITHUB_REPOSITORY=example run_gate published v1.0.0
    assert_problem "GITHUB_REPOSITORY is not OWNER/REPO: example"
    [ ! -s "$STUB_LOG" ]
    GITHUB_REPOSITORY=example/image-backup/git run_gate tag v1.0.0
    assert_problem "GITHUB_REPOSITORY is not OWNER/REPO: example/image-backup/git"
    [ ! -s "$STUB_LOG" ]
}

@test "A missing or unknown mode, a missing or malformed tag or a further argument exits 64 with the usage" {
    expect_usage_error "no mode given"
    expect_usage_error "unknown mode: verify" verify v1.0.0
    expect_usage_error "tag requires a tag vX.Y.Z" tag
    expect_usage_error "published requires a tag vX.Y.Z" published ''
    expect_usage_error "tag takes a tag vX.Y.Z, not 1.0.0" tag 1.0.0
    expect_usage_error "tag takes a tag vX.Y.Z, not v1.0" tag v1.0
    expect_usage_error "tag takes a tag vX.Y.Z, not v01.0.0" tag v01.0.0
    expect_usage_error "published takes a tag vX.Y.Z, not v1.0.0-rc.1" published v1.0.0-rc.1
    expect_usage_error "unexpected argument: --bogus" tag v1.0.0 --bogus
}
