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

Close an image-scan ticket. `$ARGUMENTS`: the Jira key or URL (for example `VCST-7373`; called `<TICKET>` below); optionally a scan run URL. Without a key, take the newest open VCST ticket with label `image-vulnerability-scan`.

## Ground rules

- **Agree the plan before any action.** Section 1 is read-only analysis. It ends with the plan (section 1, step 6), and nothing in sections 2-4 starts until the user approves it. If the plan has to change later (a fix turns out to need code, a new image appears), say so and get the change approved before acting on it.
- **Every commit carries the scan ticket key** (`<TICKET>`, the key of the ticket being worked), in every repository: Dockerfile fixes, version bumps, vc-deploy-dev tag updates. Put it in the subject (`<TICKET>: ...` or `(<TICKET>)` where the branch's convention puts the branch name first), and name the branch after it where you create one. A dev-team ticket for a code fix asks for the scan ticket key in its commits too, so every change made for one scan can be found by that key.
- **Ask little.** Apart from the plan approval, ask once per phase. Decide everything that has a sensible default yourself and say what you decided. Ask only for: OKs on outward actions, pipeline runs (below), and facts you cannot read (a digest from a run summary, whether an environment is still used). Batch them into one question with a numbered list the user can answer as "1, 3".
- **Outward actions need an explicit OK** on what will go out: a commit or push (show the diff; one question may list several branches), a PR, a Jira comment, transition or ticket (show the exact text; no local paths in it).
- **You never start, re-run or cancel a pipeline** (shared agent rules §1.12) and never restart an environment. For each one, hand the user the exact workflow link and inputs: `https://github.com/<owner>/<repo>/actions/workflows/<file>` + branch + inputs. Then wait for them to paste the run URLs. You can read runs, logs and artifacts freely.
- Scratch files (artifacts, worktrees, pulled images) go to the session scratchpad.
- On Windows Git Bash, prefix `git show <ref>:<path>` with `MSYS_NO_PATHCONV=1`, or the path gets mangled.

## Models: cheap collection, strong analysis

Collection is mechanical and verbose; analysis is where mistakes cost. So:

- **Parsing is a script, not a model.** `summarize-scan.py` (next to this file) folds Trivy JSON into a few lines per image. Never read raw Trivy JSON into context.
- **Bulk collection goes to a Haiku subagent**: `Agent` with `model: "haiku"`, `subagent_type: "general-purpose"`. Give it the exact commands and the exact output format, and tell it to return only that output, no commentary. Use it for: downloading artifacts + running the script, listing registry versions for many packages, grepping all vc-deploy-dev branches, fetching several Dockerfiles. Run independent collectors in parallel in one message.
- **Analysis, decisions, Dockerfile/code edits, ticket and message texts stay in the main session** (the strong model). Don't hand a verdict to the Haiku agent; hand it facts to fetch.
- Single cheap lookups (one `gh api` call) are done inline: a subagent is not worth it.

## 1. Analyse the ticket

1. Read the ticket (`getJiraIssue`, cloudId `virtocommerce.atlassian.net`, view `evidence`). It lists, per CVE: packages `installed -> fixed`, affected images with digests, the scan run link, and which CVEs are new since the previous ticket.
2. Haiku collector: download the scan run's artifacts, summarise them, and produce the filtered CVE table the report job would write. `-DryRun` makes no Jira calls and needs no credentials; `GITHUB_REPOSITORY` makes the org exceptions apply as in CI; stdout past the first lines is the Jira payload, so cut it:
   ```
   gh run download <run-id> -R VirtoCommerce/.github -D <scratch>/scan
   python -I .claude/skills/image-vuln-fix/summarize-scan.py <scratch>/scan --pkg <pkg> ...
   GITHUB_REPOSITORY=VirtoCommerce/.github GITHUB_STEP_SUMMARY=<scratch>/report.md pwsh -NoProfile -File scripts/Publish-ImageScanReport.ps1 -ResultsPath <scratch>/scan -JiraProject VCST -DryRun | head -3
   grep '^| \[CVE' <scratch>/report.md
   ```
   The script's header says what each output field means (`upgrade-at-build`: `yes` / `old` / `no`). It exits 1 with an error when it found no Trivy result: tell the collector to return that error, not an empty answer. The report table and the ticket are the CVE list of record (exceptions and module findings the platform overrides are dropped); the summary gives the details.
3. Find each image's source repository and build workflow (table in section 6; for others: `gh api orgs/VirtoCommerce/packages/container/<name> --jq .repository.full_name`, or the `source` label; ACR `ghcr.io/virtocommerce/*` repositories are a pull-through cache of ghcr).
4. Check for newer builds already published: `gh api "orgs/VirtoCommerce/packages/container/<name>/versions?per_page=8" --jq '.[] | select(.metadata.container.tags|length>0) | "\(.created_at[:16]) \(.name[7:19]) \(.metadata.container.tags|join(","))"'`. A newer build than the scanned one may already carry the fix (check with section 3's pull-and-query) and only needs delivering. Also look for open PRs in the source repo that already address the CVE (`gh pr list -R <repo> --search CVE-...`). Steps 3-4 for all images go in one Bash loop or parallel calls, not one image at a time.
5. Classify each (CVE, image):
   - **Rebuild**: `os` package, fixed version exists, image created before the fix was published (a newer build of any image on the same OS release carrying the fixed version proves it is out), and a new build will run the upgrade step again. That holds for `upgrade-at-build: yes` when the build step has no layer cache (`cache-from`, a long-lived self-hosted builder); with a cache, or with `old` and an upgrade step in the final stage (a cached layer), the run needs caching off (a `no-cache` input, if the workflow has one), else it is Dockerfile. Most findings are Rebuild.
   - **Dockerfile**: `os` package, and no upgrade step in the final stage (`no`, or `old` with none: the upgrade is in the base image; check the Dockerfile the workflow actually builds: `file:` in its build step, often not the one you'd guess), or a cached build that cannot be run without the cache, or a pinned base whose upgrade cannot reach the fix (EOL OS release: bump the base).
   - **Code**: `lang` package (npm, NuGet, ...) in the application itself: needs a dependency bump and functional testing, so a ticket for the dev team (section 2). A `lang` finding inside a base image's own tooling (npm bundled in node images) is a Dockerfile fix (remove or upgrade it), not code.
   - **No fix yet**: fixed version empty. Report it; nothing to do until upstream ships.
6. **Present the plan and stop for approval.** One compact table (image, CVE, class, action), then the plan for sections 2-4: the Dockerfile changes and PRs, the dev tickets to draft, the pipeline runs the user will start, the vc-deploy-dev branches and tags to change, the restarts, the scan runs. Put any open questions in the same message, as a numbered list. Wait for an explicit approval; the user may approve only part of it.

## 2. Fix

- **Rebuild**: nothing to change; it goes into section 3's run list.
- **Dockerfile**: edit in the source repo on branch `<TICKET>-<image>`, commit subject `<TICKET>: <what>`; add `RUN apk upgrade --no-cache` or `apt-get update && apt-get upgrade -y --no-install-recommends && rm -rf /var/lib/apt/lists/*` to the final stage (or bump the base). If the image tag is derived from the version and a rebuild of the same commit would not be deployed (vc-self-demo's `vc-deploy-mcp` is such: `<version>-<sha>`), bump the patch version in the same PR.
- **Code**: draft a Jira ticket for the dev team, in the project of the source repo's team (ask once if unknown; default VCST), linked to the scan ticket. Summary: `<repo>: update <package> <from> -> <to> (<CVE ids>)`. Description: the CVEs with severity, the image(s) and where the package sits (path from the script), the fixed version, the breaking-change risk you found in the release notes, what to test, and the request to put the scan ticket key in the fix's commits and PR.

## 3. Build and deliver

**Build.** List the runs the user must start, one line each: repo, workflow link, branch, inputs (caching off where step 1.5 asked for it), and why. Known quirks:
- A manual run of the same commit pushes **the same version tag with a new digest**, so nothing redeploys by itself (see Tag unchanged below). Storybook CI on manual dispatch also skips `deploy-cloud`, and vc-shell's `cd` job only sets the same tag again.
- A floating tag (`linux-latest`, `dev-linux-latest`) moves with every build of its branch; a release tag (`3.5.0`) only on a release or a dispatch on the release branch (`master`).

**Verify each new image** before delivering (pull, query, remove; all images in one Bash call):
```
docker pull -q <image>:<tag> >/dev/null
docker run --rm --entrypoint sh <image>:<tag> -c 'head -2 /etc/os-release; apk list -I <pkg> ... 2>/dev/null; dpkg-query -W <pkg> ... 2>/dev/null'
docker rmi -f <image>:<tag> >/dev/null
```
Package names go in as arguments, not into a regex (`libstdc++` has regex characters); `apk list -I` and `dpkg-query -W` match exact names.
Or, for builds with their own trivy-scan job (vc-modules), run `summarize-scan.py` on that job's artifact.

**Deliver.** Where each image runs is decided by vc-deploy-dev (each branch is one environment):
- Haiku collector, in `../vc-deploy-dev`: `git fetch --prune origin && git grep -n -A8 "<image-repo>" $(git for-each-ref --format='%(refname)' 'refs/remotes/origin/vcst-*' refs/remotes/origin/virtostart 'refs/remotes/origin/vcptcore-*') -- infra/environments.yml`, and for every branch with a hit its environment name: `git show <ref>:infra/environments.yml | grep -m1 '^- name:'`. Return `branch | environment name | current imageTag` for each hit.
- **The environment is the top-level `- name:` in `infra/environments.yml`, not the branch name.** A branch can carry another environment's config: `vcptcore-aidemo.govirto.com` holds a copy of `vcst-qa` (with its mcp-onx), while the real `vcptcore-aidemo` branch has no mcp-onx at all. The name need not equal the branch (`virtostart` deploys `virtostart-main`), but a hit whose `- name:` is another branch's environment (here `vcst-qa`, the name in the `vcst-qa` branch) is a stray copy, not an environment where the image runs: list it, leave it, and say which environment the user asked about has no such app.
- The live tag is `imageTag` under the app in **`infra/environments.yml`** (applied by `deploy-infra.yml`, `vc-build CloudEnvUpdate`). Files like `mcp-onx/image.json` are stale leftovers: don't touch them (a change triggers their own old workflow).
- Environment branches: `vcst-*`, `virtostart`, `vcptcore-*`. Branches named after tickets (`VCST-1234-...`, `env-upgrade-...`, release-config branches) are old PR branches: list them, leave them.
- **Versioned tag pinned in the branch** (the chosen policy, 2026-12-18: no `*-latest` in environments, because a floating tag hides which image runs). Prepare the one-line change in a temporary worktree (`git worktree add --detach <scratch>/wt/<branch> origin/<branch>`), show all diffs together. Commit message: `<branch>: Update imageTag for <app> to <tag> (<TICKET>)` plus the attribution line. Right before committing, one `git fetch` and a check that none of the `origin/<branch>` refs moved. Pushes to these branches go through a ruleset bypass ("Bypassed rule violations"): expected for the user's account, but mention it. `deploy-infra.yml` auto-runs on push for `vcst-*` and `virtostart`; for `vcptcore-*` the user must dispatch it, so ask whether that environment is still used before preparing it.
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
