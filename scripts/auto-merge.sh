#!/usr/bin/env bash
# Decides whether a Dependabot pull request may proceed to auto-merge.
#
# Input, from environment variables:
#   REPO                       owner/name of the repository
#   PR                         pull request number
#   UPDATED_DEPENDENCIES_JSON  the updated-dependencies-json output of dependabot/fetch-metadata
#   GH_TOKEN                   token that gh uses to read the pull request commits
#
# Writes eligible=true or eligible=false to $GITHUB_OUTPUT when it is set.
# An ineligible pull request ends with a notice and exit 0; malformed input or
# an API failure ends with an error and a non-zero exit.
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

repo="${REPO:-}"
pr="${PR:-}"
dependencies="${UPDATED_DEPENDENCIES_JSON:-}"

[[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || fail "REPO must be owner/name"
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || fail "PR must be a pull request number"
[[ -n "$dependencies" ]] || fail "UPDATED_DEPENDENCIES_JSON is empty"

# The update type is judged per dependency: the group-level update type ignores
# a dependency that has none.
jq -e 'type == "array" and length > 0 and all(.[];
    type == "object"
    and (.updateType | type) == "string"
    and (.newVersion | type) == "string" and (.newVersion | length) > 0)' \
  <<<"$dependencies" >/dev/null 2>&1 \
  || fail "UPDATED_DEPENDENCIES_JSON must be a non-empty array of dependencies with updateType and newVersion"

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

jq -e 'type == "array" and length > 0 and all(.[]; (.commit.verification.verified | type) == "boolean")' \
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

echo "Every dependency is a patch or minor update to a released version, and every commit is by dependabot[bot]."
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "eligible=true" >>"$GITHUB_OUTPUT"
fi
