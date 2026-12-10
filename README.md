# dependabot-auto-merge

A reusable GitHub Actions workflow that merges a Dependabot pull request once every check observed on it has passed.

GitHub's native auto-merge waits only for required checks. This workflow waits for every check it can observe on the pull request, and merges only updates whose size can be judged.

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
  - Pin to a commit, not a tag, so the code that runs cannot move under you.
  - The workflow runs `scripts/auto-merge.sh` from the commit you pin.
- The caller triggers on `pull_request`, not `pull_request_target`. The workflow never checks out the pull request's code.
- Each permission is used as follows.

  | Permission | Used for |
  |---|---|
  | `contents: write` | Merging the pull request |
  | `pull-requests: write` | Merging the pull request and reading its commits |
  | `checks: read` | Reading the check runs on the pull request |
  | `statuses: read` | Reading the commit statuses on the pull request |

### Inputs

| Input | Default | Meaning |
|---|---|---|
| `merge-method` | `squash` | `squash`, `merge`, or `rebase`. Any other value fails the run. |
| `wait-minutes` | `20` | How long to wait for the checks, from 1 to 25. Any other value fails the run. |

### Recommended: set `cooldown` in Dependabot

Set `cooldown` in the repository's `.github/dependabot.yml`, so that Dependabot proposes a release only after it has been public for a while. A release that is yanked or found to be malicious soon after publication then never reaches this workflow.

```yaml
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    cooldown:
      default-days: 7
```

## What is merged

The job runs only for pull requests created by `dependabot[bot]`. A pull request is merged only when all of the following hold.

| Condition | Detail |
|---|---|
| Update size | Every dependency in the pull request is a patch or minor update. |
| Released version | No dependency is updated to a Go pseudo-version. |
| Commits | Every commit is authored by `dependabot[bot]`, committed by GitHub, and has a verified signature. |
| Checks | Every check observed on the pull request, other than this job's own, is `pass` or `skipping`. |
| Head commit | The head commit is still the one in the triggering event, both while waiting and right before merging. |

### What is not merged

An ineligible pull request is left open with a notice, and the run succeeds. A person decides what to do with it.

- A major update, or an update whose type Dependabot does not report.
  - In a group, one such dependency leaves the whole pull request open.
- An update to a Go pseudo-version, whatever its form.
- A pull request with a commit that a human wrote, that is unsigned, or that was not made through GitHub.
- A pull request with a `fail` or `cancel` check.
- A pull request whose head commit changed after the triggering event.
- A pull request whose checks did not finish within `wait-minutes`.
- A pull request for which GitHub rejects the merge, for example because of branch rules or token permissions. The run ends with a warning.

Malformed input or a failed API call fails the run with an error.

## Known limitations

- Workflows triggered by `push` do not run after an auto-merge.
  - The merge is made with the workflow's `GITHUB_TOKEN`, and GitHub does not start new workflow runs from events caused by that token.
  - Run anything that must follow a merge, such as a release, by another trigger.
- A `skipping` check counts as passing.
- There is no retry after the deadline.
  - A pull request still waiting for checks after `wait-minutes` stays open.
  - Re-run the workflow, or comment `@dependabot rebase` on the pull request, to try again.
- Checks that are registered late cannot be waited for.
  - The workflow judges the checks it sees at each poll, so a check that appears after the last poll is not taken into account.
- A pull request with no checks never merges.
  - With no check besides this job's own, nothing has shown that the update works.
