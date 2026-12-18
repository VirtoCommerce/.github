---
name: image-vuln-fix
description: >
  Work a "[Vulnerability scan] N vulnerabilities in M image(s)" Jira ticket from the scheduled
  Trivy image scan through to Done: analyse which findings a rebuild closes, which need a
  Dockerfile change and which need application code (then draft a ticket for the dev team),
  get the fixed images built, deliver them to the environments (vc-deploy-dev tag commits or
  floating-tag rebuilds plus restarts), and verify with a dry-run and a full re-scan.
  Use when the user gives a VCST ticket labelled image-vulnerability-scan or a scan run URL
  and asks to analyse, fix or close it, or invokes /image-vuln-fix with a ticket key or URL.
---

Close an image-scan ticket. `$ARGUMENTS`: the Jira key or URL (`VCST-7373`); optionally a scan run URL. Without a key, take the newest open VCST ticket with label `image-vulnerability-scan`.

## Ground rules

- **Agree the plan before any action.** Section 1 is read-only analysis. It ends with the plan (section 1, step 6), and nothing in sections 2-4 starts until the user approves it. If the plan has to change later (a fix turns out to need code, a new image appears), say so and get the change approved before acting on it.
- **Every commit carries the scan ticket key** (`VCST-7373`), in every repository: Dockerfile fixes, version bumps, vc-deploy-dev tag updates. Put it in the subject (`<TICKET>: ...` or `(<TICKET>)` where the branch's convention puts the branch name first), and name the branch after it where you create one. A dev-team ticket for a code fix asks for the scan ticket key in its commits too, so every change made for one scan can be found by that key.
- **Ask little.** Apart from the plan approval, ask once per phase. Decide everything that has a sensible default yourself and say what you decided. Ask only for: OKs on outward actions (push, Jira ticket, PR), pipeline runs (below), and facts you cannot read (a digest from a run summary, whether an environment is still used). Batch them into one question with a numbered list the user can answer as "1, 3".
- **You never start, re-run or cancel a pipeline** (shared agent rules §1.12) and never restart an environment. For each one, hand the user the exact workflow link and inputs: `https://github.com/<owner>/<repo>/actions/workflows/<file>` + branch + inputs. Then wait for them to paste the run URLs. You can read runs, logs and artifacts freely.
- Commit and push only on an explicit OK for that branch; show the diff first. One question can cover several branches if each is listed.
- Jira: a comment, a transition or a new ticket only after the user OKs the exact text. No local paths in anything posted.
- Scratch files (artifacts, worktrees, pulled images) go to the session scratchpad; remove worktrees and pulled images when done.
- On Windows Git Bash, prefix `git show <ref>:<path>` with `MSYS_NO_PATHCONV=1`, or the path gets mangled.

## Models: cheap collection, strong analysis

Collection is mechanical and verbose; analysis is where mistakes cost. So:

- **Parsing is a script, not a model.** `summarize-scan.py` (next to this file) folds Trivy JSON into a few lines per image. Never read raw Trivy JSON into context.
- **Bulk collection goes to a Haiku subagent**: `Agent` with `model: "haiku"`, `subagent_type: "general-purpose"`. Give it the exact commands and the exact output format, and tell it to return only that output, no commentary. Use it for: downloading artifacts + running the script, listing registry versions for many packages, grepping all vc-deploy-dev branches, fetching several Dockerfiles. Run independent collectors in parallel in one message.
- **Analysis, decisions, Dockerfile/code edits, ticket and message texts stay in the main session** (the strong model). Don't hand a verdict to the Haiku agent; hand it facts to fetch.
- Single cheap lookups (one `gh api` call) are done inline: a subagent is not worth it.

## 1. Analyse the ticket

1. Read the ticket (`getJiraIssue`, cloudId `virtocommerce`, view `evidence`). It lists, per CVE: packages `installed -> fixed`, affected images with digests, the scan run link, and which CVEs are new since the previous ticket.
2. Haiku collector: download the scan run's artifacts and summarise them:
   ```
   gh run download <run-id> -R VirtoCommerce/.github -D <scratch>/scan
   python -I .claude/skills/image-vuln-fix/summarize-scan.py <scratch>/scan --pkg <pkg> ...
   ```
   The script prints per image: OS, creation date, `upgrade-at-build` (does the image's history contain `apk upgrade`/`apt-get upgrade`), source/revision labels, each vulnerability (`os` or `lang`, installed -> fixed). The ticket is the CVE list of record (the report drops exceptions and module findings the platform overrides); the artifacts give the details.
3. Find each image's source repository and build workflow (table in section 6; for others: `gh api orgs/VirtoCommerce/packages/container/<name> --jq .repository.full_name`, or the `source` label; ACR `ghcr.io/virtocommerce/*` repositories are a pull-through cache of ghcr).
4. Check for newer builds already published: `gh api "orgs/VirtoCommerce/packages/container/<name>/versions?per_page=8" --jq '.[] | select(.metadata.container.tags|length>0) | "\(.created_at[:16]) \(.name[7:19]) \(.metadata.container.tags|join(","))"'`. A newer build than the scanned one may already carry the fix (check with section 3's pull-and-query) and only needs delivering. Also look for open PRs in the source repo that already address the CVE (`gh pr list -R <repo> --search CVE-...`).
5. Classify each (CVE, image):
   - **Rebuild**: `os` package, fixed version exists, `upgrade-at-build: yes`, image created before the fix was published (a newer build of any image on the same OS release carrying the fixed version proves it is out). Most findings are this.
   - **Dockerfile**: `os` package, no upgrade step in the final stage (check the Dockerfile the workflow actually builds: `file:` in its build step, often not the one you'd guess), or a pinned base whose upgrade cannot reach the fix (EOL OS release: bump the base).
   - **Code**: `lang` package (npm, NuGet, ...) in the application itself: needs a dependency bump and functional testing, so a ticket for the dev team (section 2). A `lang` finding inside a base image's own tooling (npm bundled in node images) is a Dockerfile fix (remove or upgrade it), not code.
   - **No fix yet**: fixed version empty. Report it; nothing to do until upstream ships.
6. **Present the plan and stop for approval.** One compact table (image, CVE, class, action), then the plan for sections 2-4: the Dockerfile changes and PRs, the dev tickets to draft, the pipeline runs the user will start, the vc-deploy-dev branches and tags to change, the restarts, the scan runs. Put any open questions in the same message, as a numbered list. Wait for an explicit approval; the user may approve only part of it.

## 2. Fix

- **Rebuild**: nothing to change; it goes into section 3's run list.
- **Dockerfile**: edit in the source repo on a branch named after the scan ticket (`VCST-7373-<image>`), commit subject `<TICKET>: <what>`; add `RUN apk upgrade --no-cache` or `apt-get update && apt-get upgrade -y --no-install-recommends && rm -rf /var/lib/apt/lists/*` to the final stage (or bump the base). Commit, push and open a PR only on OK. If the image tag is derived from the version and a rebuild of the same commit would not be deployed (vc-self-demo's `vc-deploy-mcp` is such: `<version>-<sha>`), bump the patch version in the same PR.
- **Code**: draft a Jira ticket for the dev team, in the project of the source repo's team (ask once if unknown; default VCST), linked to the scan ticket. Summary: `<repo>: update <package> <from> -> <to> (<CVE ids>)`. Description: the CVEs with severity, the image(s) and where the package sits (path from the script), the fixed version, the breaking-change risk you found in the release notes, what to test, and a line asking to put the scan ticket key in the fix's commits and PR. Show the text, create on OK.

## 3. Build and deliver

**Build.** List the runs the user must start, one line each: repo, workflow link, branch, inputs, and why. Known quirks:
- A manual run of the same commit pushes **the same version tag with a new digest**: the tag in git and ArgoCD does not change, so nothing redeploys by itself.
- Storybook CI on manual dispatch skips `deploy-cloud`; vc-shell's `cd` job sets the same tag again. Either way the environment needs a restart.
- A floating tag (`linux-latest`, `dev-linux-latest`) moves with every build of its branch; a release tag (`3.5.0`) only on a release or a dispatch on the release branch (`master`).

**Verify each new image** before delivering (pull, query, remove):
```
docker pull -q <image>:<tag> >/dev/null
docker run --rm --entrypoint sh <image>:<tag> -c 'head -2 /etc/os-release; apk info -v 2>/dev/null | grep -E "^(<pkg>)-"; dpkg-query -W <pkg> 2>/dev/null'
docker rmi -f <image>:<tag> >/dev/null
```
Or, for builds with their own trivy-scan job (vc-modules), run `summarize-scan.py` on that job's artifact.

**Deliver.** Where each image runs is decided by vc-deploy-dev (each branch is one environment):
- Haiku collector: `git fetch --prune origin` in `../vc-deploy-dev`, then `git grep -n "<image-repo>" <every origin branch> --` and, for hits in `infra/environments.yml`, the `imageTag:` line after it. Return `branch | file | current tag`.
- The live tag is `imageTag` under the app in **`infra/environments.yml`** (applied by `deploy-infra.yml`, `vc-build CloudEnvUpdate`). Files like `mcp-onx/image.json` are stale leftovers: don't touch them (a change triggers their own old workflow).
- Environment branches: `vcst-*`, `virtostart`, `vcptcore-*`. Branches named after tickets (`VCST-1234-...`, `env-upgrade-...`, release-config branches) are old PR branches: list them, leave them.
- **Versioned tag pinned in the branch** (the chosen policy, 2026-12-18: no `*-latest` in environments, because a floating tag hides which image runs). Prepare the one-line change in a temporary worktree (`git worktree add --detach <scratch>/wt/<branch> origin/<branch>`), show all diffs together, push on OK per branch. Commit message: `<branch>: Update imageTag for <app> to <tag> (<TICKET>)` plus the attribution line. Before committing, re-fetch and check that `origin/<branch>` did not move. Pushes to these branches go through a ruleset bypass ("Bypassed rule violations"): expected for the user's account, but mention it. `deploy-infra.yml` auto-runs on push for `vcst-*` and `virtostart`; for `vcptcore-*` the user must dispatch it, so ask whether that environment is still used before preparing it.
- **Tag unchanged** (same-tag rebuild, floating tag): the user must restart the environment. Say which ones.
- After deploying, check the `Cloud infra deployment` run of each pushed branch: `gh run list -R VirtoCommerce/vc-deploy-dev -b <branch> -L 1`.

## 4. Verify with the scan

1. Ask for a **dry run** first: `https://github.com/VirtoCommerce/.github/actions/workflows/scheduled-image-vulnerability-scan.yml`, branch `main`, `dryRun: true`. It lists the images it would scan and writes nothing to Jira. Tags are in the `discover` log; **digests are only in the run summary**, which the API does not return, so ask the user to paste the summary table.
2. Compare each image's digest with the verified rebuilds. ghcr side: the floating tag resolves to the scanned digest. ACR side (`virtopaasregistrymain.azurecr.io/...`): the scanner takes the newest manifest in each repository; a pull-through copy refreshes only when some cluster pulls the new tag, so an old tag there (e.g. `alpha.30` after `alpha.31` was built) means "not delivered yet": fix the delivery, not the image.
3. When the dry run shows only fixed digests, ask for the full run. Its report job (`scripts/Publish-ImageScanReport.ps1`): a clean run moves the open ticket to Done and comments; the same CVEs or fewer: a comment and a rewritten ticket; a CVE the ticket does not list: a new ticket, the old one cancelled. Read the run's `report` job outcome and the ticket afterwards and report it.

## 5. Wrap up

- Clean up worktrees (`git worktree remove --force`, `git worktree prune`) and pulled images.
- Final message: per CVE, closed / pending (what blocks it) / handed to dev (ticket key).
- Offer a short team message (Teams: plain text, bare URLs, no markdown): what was found, what was rebuilt and delivered where, what is left, quirks worth knowing.

## 6. Known images (2026-12-18; re-check when a step surprises you)

```
Image                            Source repo / workflow             Notes
ghcr platform                    vc-platform release/CI             built with apt-get upgrade
ACR saas/platform                vc-modules                         dispatch on master gives a
                                 build-and-publish-image.yml        new <ver>-stable tag
ACR virtostart/platform          (find via history/labels)
ACR vcptcore/vc-deploy-mcp       vc-self-demo mcp/vc-deploy-mcp     tag <version>-<sha>: needs a
                                 deploy-mcp-image.yml               version bump PR to redeploy
ghcr vc-mcp-onx                  mcp-onx mcp-ci.yml, branch virto   root Dockerfile (server/ is
                                                                    unused); new alpha.N per run
ghcr vc-shell-storybook          vc-shell storybook-ci.yml, main    same tag on re-run; cd sets it
ghcr vc-theme-b2b-vue-storybook  vc-frontend storybook-ci.yml       dev: dev-linux-latest,
                                                                    master: release tag
ghcr vc-frontend-next-storybook  vc-frontend-next storybook-ci.yml  same as vc-frontend
```
All storybook Dockerfiles: `nginx:alpine-slim` + `apk upgrade --no-cache`, so a rebuild suffices.
Scan config: `.github/image-vulnerability-scan.json` (targets, `maxTagsPerMask`, floating tags).
