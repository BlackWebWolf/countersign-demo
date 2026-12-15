# ci-test (GitHub Actions)

A test of infra-countersign's shipped GitHub examples, run for real in this repository:
[examples/github/terraform.yml](https://github.com/BlackWebWolf/infra-countersign/blob/k8s-input/examples/github/terraform.yml)
and [examples/github/k8s-helm.yml](https://github.com/BlackWebWolf/infra-countersign/blob/k8s-input/examples/github/k8s-helm.yml)
at branch `k8s-input` (d82f93d), as
[`.github/workflows/infra-countersign-terraform.yml`](../.github/workflows/infra-countersign-terraform.yml) and
[`.github/workflows/infra-countersign-helm.yml`](../.github/workflows/infra-countersign-helm.yml). It is separate from
the scenario recording in the rest of the repository. Everything is synthetic: the Terraform stack uses only the
`random`, `null` and `local` providers, the Helm chart is the synthetic `webapp` chart from infra-countersign's
`scripts/k8s/examples`, and no cloud account or cluster is involved.

## What is in ci-test/

| Path | What |
|---|---|
| `bin/infra-countersign` | static linux/amd64 build of `k8s-input` (d82f93d), version `k8s-input-d82f93d` |
| `packs/`, `controls/` | from the same `git archive k8s-input` (the packs reference `../controls`) |
| `infra-countersign-policy.json`, `team-rules/` | `examples/policy.json` and `examples/rules/`, unchanged |
| `versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`, `.terraform.lock.hcl` | the stack: `random_pet`, `random_id`, `null_resource.bootstrap`, `local_file.inventory`; providers pinned (random 3.7.2, null 3.2.4, local 2.5.3), lock file for linux_amd64 + darwin_arm64 |
| `deploy/chart`, `deploy/values-production.yaml` | `scripts/k8s/examples/shared/charts/webapp-1.4.0` and its production values |
| `scripts/k8s/render.sh` | infra-countersign `scripts/k8s/render.sh` at `k8s-input`, unchanged |
| `scripts/seed-state.sh` | test-only: rebuilds the base ref's state (see deviations) |

The binary was built with:

```sh
git -C infra-countersign archive k8s-input | tar -x -C src
cd src && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
  -ldflags "-X main.version=k8s-input-d82f93d" -o bin/infra-countersign .
# sha256 11b7448b52a52725351b523f1e9eea93c0cae7987736b4dde940e338caac3632
```

## What each workflow proves

**infra-countersign** (Terraform: `report`, `comment`, `gate`, `apply`)

- PR: the plan is rated, authorship is read from the PR's commits (`-git-range`), the PR author and reviews from the
  GitHub API (`-approvals-from github`), and the report-only verdict goes to the job summary and a PR comment
  (the `comment` job is the only one with a write token). It never blocks.
- push to main: the merged change is attested and signed with the key from the `infra-countersign` environment, the
  gate re-reads the merged PR's author and reviews and blocks (exit 1) when they are not enough, the `apply` job
  (environment `production`) runs `verify -tfplan`, then `terraform apply`.

**infra-countersign-helm** (`report`, `comment`, `gate`, `deploy`; runs when `ci-test/deploy/**` changes)

- PR: before is rendered from the base branch (render script included, via `git archive`), after from the PR; the
  Kubernetes set is rated and reported as above.
- push to main: render, attest, gate, then re-render in `deploy` and `verify -k8s-after -k8s-release` against the
  attestation; the deploy itself is a dry run (no cluster).

## Settings the owner must have

| Setting | Where | Value |
|---|---|---|
| Environment `infra-countersign` | Settings > Environments | secret `INFRA_COUNTERSIGN_SIGNING_KEY` = contents of `countersign-ci-keys/infra-countersign.key` (kept outside this repository); deployment branches: selected, `main` only |
| Environment `production` | Settings > Environments | no secrets needed here; deployment branches: `main` only |
| Repository variable `INFRA_COUNTERSIGN_VERIFY_KEY` | Settings > Secrets and variables > Actions > Variables | contents of `countersign-ci-keys/infra-countersign.pub` |
| Protect `main` | Settings > Rules (or Branches) | require a pull request, at least 1 approving review, dismiss stale approvals on new commits; allow merge commits (and squash), not rebase merging: the gate finds the PR by its merge commit |
| Workflow permissions | Settings > Actions > General | default `GITHUB_TOKEN` read-only is fine: each workflow asks for `contents: read`, `pull-requests: read`, and only `comment` gets `pull-requests: write` |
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
is part of `BEFORE..HEAD`, so whoever merges cannot count as an approver.

Expected outcomes, derived by running the same build (darwin) locally on locally produced plans and renders: the PR
side with `origin/main` as the base, the main side after a local `git merge --no-ff`, with the identities typed
locally (`-change-author`, `-approved-by`) in place of the API, since outside CI the typed flags are accepted.

| Branch | Commit | Terraform workflow | Helm workflow |
|---|---|---|---|
| `human-tag-change` | adds `team = "infra"` to `local.tags` (an output only); human, no agent trailer | PR: `LOW (1 change, 1 output)`, REPORT ONLY (would allow). main: ALLOWED, human-authored, 0 of 0 approvals; apply runs | PR not triggered (path filter; a `pull_request_review` has no path filter and runs it: LOW, ALLOWED); main not triggered |
| `agent-risky-change` | removes `null_resource.bootstrap`; trailer `Co-Authored-By: Claude <noreply@anthropic.com>` | PR: `HIGH (1 change, 1 delete)`, `[BASE-CHANGE.1]` removed from configuration, agent-authored, REPORT ONLY (would have blocked): needs 2 human approvals. main: BLOCKED (exit 1) with 0 or 1 approvals; ALLOWED with 2 approvals from accounts other than the author and the merger; then verify and apply | as for human-tag-change |
| `helm-privileged` | `securityContext.privileged: true`, `runAsNonRoot: false` in `deploy/values-production.yaml`; human | no changes: LOW, ALLOWED | PR: `CRITICAL (2 changes, 1 create, 1 update)`, `[K8S-WORKLOAD.5, K8S-WORKLOAD.9] Containers must not run privileged`, REPORT ONLY (would have blocked): **policy denies critical-severity changes authored by unknown** (see below). main: human-authored, BLOCKED with 0 or 1 approvals, ALLOWED with 2; then re-render, verify, dry run |

Approval counts come from `infra-countersign-policy.json` (`examples/policy.json`): high needs 1 human approval for
a human change and **2** for an agent change; critical needs 2 for a human change and is denied for an agent change.
The create in the Helm change is the chart's pre-upgrade hook Job, created on every upgrade.

The `pull_request_review` trigger re-runs `report` on each review, so the PR comment shows the approvals as they
arrive. The gate on main is the one that decides.

Observed locally, worth checking in CI:

- The PR report rates a human-only change as **unknown** authorship (gated as agent): gate without an attestation
  takes agent signals from `-git-range` but does not mark human commits human, and says "discover it with
  -git-range" although `-git-range` is given. For `helm-privileged` the PR report therefore says the policy denies
  the change, while the main gate (attestation from `-git-range`) rates it human and allows it with 2 approvals.
- A change that touches only outputs is reported as "only new resources, none sensitive".
- From a subdirectory, `-policy-ref` reads a `-rules` directory as empty (see deviation 4).

Optional extra PRs: one that edits a workflow or `infra-countersign-policy.json` (critical, "change modifies its own
gate"), one that touches `ci-test/bin/` (critical through `-protect-path`).

## Deviations from the shipped examples

1. **Binary from the repository.** A step adds `ci-test/bin` to `GITHUB_PATH` instead of `actions/setup-go` and
   `go install github.com/blackwebwolf/infra-countersign@${INFRA_COUNTERSIGN_VERSION}` (private repository, no
   release). `INFRA_COUNTERSIGN_VERSION` is `k8s-input`, informational only.
2. **Subdirectory.** The stack is in `ci-test/`: `defaults.run.working-directory: ci-test` (the `comment` jobs run
   at the top level), artifacts are uploaded from and downloaded into `ci-test/`, and the Helm path filter is
   `ci-test/deploy/**`. Workflow files are named `infra-countersign-terraform.yml` and `infra-countersign-helm.yml`.
3. **Pack.** `-pack packs/base.json` instead of `packs/aws.json` (no AWS resources here).
4. **`-git-dir ${{ github.workspace }}`** (`$GITDIR`) on the Terraform `attest` and `gate` calls. Run from a
   subdirectory, `-policy-ref` materialises a `-rules` directory with `git ls-tree` without `--full-tree`
   (`internal/gitctx` `Materialise`), which lists nothing below `ci-test/`, and the gate exits 2 ("rules: directory
   ... has no *.json files"). Pointing `-git-dir` at the top level avoids it. Not needed at a repository root.
5. **`-protect-path ci-test/bin/ -protect-path ci-test/scripts/`** (`$PROTECT`) on every gate call: the committed
   binary and the test scripts configure the gate, so a change to them is critical. Not passed to `attest`.
6. **Seeded state.** There is no remote state. The plan steps run `scripts/seed-state.sh $BASE`/`$BEFORE`, which
   applies the base ref's configuration in a temporary directory, so the plan is the diff against base instead of a
   full create.
7. **Ephemeral apply.** The `gate` job's artifact also carries `terraform.tfstate` and `tf-out/`; `apply` applies the
   verified tfplan to that seeded state. Nothing persists between runs.
8. **`TF_VAR_out_dir`** = `${{ github.workspace }}/ci-test/tf-out`: `local_file` needs one absolute path for the seed
   and the plan.
9. **Helm deploy is a dry run.** `helm upgrade ... --wait` is replaced by `helm template` of the same chart, values,
   namespace and kube version, and an echo of the command that would run. The re-render and `verify` before it are
   unchanged. The `production` environment holds nothing.
