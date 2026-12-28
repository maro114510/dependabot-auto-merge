#!/usr/bin/env bash
# Decides whether a Dependabot pull request may proceed to auto-merge, and
# merges an eligible one once every check observed on it has passed.
#
# Input, from environment variables:
#   REPO                       owner/name of the repository
#   PR                         pull request number
#   UPDATED_DEPENDENCIES_JSON  the updated-dependencies-json output of dependabot/fetch-metadata
#   MERGE_METHOD               squash, merge, or rebase
#   WAIT_MINUTES               minutes to wait for the checks, from 1 to 25
#   EXPECTED_HEAD              head commit SHA of the pull request in the triggering event
#   CHECK_RUN_ID               check run ID of the job running this script
#   GH_TOKEN                   token that gh uses to read and merge the pull request
#
# Writes eligible=true or eligible=false to $GITHUB_OUTPUT when it is set.
# An ineligible pull request, or one left open while waiting, ends with a
# notice and exit 0; a rejected merge ends with a warning and exit 0; malformed
# input or an API failure ends with an error and a non-zero exit.
set -euo pipefail

fail() {
  echo "::error::$1"
  exit 1
}

left_open() {
  echo "::notice::$1; leaving the pull request open."
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "eligible=false" >>"$GITHUB_OUTPUT"
  fi
  exit 0
}

not_merged() {
  echo "::notice::$1; leaving the pull request open."
  exit 0
}

repo="${REPO:-}"
pr="${PR:-}"
dependencies="${UPDATED_DEPENDENCIES_JSON:-}"
merge_method="${MERGE_METHOD:-}"
wait_minutes="${WAIT_MINUTES:-}"
expected_head="${EXPECTED_HEAD:-}"
check_run_id="${CHECK_RUN_ID:-}"

[[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || fail "REPO must be owner/name"
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || fail "PR must be a pull request number"
[[ -n "$dependencies" ]] || fail "UPDATED_DEPENDENCIES_JSON is empty"
[[ "$merge_method" =~ ^(squash|merge|rebase)$ ]] || fail "MERGE_METHOD must be squash, merge, or rebase"
[[ "$wait_minutes" =~ ^([1-9]|1[0-9]|2[0-5])$ ]] || fail "WAIT_MINUTES must be a whole number from 1 to 25"
[[ "$expected_head" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || fail "EXPECTED_HEAD must be a commit SHA"
[[ "$check_run_id" =~ ^[1-9][0-9]*$ ]] || fail "CHECK_RUN_ID must be the check run ID of this job"

# The update type is judged per dependency: the group-level update type ignores
# a dependency that has none.
jq -e 'type == "array" and length > 0 and all(.[];
    type == "object"
    and (.dependencyName | type) == "string" and (.dependencyName | length) > 0
    and (.updateType | type) == "string"
    and (.newVersion | type) == "string" and (.newVersion | length) > 0)' \
  <<<"$dependencies" >/dev/null 2>&1 \
  || fail "UPDATED_DEPENDENCIES_JSON must be a non-empty array of dependencies with dependencyName, updateType, and newVersion"

jq -e 'all(.[];
    .updateType == "version-update:semver-patch"
    or .updateType == "version-update:semver-minor")' \
  <<<"$dependencies" >/dev/null \
  || left_open "Not every dependency is a patch or minor update"

# A Go pseudo-version ends in a separator, a 14-digit timestamp, a hyphen, and
# a 12-character commit hash, optionally followed by +incompatible.
jq -e 'any(.[]; .newVersion | test("[-.][0-9]{14}-[0-9A-Za-z]{12}(\\+incompatible)?$"))' \
  <<<"$dependencies" >/dev/null \
  && left_open "A dependency is updated to a Go pseudo-version"

pages="$(gh api --paginate "repos/${repo}/pulls/${pr}/commits?per_page=100")" \
  || fail "Unable to read the commits of pull request ${pr}"
commits="$(jq -c -s 'add' <<<"$pages" 2>/dev/null)" \
  || fail "The commits API returned malformed data"

jq -e 'type == "array" and length > 0 and all(.[];
    (.commit.verification.verified | type) == "boolean" and (.commit.message | type) == "string")' \
  <<<"$commits" >/dev/null 2>&1 \
  || fail "The commits API returned no commits or malformed commits"

# author.login and committer.login are the GitHub users the commit's emails
# resolve to; committer web-flow is how GitHub signs a commit Dependabot made.
jq -e 'all(.[];
    .author.login == "dependabot[bot]"
    and .committer.login == "web-flow"
    and .commit.verification.verified == true)' \
  <<<"$commits" >/dev/null \
  || left_open "Not every commit is a verified commit by dependabot[bot]"

# The declared update type and newVersion can both be wrong while the text of
# the same message names another major version, so the text is judged too.
# A line that should state versions but does not becomes an empty entry.
stated="$(jq -c '[.[].commit.message | split("\n")[] | rtrimstr("\r")
    | if startswith("Updates `") then
        [capture("^Updates `(?<name>[^`]+)` from (?<from>\\S+) to (?<to>\\S+)$")][0] // {}
      else
        capture("^Bumps (?:\\[(?<linked>[^\\]]+)\\]\\([^ ]*\\)|(?<plain>\\S+)) from (?<from>\\S+) to (?<to>\\S+?)\\.(?: |$)")
        | {name: (.linked // .plain), from, to}
      end]' <<<"$commits")" \
  || fail "Unable to read the versions in the commit messages of pull request ${pr}"

# The major version of each side; null when the side is not a version number.
majors="$(jq -c 'def major: [capture("^v?(?<major>[0-9]+)(?:[.+-]|$)").major][0];
    map({name, from: (.from // "" | major), to: (.to // "" | major)})' <<<"$stated")" \
  || fail "Unable to compare the versions in the commit messages of pull request ${pr}"

jq -e 'any(.[]; .from != null and .to != null and .from != .to)' <<<"$majors" >/dev/null \
  && left_open "A commit message names a new major version"

# Each dependency needs a line of its own, or its versions were never compared.
jq -e --argjson dependencies "$dependencies" '. as $stated
    | all(.[]; .from != null and .to != null)
    and ($dependencies | group_by(.dependencyName) | all(.[];
      .[0].dependencyName as $name
      | length <= ([$stated[] | select(.name == $name)] | length)))' \
  <<<"$majors" >/dev/null \
  || left_open "The versions of every dependency cannot be read from the commit messages"

echo "Every dependency is a patch or minor update to a released version, and every commit is by dependabot[bot]."
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "eligible=true" >>"$GITHUB_OUTPUT"
fi

# A push after the triggering event starts a run of its own for the new head.
require_unchanged_head() {
  local view head
  view="$(gh pr view "$pr" --repo "$repo" --json headRefOid)" \
    || fail "Unable to read the head commit of pull request ${pr}"
  head="$(jq -r '.headRefOid | strings' <<<"$view" 2>/dev/null)" || head=""
  [[ -n "$head" ]] || fail "gh pr view returned no head commit"
  [[ "$head" == "$expected_head" ]] \
    || not_merged "The head commit changed from ${expected_head} to ${head}"
}

deadline=$(( $(date +%s) + wait_minutes * 60 ))
while :; do
  require_unchanged_head

  # gh pr checks exits non-zero while a check is pending or has failed, even
  # when it prints a valid check list, so only its output is judged.
  raw="$(gh pr checks "$pr" --repo "$repo" --json bucket,link,name)" || :
  # A job's own check links to /job/<check run ID>; a Checks API run links to
  # /runs/<id>, whose ID may equal a job's, so only the /job/ form is excluded.
  checks="$(jq -c --arg own "/job/${check_run_id}" '
      if type == "array" and all(.[]; type == "object"
          and (.bucket | type) == "string" and (.link | type) == "string")
      then [.[] | select(.link | endswith($own) | not)]
      else error("not a check list") end' <<<"$raw" 2>/dev/null)" || checks=""
  [[ -n "$checks" ]] || fail "gh pr checks returned no valid check list"

  jq -e 'any(.[]; .bucket == "fail" or .bucket == "cancel")' <<<"$checks" >/dev/null \
    && not_merged "A check failed or was cancelled"
  jq -e 'all(.[]; .bucket == "pass" or .bucket == "skipping" or .bucket == "pending")' <<<"$checks" >/dev/null \
    || fail "A check is in a state gh pr checks does not document"

  # With no check but this job's own, nothing has shown the update works yet.
  if jq -e 'length > 0 and all(.[]; .bucket == "pass" or .bucket == "skipping")' <<<"$checks" >/dev/null; then
    require_unchanged_head
    if gh pr merge "$pr" --repo "$repo" "--${merge_method}" --match-head-commit "$expected_head"; then
      echo "Every observed check passed; merged pull request ${pr}."
    else
      echo "::warning::The merge of pull request ${pr} was rejected; check the token permissions and the branch rules."
    fi
    exit 0
  fi

  (( $(date +%s) < deadline )) \
    || not_merged "The checks did not finish within ${wait_minutes} minutes"
  sleep 20
done
