# Virto Commerce Workflows

Default workflow templates and reusable workflows for VirtoCommerce platform/modules.

## Pull request approval

The `main` branch is protected by the ruleset `main: require approval from github-workflows-reviewers`. Every PR needs one approval from the reviewers team before it can be merged. Direct pushes, force pushes and deleting `main` are blocked. Repository admins and organization owners can bypass all of these rules.

- [`@VirtoCommerce/github-workflows-reviewers`](https://github.com/orgs/VirtoCommerce/teams/github-workflows-reviewers): approvals from this team are the ones that count. Add the people who should review and approve changes to this repository. GitHub does not let an author approve their own PR, so the team needs at least two active members.
- [`@VirtoCommerce/github-workflows-maintainers`](https://github.com/orgs/VirtoCommerce/teams/github-workflows-maintainers): members can merge a PR without approval ("Merge without waiting for requirements"). This applies only to merging PRs: they still cannot push to `main` directly or force push. Add someone only while they are the only person maintaining the repository and nobody else can approve their PRs. Remove them once a second reviewer is available.

## Workflow templates

Actual workflow templates are located in `workflow-templates` folder.

Module workflow templates include:

- module-ci.yml - VirtoCommerce Module CI workflow template.
- module-release-hotfix.yml - VirtoCommerce Module release hotfix workflow template.
- release.yml - VirtoCommerce Release workflow template.
- publish-nugets.yml VirtoCommerce nugets publish workflow template.

Platform workflow templates moved to the vc-platform repository:

- platform-ci.yml - VirtoCommerce Platform CI workflow template.
- platform-release-hotfix.yml - VirtoCommerce Platform release hotfix workflow template.
- release.yml - VirtoCommerce Release workflow template.
- publish-nugets.yml - VirtoCommerce nugets publish workflow template.

`Note` release.yml and publish-nugets.yml used for both VirtoCommerce modules and platform.

## Update workflow templates

To update workflow templates:

- Update template in `workflow-templates` folder.
- Increment version in a template.
- Add a version tag for releases of your workflows.
- Bump default version for module workflows in deploy-module-workflows.yml

 ```git
    git tag -a -m "My template release" v3.800.0
    git push --follow-tags
 ```

- Run `Deploy Module workflows` to update workflows in modules or `Deploy Platform workflows` to update workflows in platform.

![Deploy workflows](docs/media/deploy-workflows.png)

- Specify version tag in `Version to deploy` input parameter.

![Deploy workflows](docs/media/specify-version.png)

You can also use `main` as version tag to use latest version from the main branch for update.

- Update composable workflow versions in repositories:
  - vc-modules
  - vc-platform
  - vc-frontend


## Add new workflow templates

- Add new workflow template to `workflow-templates` folder as described in the [article](https://docs.github.com/en/actions/using-workflows/creating-starter-workflows-for-your-organization#creating-a-starter-workflow).
- Add new workflow file name to `TEMPLATES_LIST` environment variable in `deploy-module-workflows.yml`, `deploy-platform-workflows.yml` or both workflows for deploy new workflow to the repositories.

![Templates-list](docs/media/templates-list.png)

## Vulnerability exceptions

[`vulnerability-exceptions.json`](vulnerability-exceptions.json) is the one list of vulnerabilities the image scans of all repositories skip. `docker-image-vulnerability-process.yml` (vc-platform, vc-modules, the scheduled image scan) reads it from `main`, so a merged entry applies at once, without a release; a caller's own `vulnerabilitySkipList` still adds to it.

```json
"CVE-2026-32933": {
  "reason": "why the finding does not apply or is accepted",
  "expires": "2027-01-19",
  "aliases": ["GHSA-rvv3-g6hj-g44x"],
  "ticket": "VCST-4911",
  "repositories": ["VirtoCommerce/vc-modules"],
  "images": ["*virtostart/platform*"]
}
```

- `reason` and `expires` (`yyyy-MM-dd`, the last day it applies) are required; an entry without them is not applied, and after `expires` the finding is reported again.
- `repositories` (optional): masks of the repository that runs the scan. The scheduled image scan runs in `VirtoCommerce/.github`, so that mask covers all of its images.
- `images` (optional): masks of the scanned image, with or without its tag.
- `ticket` (optional): the Jira key that tracks the exception.
- The entry applies where a `repositories` or an `images` mask matches; with neither, everywhere. One entry per advisory lists all its places.
- The key is the ID Trivy reports; `aliases` (optional) lists the other IDs of the same advisory (`GHSA-…` of a `CVE-…`), skipped along with it.

A platform fix needs no exception. A module's `deps.json` keeps the package versions the module was built against, but for every managed assembly in its own `deps.json` the platform loads its own copy for all modules. So `docker-image-vulnerability-process.yml` drops a finding in a module's `deps.json` when the platform in the same image has that package in a version the vulnerability does not affect; the run summary lists what it dropped. It does so only for managed packages named like their assembly (the prefix list is in the step); a package with native assets is loaded per module, so its findings stay.

## Secret alert tickets

[`secret-alert-tickets.yml`](.github/workflows/secret-alert-tickets.yml) reads the open GitHub secret alerts of the public repositories once a day and reports the ones whose key is active or could not be checked in one Jira ticket ([VCST-7416](https://virtocommerce.atlassian.net/browse/VCST-7416)). The rules are in the header of [`Publish-SecretAlertTickets.ps1`](scripts/Publish-SecretAlertTickets.ps1).

The logs here are public, so the steps print only fixed texts such as `Finished.` or `Failed.`. Keep it that way: no repository names, alert or ticket numbers, counts or error texts in logs, step outputs, run summaries, comments or tests.

**Setup** (by a repository admin and an organization owner)

- GitHub App: repository permission **Secret scanning alerts: read** (metadata: read comes with it) and nothing else, no webhook, installed on selected repositories: the public ones. A new public repository has to be added to the installation.
- Environment `secret-alerts`: deployment branches and tags limited to a rule of type **branch** for `main`, no reviewers (the run is daily). Create it with this rule before merging the workflow and before adding the secrets: GitHub creates a missing environment on the first run, without any rules. Whoever can push to `main` can read the secrets, so they depend on the ruleset above too.
- In the environment, not in the repository: variable `SECRET_ALERTS_APP_CLIENT_ID`; secret `SECRET_ALERTS_APP_PRIVATE_KEY`.
- Organization secrets `JIRA_USER` (the account's email) and `JIRA_TOKEN`, shared with the image scan. Secrets with these names in the repository or the environment would replace them without a warning.
- Jira account: a service account that nobody edits tickets with, because the script takes edits by its own account for its own. It has to browse, create, edit, assign and comment on issues of the project, and put them in a sprint; the image scan also moves its tickets to Done or Cancelled. Its API token needs the scopes `read:jira-user`, `read:jira-work`, `write:jira-work` and `read:sprint:jira-software`.
- `TEAMS_WEBHOOK_URL` and `TEAMS_MENTIONS` stay in the repository: other workflows that post to Teams use them too.

**When a run fails**, the Teams message says what it was doing, with the HTTP status if there is one. `failed while signing in to Jira (HTTP 401)` is an expired Jira token, or one without the right scopes. A run also fails when it can read the alerts of no repository, because that would look the same as having no alerts. For the rest, run it locally, where the output is not public:

```powershell
$env:GH_TOKEN = gh auth token
$env:JIRA_USER = Read-Host 'Jira email'
$env:JIRA_TOKEN = Read-Host 'Jira API token' -MaskInput
./scripts/Publish-SecretAlertTickets.ps1 -DryRun
Remove-Item Env:GH_TOKEN, Env:JIRA_USER, Env:JIRA_TOKEN
```

This needs access to the organization's secret alerts (owner or security manager) and changes nothing. The Jira token has to be one with scopes, the three `read` ones above. Without the two Jira lines it does not read Jira, so it shows every alert as new. It uses your own access and does not write, so for a failure while creating or updating a ticket check the permissions of the job's Jira account, and for one while reading alerts the installation of the GitHub App. Tests: `Invoke-Pester ./scripts`; [`check-scripts.yml`](.github/workflows/check-scripts.yml) runs them on pull requests.

## Supply-chain security: pinned third-party actions

Every third-party `uses:` reference in this repo (anything not under `VirtoCommerce/*`) is pinned to a full 40-character commit SHA with a trailing `# tag` comment, per the [GitHub Actions hardening guide](https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions#using-third-party-actions). Tags are mutable; SHAs are not.

```yaml
# Correct
uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6

# Rejected by CI
uses: actions/checkout@v6
```

This applies to both reusable workflows in `.github/workflows/` and starter workflows in `workflow-templates/` (the latter inherit pinned SHAs when copied into module repos).

**How updates happen**

- **Dependabot** (`.github/dependabot.yml`) scans `.github/workflows/`, `workflow-templates/` and every `actions/*/action.y(a)ml` weekly and opens grouped PRs bumping SHA + trailing comment when upstream cuts a new tag.
- **Security autofixes** (`.github/workflows/auto-update-templates.yml`) runs Mondays 08:00 UTC, applies `zizmor --fix=all` to workflows, templates and actions, and opens a PR with the fixes for review. Pin bumps are left to Dependabot.
- **Pin-check CI** (`.github/workflows/pin-check.yml`) runs `pinact run -check` on every PR that touches workflows or templates. PRs with unpinned third-party `uses:` lines fail.
- **Scope** is configured in [`.pinact.yaml`](.pinact.yaml) — `VirtoCommerce/*` is intentionally ignored (internal, not third-party).
- **`deprecated/`** is out of scope for all of the above: retired workflows there get no pin bumps, autofixes or pin checks. See [deprecated/README.md](deprecated/README.md).

**For contributors**

- When adding a new third-party action, write the SHA, not the tag. Quick lookup:

  ```sh
  gh api repos/OWNER/REPO/commits/TAG --jq '.sha'
  ```

- `VirtoCommerce/vc-github-actions/<dir>@master` and `VirtoCommerce/.github/.../*.yml@vN.N.N` refs remain version-/branch-pinned as before.
- New module repos created via `create-module-repository.yml` inherit pinned templates but do not get their own Dependabot config — SHAs there will go stale unless the module repo adds one.
