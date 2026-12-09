#!/usr/bin/env bats

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/auto-merge.sh"

  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls"
  export GH_CALLS
  # Stands in for the GitHub CLI: prints the fixture at FAKE_COMMITS_FILE as the API body.
  cat >"${BATS_TEST_TMPDIR}/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$GH_CALLS"
[[ -z "${FAKE_GH_FAIL:-}" ]] || exit 1
cat "$FAKE_COMMITS_FILE"
EOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
  PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"

  GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/github-output"
  export GITHUB_OUTPUT
  : >"$GITHUB_OUTPUT"

  export REPO="octo/repo"
  export PR="7"
  export GH_TOKEN="token"
  FAKE_COMMITS_FILE="${BATS_TEST_TMPDIR}/commits.json"
  export FAKE_COMMITS_FILE
  signed_dependabot_commits >"$FAKE_COMMITS_FILE"
}

# One dependency as dependabot/fetch-metadata prints it in updated-dependencies-json.
dependency() {
  local update_type="$1" new_version="$2"
  printf '{"dependencyName":"example.com/mod","updateType":"%s","prevVersion":"1.0.0","newVersion":"%s"}' \
    "$update_type" "$new_version"
}

# One commit as the pull request commits API returns it.
commit() {
  local author="$1" committer="$2" verified="$3"
  printf '{"author":{"login":"%s"},"committer":{"login":"%s"},"commit":{"verification":{"verified":%s}}}' \
    "$author" "$committer" "$verified"
}

signed_dependabot_commits() {
  printf '[%s]' "$(commit 'dependabot[bot]' web-flow true)"
}

run_with() {
  UPDATED_DEPENDENCIES_JSON="$1"
  export UPDATED_DEPENDENCIES_JSON
  run bash "$SCRIPT"
}

assert_eligible() {
  [ "$status" -eq 0 ]
  grep -qx 'eligible=true' "$GITHUB_OUTPUT"
}

assert_left_open() {
  [ "$status" -eq 0 ]
  grep -qx 'eligible=false' "$GITHUB_OUTPUT"
  [[ "$output" == *"::notice::"* ]]
}

assert_error() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"::error::"* ]]
  if grep -q 'eligible=true' "$GITHUB_OUTPUT"; then return 1; fi
}

@test "a patch update by signed Dependabot commits proceeds" {
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_eligible
}

@test "a minor update by signed Dependabot commits proceeds" {
  run_with "[$(dependency version-update:semver-minor 1.1.0)]"
  assert_eligible
}

@test "a group mixing patch and minor updates proceeds" {
  run_with "[$(dependency version-update:semver-patch 1.0.1),$(dependency version-update:semver-minor 2.1.0)]"
  assert_eligible
}

@test "a major update is left open" {
  run_with "[$(dependency version-update:semver-major 2.0.0)]"
  assert_left_open
}

@test "a group with one major update among patch updates is left open" {
  run_with "[$(dependency version-update:semver-patch 1.0.1),$(dependency version-update:semver-major 2.0.0)]"
  assert_left_open
}

@test "a group containing a dependency without an update type is left open" {
  run_with "[$(dependency version-update:semver-patch 1.0.1),$(dependency '' 1.2.3)]"
  assert_left_open
}

@test "a Go pseudo-version after a hyphen is left open" {
  run_with "[$(dependency version-update:semver-patch v0.0.0-20210101123456-abcdef123456)]"
  assert_left_open
}

@test "a Go pseudo-version after a zero release number is left open" {
  run_with "[$(dependency version-update:semver-patch v1.2.4-0.20210101123456-abcdef123456)]"
  assert_left_open
}

@test "a Go pseudo-version after a pre-release identifier is left open" {
  run_with "[$(dependency version-update:semver-minor v1.2.4-pre.0.20210101123456-abcdef123456)]"
  assert_left_open
}

@test "a Go pseudo-version ending in +incompatible is left open" {
  run_with "[$(dependency version-update:semver-patch v2.0.1-0.20210101123456-abcdef123456+incompatible)]"
  assert_left_open
}

@test "a group containing one Go pseudo-version among released versions is left open" {
  run_with "[$(dependency version-update:semver-patch 1.0.1),$(dependency version-update:semver-patch v0.0.0-20210101123456-abcdef123456)]"
  assert_left_open
}

@test "a pull request with a commit authored by a person is left open" {
  printf '[%s]' "$(commit octocat web-flow true)" >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_left_open
}

@test "a pull request with one person's commit among Dependabot commits is left open" {
  printf '[%s,%s]' "$(commit 'dependabot[bot]' web-flow true)" "$(commit octocat octocat true)" >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_left_open
}

@test "a pull request with an unsigned commit is left open" {
  printf '[%s]' "$(commit 'dependabot[bot]' web-flow false)" >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_left_open
}

@test "a Dependabot commit not committed by GitHub web-flow is left open" {
  printf '[%s]' "$(commit 'dependabot[bot]' octocat true)" >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_left_open
}

@test "a commit without a linked GitHub user is left open" {
  printf '[{"author":null,"committer":null,"commit":{"verification":{"verified":true}}}]' >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_left_open
}

@test "a person's commit on a later page of commits is left open" {
  printf '[%s][%s]' "$(commit 'dependabot[bot]' web-flow true)" "$(commit octocat octocat true)" >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_left_open
}

@test "the commits of the pull request are read from the commits API of the repository" {
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_eligible
  grep -q 'api .*repos/octo/repo/pulls/7/commits' "$GH_CALLS"
}

@test "an ineligible update type is left open without calling the API" {
  run_with "[$(dependency version-update:semver-major 2.0.0)]"
  assert_left_open
  [ ! -e "$GH_CALLS" ]
}

@test "dependency data that is not JSON ends in an error" {
  run_with 'not json'
  assert_error
}

@test "dependency data that is not an array ends in an error" {
  run_with "$(dependency version-update:semver-patch 1.0.1)"
  assert_error
}

@test "an empty dependency list ends in an error" {
  run_with '[]'
  assert_error
}

@test "a dependency without an updateType field ends in an error" {
  run_with '[{"dependencyName":"example.com/mod","newVersion":"1.0.1"}]'
  assert_error
}

@test "a dependency without a newVersion field ends in an error" {
  run_with '[{"dependencyName":"example.com/mod","updateType":"version-update:semver-patch"}]'
  assert_error
}

@test "a dependency whose newVersion is not a string ends in an error" {
  run_with '[{"dependencyName":"example.com/mod","updateType":"version-update:semver-patch","newVersion":101}]'
  assert_error
}

@test "a dependency entry that is not an object ends in an error" {
  run_with '["version-update:semver-patch"]'
  assert_error
}

@test "a failed commit API call ends in an error" {
  FAKE_GH_FAIL=1
  export FAKE_GH_FAIL
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_error
}

@test "a commit API response that is not JSON ends in an error" {
  echo 'not json' >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_error
}

@test "a commit API response without commits ends in an error" {
  echo '[]' >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_error
}

@test "a commit missing its verification data ends in an error" {
  echo '[{"author":{"login":"dependabot[bot]"},"committer":{"login":"web-flow"},"commit":{}}]' >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_error
}

@test "a missing repository ends in an error" {
  unset REPO
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_error
}

@test "a pull request number that is not a number ends in an error" {
  PR='7/../x'
  export PR
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
  assert_error
}

@test "missing dependency data ends in an error" {
  unset UPDATED_DEPENDENCIES_JSON
  run bash "$SCRIPT"
  assert_error
}
