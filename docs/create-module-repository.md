# Create Module Repository

Provisions a complete, standards-compliant VirtoCommerce module repository from scratch.

## What it does

1. **Validates inputs** — checks module name format (PascalCase) and version syntax (x.y.z) before requesting approval.
2. **Checks for conflicts** — verifies that neither the GitHub repository nor the SonarCloud project already exist.
3. **Requests approval** — pauses for a designated reviewer via the `module-repository-management` environment gate.
4. **Generates module code** using the selected [vc-cli-module-template](https://github.com/VirtoCommerce/vc-cli-module-template), before anything is created, so a template failure leaves nothing behind.
5. **Creates the GitHub repository** with the computed name `vc-module-{kebab}` and the requested visibility.
6. **Configures the repository**: merge strategy (squash-only), Actions permissions (`allowed_actions=all`), team permissions, branch structure (`main` + `dev`), and branch protection rules.
   - Private repos only: copies the org secrets `REPO_TOKEN` and `BLOB_TOKEN` into repository secrets, and the org variable `BLOB_URL` into a repository variable. On GitHub Free a private repository can't read org secrets or variables, and the module workflows need these (`module-ci.yml` passes `vars.BLOB_URL` to `publish-blob-release`). To refresh these copies in existing private modules (after rotating an org secret, or when a copy has expired), run `Sync private module secrets` (`sync-private-module-secrets.yml`): it starts as a dry run and syncs the repos in `private-module-repos.json`, or a subset of them. It copies `REPO_TOKEN` and `BLOB_TOKEN` by default, or the org secrets ticked among its inputs (any secret other than these two only to the repos named in its `repos` input); if any of them is not an org secret available to the workflow, the run fails before writing anything. To offer another org secret, add it to the workflow as described at its top.
   - Registers a `pull_request` webhook pointing at the automation Logic App (skipped when `MODULE_PR_WEBHOOK_URL` is not set).
7. **Wires up CI/CD**: copies workflow templates (`module-ci.yml`, `release.yml`, `publish-nugets.yml`, `module-release-hotfix.yml`), writes the cloud deployment config, and commits them with the generated code.
8. **Provisions SonarCloud** (public repos only): creates and binds the project to GitHub, grants project-level admin to the token user, disables Automatic Analysis, and sets the New Code definition to "Previous version".
9. **Tags the repository** with custom properties (template, module ID, creator, creation time, workflow run link).
10. **Registers** the new repository in `module-repos.json` (the repos `deploy-module-workflows.yml` deploys to) and, for a private repo, in `private-module-repos.json` (the repos `sync-private-module-secrets.yml` keeps the secret copies of).
11. **Rolls back** GitHub and SonarCloud resources automatically on failure.

## Prerequisites

### GitHub App

All GitHub API calls and git operations use installation tokens of an org-owned GitHub App. Each step gets the narrowest token for its work, and steps that run third-party code (template install, code generation) get none: one with Administration on the org's repositories only checks for and creates the repository, one scoped to the new repository configures and pushes it, one with Contents on this repository registers it in `module-repos.json`, and a fresh one does the rollback. Not a personal access token: the org restricts repository creation for members, so a member's PAT gets `Resource not accessible by personal access token (createRepository)`. The restriction does not apply to an app installed on the org. `sync-private-module-secrets.yml` uses the same app, with its token narrowed to repository secrets.

To set it up (an org owner does this once):

1. **Create the app.** Org settings → Developer settings → GitHub Apps → New GitHub App. Owned by the org, so it does not depend on one person's account.
   - GitHub App name: e.g. `vc-module-repo-management`.
   - Homepage URL: `https://github.com/VirtoCommerce/.github`.
   - Webhook: clear **Active**. The app receives no events.
   - Where can this GitHub App be installed: **Only on this account**.
2. **Set the permissions.** Everything else stays at No access.

   | Permission | Access | Used for |
   |------------|--------|----------|
   | Repository → Administration | Read and write | Create the repo, settings, Actions permissions, default branch, branch protection, team access, rollback delete |
   | Repository → Contents | Read and write | Push `main` and `dev` to the new repo; push `module-repos.json` to this repo |
   | Repository → Workflows | Read and write | Push the files under `.github/workflows` of the new repo |
   | Repository → Secrets | Read and write | Private repos: copy `REPO_TOKEN`, `BLOB_TOKEN`; `sync-private-module-secrets.yml`: copy org secrets, and confirm that this repository holds no secret of the name it copies |
   | Repository → Variables | Read and write | Private repos: copy `BLOB_URL` |
   | Repository → Webhooks | Read and write | Register the pull request webhook |
   | Repository → Custom properties | Read and write | Set the repository custom properties |
   | Repository → Metadata | Read-only | Mandatory |
   | Repository → Environments | Read-only | `sync-private-module-secrets.yml`: confirm that the environment holds no secret of the name it copies |
   | Organization → Secrets | Read-only | `sync-private-module-secrets.yml`: confirm that each secret it copies is an org secret |
   | Organization → Members | Read-only | Grant the `platform`, `virto-commerce`, `virto-operations` teams access to the new repo (with Administration write on the repo) |

3. **Create the app**, then on its page note the **Client ID** and, under Private keys, **Generate a private key** (a `.pem` file downloads).
4. **Install the app** on the org: the app's page → Install App → VirtoCommerce → **All repositories**. All, not selected ones: the token must reach the repository the workflow is about to create.
5. **Store the credentials in the environment.** Settings of this repository → Environments → `module-repository-management`:
   - Environment variable `MODULE_REPO_MGMT_APP_CLIENT_ID`: the Client ID.
   - Environment secret `MODULE_REPO_MGMT_APP_PRIVATE_KEY`: the whole content of the `.pem` file, including the `BEGIN`/`END` lines.

   Then delete the downloaded `.pem` file.
6. **Let the app push to `main` of this repository.** The workflow commits the new repo to `module-repos.json` on `main`, which a ruleset protects. Settings → Rules → Rulesets → the ruleset on `main` → Bypass list → Add bypass → the app. Without it the registration step only warns, and the repo has to be added to `module-repos.json` by hand.
7. **Check it.** Run `Sync private module secrets` with the default dry run: it reads every repo in `private-module-repos.json` with an app token, so a missing installation, a wrong Client ID or key, or an installation on selected repositories only fails there. It does not check the permissions the create workflow needs: compare the app's permissions with the table above. The first module creation checks the rest; if a step after the repository is created fails, the workflow deletes the repository.
8. **Retire the PAT.** Once a module has been created with the app, delete the `MODULE_REPO_MGMT_TOKEN` secret and revoke the token.

### Secrets (Settings → Secrets and variables → Actions → Secrets)

| Secret | Description |
|--------|-------------|
| `MODULE_REPO_MGMT_APP_PRIVATE_KEY` | Environment secret of `module-repository-management`: the private key of the GitHub App (see above). |
| `REPO_TOKEN`, `BLOB_TOKEN` | Org secrets, read by this workflow and copied into private module repos. Their org access policy must include the `.github` repository. |
| `SONARCLOUD_TOKEN` | SonarCloud user token with `Administer` permission on the organization. The workflow self-grants project-level admin after provisioning, so the token does not need to belong to the org owner. Required for public repos. |
| `MODULE_PR_WEBHOOK_URL` | Full URL (including the `sig` signature) of the pull-request automation Logic App. Registered as a `pull_request` webhook on the new repo. Optional — the webhook step is skipped if this secret is not set. |

### Variables (Settings → Secrets and variables → Actions → Variables)

| Variable | Description |
|----------|-------------|
| `MODULE_REPO_MGMT_APP_CLIENT_ID` | Environment variable of `module-repository-management`: the Client ID of the GitHub App (see above). |
| `SONAR_ORG_KEY` | SonarCloud organization key (e.g. `virtocommerce`). Not sensitive — stored as a variable, not a secret. |
| `BLOB_URL` | Org variable, the blob container module packages are uploaded to (`https://vc3prerelease.blob.core.windows.net/packages`). Copied into private module repos. |

### GitHub Environment

Create an environment named **`module-repository-management`** and add required reviewers:
`Settings → Environments → New environment → module-repository-management → Required reviewers`

It holds the GitHub App credentials, so only a run a reviewer approves can mint the app token.

### Org custom properties

The following custom property schemas must be pre-defined in the organization before running the workflow:
`Settings → Custom properties → New property`

| Property name | Type | Required |
|---------------|------|----------|
| `module-template` | string | yes |
| `module-id` | string | yes |
| `platform-version` | string | yes |
| `created-by` | string | yes |
| `created-at` | string | yes |
| `workflow-run` | string | yes |
| `sonar-key` | string | only for public repos |

> Property tagging uses `continue-on-error: true` — a missing schema will not fail the workflow, but the properties will not be set.

## Inputs

| Input | Required | Default | Description |
|-------|----------|---------|-------------|
| `moduleName` | yes | — | PascalCase name (e.g. `News`, `NewsArticle`). Repository name is derived automatically as `vc-module-{kebab}`. |
| `template` | no | `vc-module-dba` | Code template: `vc-module-dba`, `vc-module-dba-xapi`, or `vc-module-xapi`. |
| `companyName` | no | `VirtoCommerce` | Namespace prefix used in generated code. |
| `author` | no | `VirtoCommerce` | Author name used in generated code. |
| `moduleVersion` | no | — | Initial module version (x.y.z). |
| `platformVersion` | no | — | Target platform version (x.y.z). |
| `coreVersion` | no | — | Target core module version (x.y.z). Used for `vc-module-dba` / `vc-module-dba-xapi` templates. |
| `xapiVersion` | no | — | Target XAPI module version (x.y.z). Used for `vc-module-xapi` / `vc-module-dba-xapi` templates. |
| `templateVersion` | no | latest | Pin the `VirtoCommerce.Module.Template` NuGet version. Leave empty to use the latest. |
| `visibility` | no | `public` | Repository visibility: `public` or `private`. SonarCloud setup is skipped for private repos. |

## Rollback

If any step after repository creation fails, the workflow automatically:
- Deletes the GitHub repository (if it was created in this run, including when the create call failed but the repository exists afterwards, e.g. a lost response). It uses a freshly minted token, so this works however long the run took.
- Deletes the SonarCloud project (if it was created in this run).

Steps marked `continue-on-error: true` (custom properties, deploy-workflow registration) do not trigger rollback — they emit a warning annotation instead.
