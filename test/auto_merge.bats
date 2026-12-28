#!/usr/bin/env bats

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/auto-merge.sh"

  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls"
  export GH_CALLS
  FAKE_DIR="${BATS_TEST_TMPDIR}/fake"
  export FAKE_DIR
  mkdir -p "$FAKE_DIR"
  # Stands in for the GitHub CLI: answers each command from the fixtures in FAKE_DIR.
  cat >"${BATS_TEST_TMPDIR}/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$GH_CALLS"
[[ -z "${FAKE_GH_FAIL:-}" ]] || exit 1
# Prints the next fixture of a numbered sequence; the last one repeats once the sequence ends.
next_fixture() {
  local counter="${FAKE_DIR}/$1.calls" n
  n=$(( $(cat "$counter" 2>/dev/null || echo 0) + 1 ))
  echo "$n" >"$counter"
  while (( n > 1 )) && [[ ! -e "${FAKE_DIR}/$1.$n" ]]; do n=$(( n - 1 )); done
  cat "${FAKE_DIR}/$1.$n"
}
case "$1 $2" in
  "pr view") next_fixture head ;;
  "pr checks")
    checks="$(next_fixture checks)"
    echo "$checks"
    # gh exits 1 once a check fails and 8 while one is pending, even with --json.
    if jq -e 'any(.[]; .bucket == "fail")' <<<"$checks" >/dev/null 2>&1; then exit 1; fi
    if jq -e 'any(.[]; .bucket == "pending")' <<<"$checks" >/dev/null 2>&1; then exit 8; fi
    ;;
  "pr merge") [[ -z "${FAKE_MERGE_FAIL:-}" ]] || exit 1 ;;
  *) cat "$FAKE_COMMITS_FILE" ;;
esac
EOF
  # A clock the test controls: sleep advances it instead of waiting.
  echo 1765000000 >"${FAKE_DIR}/clock"
  cat >"${BATS_TEST_TMPDIR}/bin/sleep" <<'EOF'
#!/usr/bin/env bash
echo $(( $(cat "${FAKE_DIR}/clock") + ${1%s} )) >"${FAKE_DIR}/clock"
EOF
  cat >"${BATS_TEST_TMPDIR}/bin/date" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == "+%s" ]]; then cat "\${FAKE_DIR}/clock"; else exec $(command -v date) "\$@"; fi
EOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/gh" "${BATS_TEST_TMPDIR}/bin/sleep" "${BATS_TEST_TMPDIR}/bin/date"
  PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"

  GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/github-output"
  export GITHUB_OUTPUT
  : >"$GITHUB_OUTPUT"

  export REPO="octo/repo"
  export PR="7"
  export GH_TOKEN="token"
  export MERGE_METHOD="squash"
  export WAIT_MINUTES="20"
  export EXPECTED_HEAD="$TRIGGERING_HEAD"
  export CHECK_RUN_ID="$OWN_JOB"
  FAKE_COMMITS_FILE="${BATS_TEST_TMPDIR}/commits.json"
  export FAKE_COMMITS_FILE
  signed_dependabot_commits >"$FAKE_COMMITS_FILE"
  head_sequence "$TRIGGERING_HEAD"
  checks_sequence "[$(actions_job auto-merge pending "$OWN_RUN" "$OWN_JOB"),$(actions_job bats pass "$CI_RUN" 145826180334)]"
}

# The head commit of the event that triggered the run, and a commit pushed after it.
TRIGGERING_HEAD=07b4a367fc026fd218244a40ddac505ade19ca3ee310f8c1c71b49a5e303b5b7
PUSHED_HEAD=5bd6e9e0744d247e95aa846682f1ff45b4158f83c52a3ba4664f998758f65a4a
# The run and job of this auto-merge job, and the run of another workflow.
OWN_RUN=47568659378
OWN_JOB=145826180339
CI_RUN=47568659312

# The head commits gh pr view --json headRefOid reports, one per call; the last repeats.
head_sequence() {
  local n=0 sha
  rm -f "${FAKE_DIR}"/head.*
  for sha in "$@"; do
    n=$((n + 1))
    printf '{"headRefOid":"%s"}\n' "$sha" >"${FAKE_DIR}/head.${n}"
  done
}

# The check lists gh pr checks --json bucket,link,name reports, one per call; the last repeats.
checks_sequence() {
  local n=0 checks
  rm -f "${FAKE_DIR}"/checks.*
  for checks in "$@"; do
    n=$((n + 1))
    echo "$checks" >"${FAKE_DIR}/checks.${n}"
  done
}

# A check of a GitHub Actions job, as gh pr checks prints it.
actions_job() {
  local name="$1" bucket="$2" run="$3" job="$4"
  printf '{"bucket":"%s","link":"https://github.com/octo/repo/actions/runs/%s/job/%s","name":"%s"}' \
    "$bucket" "$run" "$job" "$name"
}

# A check run created through the Checks API, as gh pr checks prints it.
checks_api_run() {
  local name="$1" bucket="$2" id="$3"
  printf '{"bucket":"%s","link":"https://github.com/octo/repo/runs/%s","name":"%s"}' \
    "$bucket" "$id" "$name"
}

# One dependency as dependabot/fetch-metadata prints it in updated-dependencies-json.
dependency() {
  local update_type="$1" new_version="$2" name="${3-example.com/mod}"
  printf '{"dependencyName":"%s","updateType":"%s","prevVersion":"1.0.0","newVersion":"%s"}' \
    "$name" "$update_type" "$new_version"
}

# One commit as the pull request commits API returns it.
commit() {
  local author="$1" committer="$2" verified="$3"
  local message="${4-$(bumps 1.0.0 1.0.1)}"
  printf '{"author":{"login":"%s"},"committer":{"login":"%s"},"commit":{"message":%s,"verification":{"verified":%s}}}' \
    "$author" "$committer" "$(printf '%s' "$message" | jq -Rs .)" "$verified"
}

# The line a single update's commit message states its versions in.
bumps() {
  echo "Bumps [example.com/mod](https://example.com/mod) from $1 to $2."
}

# The line a grouped update's commit message states one dependency's versions in.
updates() {
  echo "Updates \`$1\` from $2 to $3"
}

# One verified Dependabot commit with the given message.
message_is() {
  printf '[%s]' "$(commit 'dependabot[bot]' web-flow true "$1")" >"$FAKE_COMMITS_FILE"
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
  message_is "$(updates example.com/mod 1.0.0 1.0.1)
$(updates example.com/mod 2.0.0 2.1.0)"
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
  printf '[{"author":null,"committer":null,"commit":{"message":"","verification":{"verified":true}}}]' >"$FAKE_COMMITS_FILE"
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

@test "a dependency without a dependencyName field ends in an error" {
  run_with '[{"updateType":"version-update:semver-patch","newVersion":"1.0.1"}]'
  assert_error
}

@test "a commit without a message ends in an error" {
  echo '[{"author":{"login":"dependabot[bot]"},"committer":{"login":"web-flow"},"commit":{"verification":{"verified":true}}}]' >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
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

@test "a dependency declared minor whose message names a new major version is left open" {
  message_is "$(bumps 7.39.0 8.12.0)"
  run_with "[$(dependency version-update:semver-minor 8.12.0)]"
  assert_left_open
}

@test "a new major version in the message is left open when newVersion is wrong too" {
  message_is "$(bumps 7.39.0 8.12.0)"
  run_with "[$(dependency version-update:semver-minor 7.40.0)]"
  assert_left_open
}

@test "a group with one new major version among correct updates is left open" {
  message_is "$(updates first 1.0.0 1.1.0)
$(updates second 7.39.0 8.12.0)
$(updates third 2.0.0 2.0.1)"
  run_with "[$(dependency version-update:semver-minor 1.1.0 first),$(dependency version-update:semver-minor 7.40.0 second),$(dependency version-update:semver-patch 2.0.1 third)]"
  assert_left_open
}

@test "a major version named by a later commit is left open" {
  printf '[%s,%s]' "$(commit 'dependabot[bot]' web-flow true)" \
    "$(commit 'dependabot[bot]' web-flow true "$(bumps 7.39.0 8.12.0)")" >"$FAKE_COMMITS_FILE"
  run_with "[$(dependency version-update:semver-minor 7.40.0)]"
  assert_left_open
}

@test "a message that states no versions is left open" {
  message_is "Updates the requirements on [example.com/mod](https://example.com/mod) to permit the latest version."
  run_with "[$(dependency version-update:semver-minor 1.1.0)]"
  assert_left_open
}

@test "a dependency the message states no versions for is left open" {
  message_is "$(updates first 1.0.0 1.1.0)"
  run_with "[$(dependency version-update:semver-minor 1.1.0 first),$(dependency version-update:semver-minor 1.1.0 second)]"
  assert_left_open
}

@test "a dependency listed twice with versions stated once is left open" {
  message_is "$(updates example.com/mod 1.0.0 1.1.0)"
  run_with "[$(dependency version-update:semver-minor 1.1.0),$(dependency version-update:semver-minor 1.1.0)]"
  assert_left_open
}

@test "an update line without a previous version is left open" {
  message_is "$(bumps 1.0.0 1.1.0)
Updates \`example.com/mod\` to 8.0.0"
  run_with "[$(dependency version-update:semver-minor 1.1.0)]"
  assert_left_open
}

@test "versions that are commit hashes are left open" {
  message_is "$(bumps 3f2c9ab 3d41e07)"
  run_with "[$(dependency version-update:semver-minor 3d41e07)]"
  assert_left_open
}

@test "a sentence following the versions on the same line does not stop the update" {
  message_is "$(bumps 1.0.0 1.1.0) This release includes the previously tagged commit."
  run_with "[$(dependency version-update:semver-minor 1.1.0)]"
  assert_eligible
}

# Runs the script on a commit message Dependabot wrote, saved under fixtures.
run_with_fixture() {
  message_is "$(cat "${BATS_TEST_DIRNAME}/fixtures/commit-messages/$1.txt")"
  run_with "$2"
}

@test "a single github-actions update as Dependabot words it proceeds" {
  run_with_fixture github-actions-single "[$(dependency version-update:semver-minor 3.1.0 softprops/action-gh-release)]"
  assert_eligible
}

@test "a grouped github-actions update as Dependabot words it proceeds" {
  run_with_fixture github-actions-group "[$(dependency version-update:semver-minor 7.1.0 actions/setup-go),$(dependency version-update:semver-patch 6.1.4 amannn/action-semantic-pull-request),$(dependency version-update:semver-patch 4.1.2 aquaproj/aqua-installer)]"
  assert_eligible
}

@test "a single gomod update as Dependabot words it proceeds" {
  run_with_fixture gomod-single "[$(dependency version-update:semver-minor 0.48.0 golang.org/x/term)]"
  assert_eligible
}

@test "a grouped gomod update as Dependabot words it proceeds" {
  run_with_fixture gomod-group "[$(dependency version-update:semver-minor 0.61.0 golang.org/x/crypto),$(dependency version-update:semver-minor 0.49.0 golang.org/x/image)]"
  assert_eligible
}

@test "a single npm update as Dependabot words it proceeds" {
  run_with_fixture npm-single "[$(dependency version-update:semver-patch 0.3.0-rc.4 @deepseek-ai/dsh)]"
  assert_eligible
}

@test "a grouped npm update as Dependabot words it proceeds" {
  run_with_fixture npm-group "[$(dependency version-update:semver-minor 4.2.1 @deepseek-ai/cordis),$(dependency version-update:semver-minor 7.1.2 typescript)]"
  assert_eligible
}

@test "a single bun update as Dependabot words it proceeds" {
  run_with_fixture bun-single "[$(dependency version-update:semver-minor 1.5.0 @types/bun)]"
  assert_eligible
}

@test "a grouped bun update as Dependabot words it proceeds" {
  run_with_fixture bun-group "[$(dependency version-update:semver-minor 0.63.2 satori),$(dependency version-update:semver-patch 1.4.4 @types/bun)]"
  assert_eligible
}

@test "a single apm update as Dependabot words it proceeds" {
  run_with_fixture apm-single "[$(dependency version-update:semver-patch 0.2.1 airohq/agent-skills/skills/documentation-writer)]"
  assert_eligible
}

@test "a grouped apm update as Dependabot words it proceeds" {
  run_with_fixture apm-group "[$(dependency version-update:semver-patch 0.6.19 addyosmani/agent-skills/skills/constraint-driven-development),$(dependency version-update:semver-patch 0.6.19 addyosmani/agent-skills/skills/doubt-driven-development)]"
  assert_eligible
}

# Runs the script on a patch update, which the eligibility half lets through.
run_eligible() {
  run_with "[$(dependency version-update:semver-patch 1.0.1)]"
}

assert_merged_with() {
  local method="$1"
  [ "$status" -eq 0 ]
  grep -qx "pr merge 7 --repo octo/repo --${method} --match-head-commit ${TRIGGERING_HEAD}" "$GH_CALLS"
}

assert_not_merged() {
  [ "$status" -eq 0 ]
  if grep -q '^pr merge' "$GH_CALLS"; then return 1; fi
  [[ "$output" == *"::notice::"* ]]
}

assert_not_merged_by_error() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"::error::"* ]]
  if grep -q '^pr merge' "$GH_CALLS" 2>/dev/null; then return 1; fi
}

# Seconds the fake clock advanced while the script ran.
waited_seconds() {
  echo $(( $(cat "${FAKE_DIR}/clock") - 1765000000 ))
}

@test "every observed check passing merges with the triggering head commit specified" {
  checks_sequence "[$(actions_job auto-merge pending "$OWN_RUN" "$OWN_JOB"),$(actions_job bats pass "$CI_RUN" 145826180334),$(actions_job shellcheck pass "$CI_RUN" 145826180009)]"
  run_eligible
  assert_merged_with squash
}

@test "a skipped check counts as passed and the pull request merges" {
  checks_sequence "[$(actions_job bats pass "$CI_RUN" 145826180334),$(actions_job deploy skipping "$CI_RUN" 145826180777)]"
  run_eligible
  assert_merged_with squash
}

@test "the merge uses the merge method given" {
  MERGE_METHOD=rebase
  run_eligible
  assert_merged_with rebase
}

@test "a pending check is waited for and the pull request merges once it passes" {
  checks_sequence \
    "[$(actions_job bats pending "$CI_RUN" 145826180334)]" \
    "[$(actions_job bats pending "$CI_RUN" 145826180334)]" \
    "[$(actions_job bats pass "$CI_RUN" 145826180334)]"
  run_eligible
  assert_merged_with squash
  [ "$(waited_seconds)" -gt 0 ]
}

@test "a failed check leaves the pull request unmerged" {
  checks_sequence "[$(actions_job bats fail "$CI_RUN" 145826180334),$(actions_job shellcheck pass "$CI_RUN" 145826180009)]"
  run_eligible
  assert_not_merged
}

@test "a cancelled check leaves the pull request unmerged" {
  checks_sequence "[$(actions_job bats cancel "$CI_RUN" 145826180334),$(actions_job shellcheck pass "$CI_RUN" 145826180009)]"
  run_eligible
  assert_not_merged
}

@test "a check failing during the wait leaves the pull request unmerged" {
  checks_sequence \
    "[$(actions_job bats pending "$CI_RUN" 145826180334)]" \
    "[$(actions_job bats fail "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
}

@test "a check still pending when the wait deadline passes leaves the pull request unmerged" {
  WAIT_MINUTES=1
  checks_sequence "[$(actions_job bats pending "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
  [ "$(waited_seconds)" -ge 60 ]
}

@test "no check other than this job's own leaves the pull request unmerged at the deadline" {
  WAIT_MINUTES=1
  checks_sequence "[$(actions_job auto-merge pending "$OWN_RUN" "$OWN_JOB")]"
  run_eligible
  assert_not_merged
  [ "$(waited_seconds)" -ge 60 ]
}

@test "a head commit change during the wait leaves the pull request unmerged" {
  head_sequence "$TRIGGERING_HEAD" "$PUSHED_HEAD"
  checks_sequence \
    "[$(actions_job bats pending "$CI_RUN" 145826180334)]" \
    "[$(actions_job bats pass "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
}

@test "a head commit change right before merging leaves the pull request unmerged" {
  head_sequence "$TRIGGERING_HEAD" "$PUSHED_HEAD"
  checks_sequence "[$(actions_job bats pass "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
  [ "$(waited_seconds)" -eq 0 ]
}

@test "another job of the same run as this job is not excluded" {
  WAIT_MINUTES=1
  checks_sequence "[$(actions_job auto-merge pending "$OWN_RUN" "$OWN_JOB"),$(actions_job lint pending "$OWN_RUN" 145826180340),$(actions_job bats pass "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
}

@test "a Checks API check run whose ID equals this job's check run ID is not excluded" {
  WAIT_MINUTES=1
  checks_sequence "[$(actions_job auto-merge pending "$OWN_RUN" "$OWN_JOB"),$(checks_api_run 'Test Results' pending "$OWN_JOB"),$(actions_job bats pass "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
}

@test "a job whose ID ends in this job's check run ID is not excluded" {
  WAIT_MINUTES=1
  checks_sequence "[$(actions_job auto-merge pending "$OWN_RUN" "$OWN_JOB"),$(actions_job lint pending "$OWN_RUN" "9${OWN_JOB}"),$(actions_job bats pass "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged
}

@test "a rejected merge ends with a warning and exit 0" {
  FAKE_MERGE_FAIL=1
  export FAKE_MERGE_FAIL
  run_eligible
  [ "$status" -eq 0 ]
  grep -q '^pr merge' "$GH_CALLS"
  [[ "$output" == *"::warning::"* ]]
}

@test "an unsupported merge method ends in an error before any API call" {
  MERGE_METHOD=fast-forward
  run_eligible
  assert_not_merged_by_error
  [ ! -e "$GH_CALLS" ]
}

@test "a wait of 0 minutes ends in an error" {
  WAIT_MINUTES=0
  run_eligible
  assert_not_merged_by_error
}

@test "a wait of 26 minutes ends in an error" {
  WAIT_MINUTES=26
  run_eligible
  assert_not_merged_by_error
}

@test "a wait that is not a whole number of minutes ends in an error" {
  WAIT_MINUTES=1.5
  run_eligible
  assert_not_merged_by_error
}

@test "a triggering head that is not a commit SHA ends in an error" {
  EXPECTED_HEAD=main
  run_eligible
  assert_not_merged_by_error
}

@test "a missing check run ID of this job ends in an error" {
  unset CHECK_RUN_ID
  run_eligible
  assert_not_merged_by_error
}

@test "a check in a state gh does not document ends in an error" {
  checks_sequence "[$(actions_job bats unknown "$CI_RUN" 145826180334)]"
  run_eligible
  assert_not_merged_by_error
}

@test "a check list that is not JSON ends in an error" {
  checks_sequence 'no checks reported'
  run_eligible
  assert_not_merged_by_error
}

@test "an empty response from gh pr checks ends in an error" {
  checks_sequence ''
  run_eligible
  assert_not_merged_by_error
}
