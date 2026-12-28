# dependabot-auto-merge

A reusable GitHub Actions workflow that merges an eligible Dependabot pull request once every check observed on it has passed.

## Setup

Add a caller workflow such as `.github/workflows/dependabot-auto-merge.yml` to the repository:

```yaml
name: Dependabot auto-merge

on:
  pull_request:

permissions:
  contents: write
  pull-requests: write
  checks: read
  statuses: read

jobs:
  auto-merge:
    uses: maro114510/dependabot-auto-merge/.github/workflows/auto-merge.yml@<commit> # vX.Y.Z
    with:
      merge-method: squash
      wait-minutes: 20
```

- Replace `<commit>` with the full commit SHA of a release, and `vX.Y.Z` with that release's version.
- `merge-method` is `squash`, `merge`, or `rebase`, and defaults to `squash`.
- `wait-minutes` is how long to wait for the checks, from 1 to 25, and defaults to 20.
- Any other value for either input fails the run.

### Recommended: set `cooldown` in Dependabot

Set `cooldown` in the repository's `.github/dependabot.yml`, so that Dependabot proposes a release only after it has been public for a while. A release that is yanked or found to be malicious soon after publication then never reaches this workflow.

```yaml
cooldown:
  default-days: 7
```

## What is merged

The job runs only for pull requests created by `dependabot[bot]`. A pull request is merged only when all of the following hold.

| Condition | Detail |
|---|---|
| Update size | Every dependency in the pull request is a patch or minor update. |
| Stated versions | The commit messages state a `from X to Y` version pair for every dependency, and no pair changes the major version. |
| Released version | No dependency is updated to a Go pseudo-version. |
| Commits | Every commit is authored by `dependabot[bot]`, committed by GitHub, and has a verified signature. |
| Checks | Every check observed on the pull request, other than this job's own, is `pass` or `skipping`. |
| Head commit | The head commit is still the one in the triggering event, both while waiting and right before merging. |

### What is not merged

An ineligible pull request is left open with a notice, and the run succeeds. A person decides what to do with it.

- A major update, or an update whose type Dependabot does not report.
  - In a group, one such dependency leaves the whole pull request open.
- An update whose commit message names a new major version, whatever type Dependabot reports.
- An update whose versions cannot be read from the commit message, such as a change of a version requirement or of a commit hash.
- An update to a Go pseudo-version, whatever its form.
- A pull request with a commit that a human wrote, that is unsigned, or that was not made through GitHub.
- A pull request with a `fail` or `cancel` check.
- A pull request whose head commit changed after the triggering event.
- A pull request whose checks did not finish within `wait-minutes`.
- A pull request for which GitHub rejects the merge, for example because of branch rules or token permissions. The run ends with a warning.

## Known limitations

- Workflows triggered by `push` do not run after an auto-merge, because the merge is made with the workflow's `GITHUB_TOKEN`.
- A `skipping` check counts as passing.
- There is no retry after the deadline. A pull request still waiting for checks after `wait-minutes` stays open until the workflow runs again.
- Checks that are registered late cannot be waited for. The workflow judges the checks it sees at each poll.
- A pull request with no checks never merges.
- The versions are read from the wording of Dependabot's commit message. If Dependabot changes that wording, updates stay open until this workflow follows.
- A major update that both the declared type and the commit message describe as patch or minor is still merged.
