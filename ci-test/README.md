# ci-test (GitHub Actions)

A test of infra-countersign's shipped GitHub examples, run for real in this repository:
[examples/github/terraform.yml](https://github.com/BlackWebWolf/infra-countersign/blob/k8s-input/examples/github/terraform.yml)
and [examples/github/k8s-helm.yml](https://github.com/BlackWebWolf/infra-countersign/blob/k8s-input/examples/github/k8s-helm.yml)
at branch `k8s-input` (faf18f0: the PR gate enforces; on main the Terraform gate covers every PR merged since the last
successful apply, with break-glass recovery; built-in control packs; signed decision record), as
[`.github/workflows/infra-countersign-terraform.yml`](../.github/workflows/infra-countersign-terraform.yml) and
[`.github/workflows/infra-countersign-helm.yml`](../.github/workflows/infra-countersign-helm.yml). It is separate from
the scenario recording in the rest of the repository. Everything is synthetic: the Terraform stack uses only the
`random`, `null` and `local` providers, the Helm chart is the synthetic `webapp` chart from infra-countersign's
`scripts/k8s/examples`, and no cloud account or cluster is involved.

## What is in ci-test/

| Path | What |
|---|---|
| `bin/infra-countersign` | static linux/amd64 build of `k8s-input` (faf18f0), version `k8s-input-faf18f0` |
| `infra-countersign-policy.json`, `team-rules/` | `examples/policy.json` (one TEST change, see the test plan) and `examples/rules/` at 781a01a |
| `versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`, `.terraform.lock.hcl` | the stack: `random_pet`, `random_id`, `null_resource.bootstrap`, `local_file.inventory`; providers pinned (random 3.7.2, null 3.2.4, local 2.5.3), lock file for linux_amd64 + darwin_arm64 |
| `deploy/chart`, `deploy/values-production.yaml` | `scripts/k8s/examples/shared/charts/webapp-1.4.0` and its production values |
| `scripts/k8s/render.sh` | infra-countersign `scripts/k8s/render.sh` at `k8s-input`, unchanged |
| `scripts/seed-state.sh` | test-only: rebuilds the base ref's state (see deviations) |
| `kustomize/base`, `kustomize/overlays/production` | synthetic Kustomize overlay (from infra-countersign `scripts/k8s/examples/shared/kustomize-base`): Deployment, Service, NetworkPolicy, `configMapGenerator`, `secretGenerator` with synthetic values; namespace `team-a`, set name `storefront`; workflow [`infra-countersign-kustomize.yml`](../.github/workflows/infra-countersign-kustomize.yml) |
| [`SCENARIOS.md`](SCENARIOS.md) | the scenario branches, expected and locally observed verdicts, approval steps, and how to rebase them |

The binary was built with:

```sh
git -C infra-countersign archive faf18f0 | tar -x -C src
cd src && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
  -ldflags "-X main.version=k8s-input-faf18f0" -o ci-test/bin/infra-countersign .
# sha256 ad825609dabfa3f44b2b39d991d86640febaac1186cfc4273b0e9cd3e049e1ca
```

## What each workflow proves

**infra-countersign** (Terraform: `scope`, `report` (check `countersign-terraform`), `comment`, `gate`, `apply`)

- PR: the plan is rated, authorship is read from the PR's commits (`-git-range`), the PR author and reviews from the
  GitHub API (`-approvals-from github`). The gate job is the required check `countersign-terraform`: red (exit 1)
  while blocked, green once allowed. The verdict goes to the job summary and a PR comment either way (the `comment`
  job is the only one with a write token). A PR outside the stack skips the job: green.
- push to main: the push is attested and signed with the key from the `infra-countersign` environment. The gate
  covers every PR merged since the last successful deployment of `production` (`-range-from-deployment production`,
  token with `deployments: read`): each of them needs, with its own reviews, the approvals the whole range needs, and
  a commit no merged PR brought fails it (exit 2). It blocks (exit 1) when they are not enough, and writes
  `decision.json` signed, for stack `production`. The `apply` job (environment `production`) runs `verify -tfplan`,
  then `terraform apply`; its result is the deployment status the next gate starts from, so a failed or skipped
  apply leaves the change in the next range.
- manual run on main (Actions > infra-countersign > Run workflow, with a break-glass reason): the same gate with
  `-break-glass`, the way out of a range blocked by a PR merged without its approvals (scenarios BG-1, BG-2).

**infra-countersign-helm** (`scope`, `report` (check `countersign-helm`), `comment`, `gate`, `deploy`; gates PRs
that change `ci-test/deploy/**`, pushes to main that change it)

- PR: before is rendered from the base branch (render script included, via `git archive`), after from the PR; the
  Kubernetes set is rated and reported as above.
- push to main: render, attest, gate, then re-render in `deploy` and `verify -k8s-after -k8s-release` against the
  attestation; the deploy itself is a dry run (no cluster).

**infra-countersign-kustomize** (`scope`, `report` (check `countersign-kustomize`), `comment`, `gate`, `deploy`;
gates PRs that change `ci-test/kustomize/**`; no shipped example, the Helm workflow's shape)

- PR: before is rendered from the base branch with `render.sh kustomize -dir kustomize/overlays/production -base
  <base>` (render script read from the base), after from the PR; the set is rated and reported as above.
- push to main: render, attest, gate; `deploy` runs `verify -k8s-after` on the gate job's own `after.json` (a plain
  manifest set applies exactly the gated file); the `kubectl apply` is a dry run.

## Settings the owner must have

| Setting | Where | Value |
|---|---|---|
| Environment `infra-countersign` | Settings > Environments | secret `INFRA_COUNTERSIGN_SIGNING_KEY` = contents of `countersign-ci-keys/infra-countersign.key` (kept outside this repository); deployment branches: selected, `main` only |
| Environment `production` | Settings > Environments | no secrets needed here; deployment branches: `main` only. Only the Terraform `apply` job deploys to it |
| Environments `production-helm`, `production-kustomize` | Settings > Environments | created on the first deploy if missing; no secrets; deployment branches: `main` only (optional here) |
| Repository variable `INFRA_COUNTERSIGN_FIRST_DEPLOYMENT_BASE` | Settings > Secrets and variables > Actions > Variables | **only for the first apply**: the 40-character sha of `main` right after the last setup PR merged (see Bootstrap order); **delete it** once that apply succeeded (the gate refuses it once `production` has a successful deployment) |
| Repository variable `INFRA_COUNTERSIGN_VERIFY_KEY` | Settings > Secrets and variables > Actions > Variables | contents of `countersign-ci-keys/infra-countersign.pub` |
| Ruleset on `main` | Settings > Rules > Rulesets | require a pull request with **0** approvals (the gate decides), dismiss stale approvals on push; require status checks `countersign-terraform`, `countersign-helm`, `countersign-kustomize`, source GitHub Actions, **added only after the setup PRs merged** (see Bootstrap order); block force pushes, restrict deletions, empty bypass list. Code owner review: this repository has no CODEOWNERS (the test has one owner), so it is off here; see infra-countersign `docs/branch-rules.md`. Allow merge commits (and squash), not rebase merging: the gate finds the PR by its merge commit |
| Workflow permissions | Settings > Actions > General | default `GITHUB_TOKEN` read-only is fine: each workflow asks for `contents: read`, `pull-requests: read`; the Terraform `gate` job adds `deployments: read`; only `comment` gets `pull-requests: write` |
| Approvers | Settings > Collaborators | two GitHub accounts other than the PR author with write access, to review the test PRs |

The shipped example needs no `INFRA_COUNTERSIGN_GITHUB_TOKEN`: there are no approver groups, so `GITHUB_TOKEN`
reads the PR and its reviews. The verify key is not committed, because the shipped example reads it from
`vars.INFRA_COUNTERSIGN_VERIFY_KEY`.

**Plan caveat:** in a private repository, environment secrets, deployment branch rules and branch protection need
GitHub Pro, Team or Enterprise. On GitHub Free they are not available for a private repository; do not fall back to a
repository secret, because pull_request runs from branches of this repository can read repository secrets.

## Test plan

Pushing `main` with the commit that adds this test runs both workflows on push. **That run is expected to fail at
`gate`**: the commit adds `.github/workflows/*` (critical, "change modifies its own gate"), carries a Claude
co-author trailer (agent: critical is denied by the policy) and came from no merged PR; nothing applies.

Then push the three branches, one PR each into `main`. **The PR author must press Merge**: the merge commit's author
is part of the gated range, so whoever merges cannot count as an approver.

Expected outcomes, derived by running the same build (darwin) locally on locally produced plans and renders: the PR
side with `origin/main` as the base, the main side after a local `git merge --no-ff`, with the identities typed
locally (`-change-author`, `-approved-by`) in place of the API, since outside CI the typed flags are accepted.

| Branch | Commit | Terraform workflow | Helm workflow |
|---|---|---|---|
| `human-tag-change` | adds `team = "infra"` to `local.tags` (an output only); human, no agent trailer | PR: `LOW (1 change, 1 output)`, ALLOWED (check green). main: ALLOWED, human-authored, 0 of 0 approvals; apply runs | PR not triggered (path filter; a `pull_request_review` has no path filter and runs it: LOW, ALLOWED); main not triggered |
| `agent-risky-change` | removes `null_resource.bootstrap`; trailer `Co-Authored-By: Claude <noreply@anthropic.com>` | PR: `HIGH (1 change, 1 delete)`, `[BASE-CHANGE.1]` removed from configuration, agent-authored, BLOCKED (check red): needs 1 human approval. main: BLOCKED (exit 1) with 0 approvals or only the author's; ALLOWED with 1 approval from an account other than the author and the merger; then verify and apply | as for human-tag-change |
| `helm-privileged` | `securityContext.privileged: true`, `runAsNonRoot: false` in `deploy/values-production.yaml`; human | no changes: LOW, ALLOWED | PR: `CRITICAL (2 changes, 1 create, 1 update)`, `[K8S-WORKLOAD.5, K8S-WORKLOAD.9] Containers must not run privileged`, BLOCKED (check red): **policy denies critical-severity changes authored by unknown** (see below). main: human-authored, BLOCKED with 0 or 1 approvals, ALLOWED with 2; then re-render, verify, dry run |

Approval counts come from `infra-countersign-policy.json`, which is `examples/policy.json` (781a01a) with one TEST
change: high needs 1 human approval for a human or an agent change (the example asks 2 for an agent change; the test
repos have one approver account). As in the example, medium needs 1 for a human or an agent change (an agent that
leaves no trailer is detected as human); critical needs 2 for a human change and is denied for an agent change.
The create in the Helm change is the chart's pre-upgrade hook Job, created on every upgrade.

The `pull_request_review` trigger re-runs the workflow on each review, so the PR comment shows the approvals as they
arrive and the required check turns green with the last approval the gate needs (GitHub evaluates the latest check
suite of each workflow; if a check stays red after that approval, re-run the workflow from the Checks tab and note
it in SCENARIOS.md). The gate on main still runs before apply, as the backstop.

## Bootstrap order

PR #5 (`ci-test-comment-marker`) and `ci-test-kustomize` change `.github/workflows/*` and are agent-authored, so
their own gate is critical and denied: `ci-test-kustomize`'s checks are red (PR #5 still runs the report-only
workflows of its branch). In order (infra-countersign `docs/branch-rules.md`, Bootstrap order):

1. Merge PR #5, then `ci-test-kustomize` (PR #7), **while the `countersign-*` checks are not required**, with merge
   commits. The Terraform gate on main for that push exits 2 ("no successful deployment of production", the variable
   is not set yet) or blocks: nothing applies. That is expected.
2. Set the repository variable `INFRA_COUNTERSIGN_FIRST_DEPLOYMENT_BASE` to the sha of `main` **after** step 1
   (`git rev-parse origin/main` after a fetch). Not the sha before the setup merged (5abbe5e): the gate's range would
   then hold the agent-authored, critical setup PRs, which the policy denies, and every later run on main would block
   until a deployment exists, which it then never would.
3. Merge the first scenario: `human-tag-change` (TF-1: low, 0 approvals; rebase it onto main first, see SCENARIOS.md).
   Its push runs the Terraform gate over `<variable>..HEAD`, which is allowed; `apply` succeeds and records the first
   successful deployment of `production`. The gate notes `FIRST DEPLOYMENT` in its report.
4. Delete the variable. From now on the range starts at the last successful apply; the gate refuses the variable
   (exit 2) if it is left set.
5. Add `countersign-terraform`, `countersign-helm` and `countersign-kustomize` to the ruleset's required checks, then
   rebase and open the other scenario PRs. A PR opened before the rebase has no `countersign-*` job until its next
   push.

Before step 1, check that `production` has no successful deployment (checked on 2026-12-17: none, the only
deployments are of `infra-countersign`): with one, the gate refuses the variable and starts at that deployment.

**A merged change that the gate on main blocks stays in every later range.** Every later push re-rates it with the
range and every PR in the range must meet the range's requirement with its own reviews, so the Terraform `apply`
stays blocked (exit 1) until a successful deployment is recorded past it. The report's next step
`break-glass-recovery` says how out: merge a new PR approved by 2 accounts that authored no PR in the range (revert
what must not be applied), then run the workflow by hand on main with a break-glass reason; the new PR's reviews
then cover the earlier one (scenarios BG-1 and BG-2 in SCENARIOS.md). A policy deny is never lifted. Do the "merge
without approval" checks (TF-4/TF-5, TF-8, TF-9) last, and follow each with its recovery.

Fixed in infra-countersign before these runs (found while preparing them): the gate reads its rules from a
subdirectory with `-policy-ref`; a merge request whose commits carry no agent signal is gated as human-authored; the
gate also reads the merge request's own commits, so a squash merge cannot hide an agent trailer; an output-only
change says "only output changes".

## Deviations from the shipped examples

1. **Binary from the repository.** A step adds `ci-test/bin` to `GITHUB_PATH` instead of `actions/setup-go` and
   `go install github.com/blackwebwolf/infra-countersign@${INFRA_COUNTERSIGN_VERSION}` (private repository, no
   release). `INFRA_COUNTERSIGN_VERSION` is `k8s-input`, informational only.
2. **Subdirectory.** The stack is in `ci-test/`: `defaults.run.working-directory: ci-test` (the `comment` jobs run
   at the top level), artifacts are uploaded from and downloaded into `ci-test/`, and the Helm path filter is
   `ci-test/deploy/**`. Workflow files are named `infra-countersign-terraform.yml` and `infra-countersign-helm.yml`.
3. **Kubernetes deploy environments.** The Helm and Kustomize `deploy` jobs use the environments `production-helm`
   and `production-kustomize`, not `production` as in `examples/github/k8s-helm.yml`: in a repository that also runs
   the Terraform workflow, a deploy to `production` records a deployment that moves the Terraform gate's range start
   past an unapplied Terraform change. No `-pack`: the built-in packs load, as in the examples (the vendored
   `packs/` and `controls/` were removed; the ratings of every scenario are unchanged, see SCENARIOS.md).
4. **`-git-dir ${{ github.workspace }}`** (`$GITDIR`) on the Terraform `attest` and `gate` calls (on main the gate
   reads the policy at the range start, the same way). Run from a subdirectory, `-policy-ref` materialises a `-rules` directory with `git ls-tree` without `--full-tree`
   (`internal/gitctx` `Materialise`), which lists nothing below `ci-test/`, and the gate exits 2 ("rules: directory
   ... has no *.json files"). Pointing `-git-dir` at the top level avoids it. Not needed at a repository root.
5. **`-protect-path ci-test/bin/ -protect-path ci-test/scripts/`** (`$PROTECT`) on every gate call: the committed
   binary and the test scripts configure the gate, so a change to them is critical. Not passed to `attest`.
6. **Seeded state.** There is no remote state. The plan steps run `scripts/seed-state.sh <ref>`, which applies that
   ref's configuration in a temporary directory, so the plan is the diff against it instead of a full create. On a
   PR the ref is the base branch. On main it is the sha of the last successful `production` deployment (read with
   `gh api` in the Plan step, the same lookup the gate makes), else `INFRA_COUNTERSIGN_FIRST_DEPLOYMENT_BASE`, else
   `github.event.before`, so the plan holds every change since the last apply, as a real remote state would.
7. **Ephemeral apply.** The `gate` job's artifact also carries `terraform.tfstate` and `tf-out/`; `apply` applies the
   verified tfplan to that seeded state. Nothing persists between runs.
8. **`TF_VAR_out_dir`** = `${{ github.workspace }}/ci-test/tf-out`: `local_file` needs one absolute path for the seed
   and the plan.
9. **Helm deploy is a dry run.** `helm upgrade ... --wait` is replaced by `helm template` of the same chart, values,
   namespace and kube version, and an echo of the command that would run. The re-render and `verify` before it are
   unchanged. The `production` environment holds nothing.
10. **Kustomize workflow** (no shipped example): the Helm workflow with `render.sh kustomize` (kubectl and yq from
    the runner image) and no Helm setup; `deploy` downloads the gate job's `render/after.json` with the attestation
    instead of re-rendering; when the base has no overlay yet (the setup PR), both sides are rendered from the PR
    and `before.json` is replaced with `[]` (a first install). The Terraform workflow's `scope` job also excludes
    `ci-test/kustomize`.
