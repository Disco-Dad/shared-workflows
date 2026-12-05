# shared-workflows

Reusable GitHub Actions workflows for Disco-Dad projects: security scanning, Python and
Node checks, Fly and Cloudflare deploys, and Dependabot auto-merge.

Callers pin a workflow by commit SHA with the version as a comment, and Dependabot proposes
updates:

```yaml
uses: Disco-Dad/shared-workflows/.github/workflows/security.yml@<sha> # v1.0.0
```

This repo is public because private reusable workflows cannot be called across owners. It
contains no secrets.

The `/new-project` skill that used to live here is now in the private `Disco-Dad/home` repo.

## Dependabot auto-merge

Use `dependabot-auto-merge.yml` only where CI is a required check on the default branch
and GitHub auto-merge and squash merging are enabled. Limit every Dependabot group to
minor and patch updates and set a cooldown of at least three days on every entry.
Dependabot security updates skip the cooldown. Repos that deploy on a push to the
default branch stay manual because merges using `GITHUB_TOKEN` do not start those
workflows.

The caller uses `pull_request_target` for `opened`, `reopened`, and `synchronize` and
grants `contents: write` and `pull-requests: write` to the calling job. Keep that caller
dedicated to auto-merge. The reusable workflow runs from trusted workflow code without
checking out a branch. It checks same-repository Dependabot PRs targeting the default
branch. Metadata verification runs with read-only pull request access.

The pinned metadata action derives update information from the first PR commit, so the
workflow requires a single verified Dependabot commit matching the event head. Every
entry in `updated-dependencies-json` must report `version-update:semver-minor` or
`version-update:semver-patch`. Other updates stay manual. The merge job checks the
current base and head before requesting auto-merge, and GitHub enforces the required
checks.

Run the policy fixtures locally with `ruby tests/dependabot-auto-merge.test.rb`.
