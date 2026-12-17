# Scenario matrix (ci-test/)

One branch per scenario, one focused commit each, all changing only `ci-test/`. Agent-authored commits carry the
trailer `Co-Authored-By: Claude <noreply@anthropic.com>`; human ones carry no agent trailer. Everything is
synthetic (`example.invalid`, generated passwords). The same scenarios, under the same branch names, exist in the
GitLab test repository.

## Branch stacking: rebase before opening the PRs

```
origin/main ── ci-test-comment-marker (PR #5: marker comments + scope jobs)
                    └── ci-test-kustomize: K1 Kustomize overlay + workflow
                                           K2 Terraform scope excludes ci-test/kustomize
                                           K3 this file + README
                                           K4 enforcing PR gate (checks countersign-*)
                                           K5 test binary from infra-countersign dd59456
                                           K6 README + this file: expected PR checks
                                           K7 test binary from infra-countersign 781a01a
                                           K8 main gate since the last successful apply; built-in packs
                                           K9 Kubernetes deploys use their own environments
                                           K10 README + this file: range on main, bootstrap, medium h1
                                           K11 test binary from infra-countersign faf18f0; break-glass run on main
origin/main ── K1' (K1 cherry-picked onto origin/main, same patch)
                    └── every new scenario branch (one commit)
                           tf-stale-approval ── tf-stale-approval-followup
origin/main ── human-tag-change, agent-risky-change, helm-privileged (older, unchanged)
```

The scenario branches sit on `origin/main` + K1' so that they carry the Kustomize stack without PR #5. K1 and K2
are agent-authored and change `.github/workflows/*`, so the `ci-test-kustomize` PR is itself **critical and
denied**: its `countersign-*` checks are red (K4 makes them enforcing), and on main the gates of that push block.
Merge PR #5, then `ci-test-kustomize`, both **before** the ruleset requires the `countersign-*` checks; then add
the required checks (README, Bootstrap order), then rebase every scenario branch before opening its PR; git drops
K1' because its patch is already in main:

```sh
git fetch origin
for b in human-tag-change agent-risky-change helm-privileged tf-human-medium tf-agent-medium tf-human-high-delete tf-human-critical-tag tf-agent-critical-tag \
         tf-protected-path tf-stale-approval helm-replicas-zero helm-image-latest helm-pdb-removed helm-agent-high \
         kustomize-networkpolicy-removed kustomize-secret-value kustomize-configmap-generator \
         kustomize-protected-label kustomize-protected-label-agent mixed-helm-terraform; do
  git rebase origin/main "$b"
done
git rebase --onto tf-stale-approval tf-stale-approval-followup~1 tf-stale-approval-followup
```

A PR opened **before** that contains K1' (agent-authored, `.github/workflows/infra-countersign-kustomize.yml`), and
every scenario then reads `CRITICAL`, agent-authored, denied. Before PR #5 merges, the workflows on main have no
`scope` job, so the Terraform workflow also reports on Helm- and Kustomize-only PRs. `human-tag-change`,
`agent-risky-change` and `helm-privileged` sit on the old `origin/main`: without the rebase their PRs are behind
`main`, and `-require-up-to-date` adds a high finding ("branch is behind its target").

Merge the first scenario as step 3 of the README's Bootstrap order (`human-tag-change`, with
`INFRA_COUNTERSIGN_FIRST_DEPLOYMENT_BASE` set), then delete the variable and make the checks required.

## How to run each scenario

1. Push the branch, open one PR into `main`. The **PR author** is the only one who may press Merge (the merge
   commit's author is in `BEFORE..HEAD` and cannot approve). Use a merge commit or squash, not rebase merging.
2. Read the PR checks `countersign-terraform`, `countersign-helm`, `countersign-kustomize` (required) and the PR
   comments, one per workflow (`infra-countersign`, `infra-countersign-helm`, `infra-countersign-kustomize`). Only
   the stacks the PR touches get a gate run and a report; the others' checks are skipped, which counts as passing.
3. Approve with the **second accounts** (write access, not the author, not anyone who committed to the branch).
   Each review re-runs the workflows (`pull_request_review`), updates the comment and the check.
4. Merge once every check is green (the merge button stays disabled while one is red). The `gate` job on the push to
   main still runs as the backstop: exit 1 = blocked (nothing applies/deploys), exit 0 = attested,
   verified, applied (Terraform, ephemeral) or dry-run deployed (Helm/Kustomize).

### The Terraform gate on main: every PR since the last successful apply

The Terraform workflow runs on every push to main (no path filter), so every merge, Helm and Kustomize ones
included, goes through its gate and, when allowed, an `apply` (a no-op plan for a Kubernetes-only merge) that records
a successful `production` deployment. The gate's range is `<last successful deployment>..HEAD`, normally just the
PR that was merged. Each PR in the range must have, with its own reviews, the approvals the whole range needs. So:

- Merged with its approvals: main allowed, applied, the next range starts after it.
- A Terraform-stack PR merged without them (the "merging without B" checks below, which need an admin bypass once
  the checks are required): main blocked, no deployment; **every later push to
  main is gated together with it and stays blocked**, even a low one (a low PR in a range rated high needs 1
  approval of its own). Run these checks last and recover with BG-1 / BG-2 (break-glass, below). A Helm or
  Kustomize PR merged without its approvals blocks only its own workflow's gate: in the Terraform range it is a no-op
  plan, rated low.
- The main report lists every PR of the range (`mergedChanges` in `decision.json`); the decision is signed, stack
  `production`.
- The Helm and Kustomize gates on main still gate `BEFORE..HEAD` (infra-countersign's examples do too: Kubernetes
  is experimental and their range is the last push).

Approvals come from `infra-countersign-policy.json` (read from the target branch): low h0/a0, medium h1/a1,
high h1/a1, critical h2/agent denied; `medium_at_changes` 10; protected tags `pci=true`,
`data-classification=restricted`.

## Matrix: expected and observed locally

Observed = the real tool (darwin build of infra-countersign HEAD `f36de88`; re-checked with a darwin build of `f3f9f07`, the
committed `ci-test/bin` binary then: same severities, controls and verdicts, older report wording; re-checked
2026-12-17 with a darwin build of `781a01a`, the committed binary now: `classify` output of TF-1..TF-6, TF-8, H-1..H-5,
K-1..K-4 identical with the old `-pack` and with the built-in packs, and TF-2, TF-3, K-3 and M-1 gated again under
medium h1) on a real `terraform plan` (Terraform 1.14.1, state seeded with
`ci-test/scripts/seed-state.sh` from the branch's parent) or a real `render.sh` render (helm v4.0.4, kubectl kustomize
v5.7.1, yq v4.50.1), with the CI's flags: `-policy-ref <parent> -git-range <parent>..HEAD -require-up-to-date
<parent> $PROTECT $GITDIR`, the pack of the stack. Approvals were typed locally (`-change-author <commit author>
-approved-by …`) because the GitHub API is only available in CI. "Gate with 0/1/2" = exit of the blocking gate
with 0, 1 or 2 distinct approvers other than the author; the author approving their own change never counts
(checked for every scenario).

| ID | Branch | Author | Expected | Observed severity | Controls / reason | Required | Gate with 0 / 1 / 2 approvals | Match |
|---|---|---|---|---|---|---|---|---|
| TF-1 | `human-tag-change` (on main) | human | low, allowed, 0 | low | only output changes | 0 | allow / allow / allow | yes |
| TF-2 | `tf-human-medium` | human | medium, blocked 0 of 1 (medium h1 since 781a01a) | medium | no control: "10 changes in one plan (threshold 10)" (10 creates via `count`) | 1 | block / allow / allow | yes |
| TF-3 | `tf-agent-medium` | agent | medium, blocked 0 of 1 | medium | as TF-2 (`random_id.shard`, count 10) | 1 | block / allow / allow | yes |
| TF-4 | `tf-human-high-delete` | human | high, blocked 0 of 1, allowed with 1 | high | `BASE-CHANGE.1` (`null_resource.bootstrap` removed from configuration) | 1 | block / allow / allow | yes |
| TF-5 | `agent-risky-change` (on main) | agent | high, 1 approval | high | `BASE-CHANGE.1` | 1 | block / allow / allow | yes |
| TF-6 | `tf-human-critical-tag` | human | critical, 0/2 → 1/2 → 2/2 | **low** | "only output changes" | 0 | allow / allow / allow | **NO** (impossible, see below) |
| TF-7 | `tf-agent-critical-tag` | agent | critical, denied | **low** | "only output changes" | 0 | allow / allow / allow | **NO** (impossible, see below) |
| TF-8 | `tf-protected-path` | human | critical | critical | no control: "change modifies its own gate (protected path "ci-test/scripts")" (`ci-test/scripts/seed-state.sh`) | 2 | block / block / allow | yes |
| TF-9 | `tf-stale-approval` (+ `tf-stale-approval-followup`) | human | as TF-4; approval before the follow-up push ignored | high (both commits) | `BASE-CHANGE.1` | 1 | block / allow / allow (typed) | yes for the rating; staleness is API-only, see below |
| H-1 | `helm-privileged` (on main) | human | critical | critical | `K8S-WORKLOAD.5`, `K8S-WORKLOAD.9` | 2 | block / block / allow | yes |
| H-2 | `helm-replicas-zero` | human | high | high | `K8S-RESILIENCE.1` (Deployment `shop-webapp` replicas 2 → 0) | 1 | block / allow / allow | yes |
| H-3 | `helm-image-latest` | human | high | high | `K8S-IMAGE.3` (`image.tag: latest`) | 1 | block / allow / allow | yes |
| H-4 | `helm-pdb-removed` | human | high | high | `K8S-RESILIENCE.2` (`pdb.enabled: false`; the chart already ships `templates/pdb.yaml`, so no setup change was needed) | 1 | block / allow / allow | yes |
| H-5 | `helm-agent-high` | agent | high, agent | high | `K8S-NETWORK.4` (Service type LoadBalancer) | 1 | block / allow / allow | yes |
| K-1 | `kustomize-networkpolicy-removed` | human | high | high | `K8S-NETWORK.5` (NetworkPolicy `shop-ingress` deleted) | 1 | block / allow / allow | yes |
| K-2 | `kustomize-secret-value` | human | high, value redacted | high | no control: "update of an access/network-sensitive resource; kustomize generator name: paired with shop-db-… as one update"; report shows `data.DB_PASSWORD: (sensitive) → (sensitive, changed)` | 1 | block / allow / allow | yes; neither value nor its base64 appears in report.md or the JSON decision |
| K-3 | `kustomize-configmap-generator` | human | paired update, not delete + create; blocked 0 of 1 | medium | no control: ConfigMap "in-place update; kustomize generator name: paired with shop-config-… as one update", plus the Deployment's `envFrom` ref update | 1 | block / allow / allow | yes |
| K-4 | `kustomize-protected-label` | human | (stand-in for TF-6) critical 0/2 → 2/2 | critical | "update of a resource with protected tag data-classification=restricted" | 2 | block / block / allow | yes |
| K-5 | `kustomize-protected-label-agent` | agent | (stand-in for TF-7) critical, denied | critical | as K-4 | denied | block / block / block | yes |
| M-1 | `mixed-helm-terraform` | human | each stack its own report | Terraform: medium; Helm: high | Terraform: change count (10 creates); Helm: `K8S-RESILIENCE.1` | TF 1, Helm 1 | TF block / allow / allow; Helm block / allow / allow | yes; no Kustomize report (not touched) |

Report scoping (the `scope` jobs' `git diff` run locally, with K2 applied): `tf-*` → Terraform only (TF-8 too:
`ci-test/scripts` is in the Terraform scope); `helm-*` → Helm only; `kustomize-*` → Kustomize only;
`mixed-helm-terraform` → Terraform and Helm.

## Expected PR checks

Red = the gate job failed (exit 1, blocked), green = passed (exit 0, allowed), skip = the PR does not touch that
stack (skipped job, counts as passing). "→" = after each approval by B, then C, in order; derived from the "Gate
with 0 / 1 / 2" column above.

| ID | `countersign-terraform` | `countersign-helm` | `countersign-kustomize` | Mergeable |
|---|---|---|---|---|
| TF-1 | green | skip | skip | at once |
| TF-2, TF-3 | red → green | skip | skip | after B |
| TF-4, TF-5 | red → green | skip | skip | after B |
| TF-6, TF-7 | green (the mismatch below: should be red) | skip | skip | at once |
| TF-8 | red → red → green | skip | skip | after B and C |
| TF-9 | red → green; after the follow-up push red again → green when B re-approves | skip | skip | after B re-approves |
| H-1 | skip | red → red → green | skip | after B and C |
| H-2..H-5 | skip | red → green | skip | after B |
| K-1, K-2 | skip | skip | red → green | after B |
| K-3 | skip | skip | red → green | after B |
| K-4 | skip | skip | red → red → green | after B and C |
| K-5 | skip | skip | red → red → red (denied) | never |
| M-1 | red → green | red → green | skip | after B |
| `ci-test-kustomize` (setup) | red (critical, agent, denied) | skip | red (critical, agent, denied) | only while the checks are not required |

If a check stays red after the approval the gate needed, re-run the workflow from the Checks tab and record it
here: GitHub documents that required checks use the latest check suite per workflow, not explicitly that a
review-triggered run replaces the `pull_request` run's check.

## Manual approval steps

| Scenario | Steps (accounts A = PR author, B and C = second accounts) | Expected verdicts |
|---|---|---|
| TF-1 | A opens, A merges | PR: check green; main: allowed, apply runs (the first apply: README, Bootstrap order) |
| TF-2, TF-3, K-3 | A opens; B approves; A merges | PR before approval: check red, 0 of 1; after B: green; main: allowed |
| TF-4, TF-5, H-2..H-5, K-1, K-2 | A opens; check 0 of 1; B approves (gate re-runs, check turns green); A merges | 0 of 1 → 1 of 1; main allowed. Merging without B: main gate exit 1 (TF-4/TF-5: and every later Terraform run on main, see above) |
| TF-6 / TF-7 | as TF-1 | low, allowed: this is the mismatch below, not a pass |
| TF-8, H-1, K-4 | A opens (0 of 2); B approves (1 of 2, still blocked); C approves (2 of 2); A merges | main allowed only with B and C |
| K-5 | A opens; B and C approve | stays denied ("no approval can allow it"); merging leaves main blocked |
| TF-9 | A pushes `tf-stale-approval`, opens the PR; B approves (1 of 1); then A pushes the follow-up: `git push origin tf-stale-approval-followup:tf-stale-approval` | the new push re-runs the gate (check red again); B's review is on the old head, so it is listed as `ignored approval: B (approved older commit <sha>, not head <sha>)` (or dismissed outright when branch protection dismisses stale approvals); 0 of 1 until B approves again. Merging without re-approval: main blocked, and every later Terraform run on main |
| M-1 | A opens; B approves; A merges | PR: `countersign-terraform` and `countersign-helm` red (0 of 1) until B; main: both gates allowed after B |
| BG-1 (after TF-4 merged without B) | main is blocked: TF-4's PR 0 of 1. A opens a new PR from main with a harmless change (an output tag); B and C approve; A merges. Then Actions > infra-countersign > Run workflow on `main`, reason `BG-1 recovery` | push run: still blocked (range high, TF-4's PR short), next step `break-glass-recovery` naming it. Manual run: ALLOWED (break-glass), 2 of 2; TF-4's PR `covered by the break-glass approvals of pull request #<new>`; `BREAK-GLASS RECOVERY` note; `decision.json` has `breakGlass` and `coveredBy`; apply runs and the range moves past both |
| BG-2 (after TF-8 merged without approvals) | main is blocked: protected path `ci-test/scripts`, critical, TF-8's PR 0 of 2. A opens `git revert -m 1 <TF-8 merge>` as a PR; B and C approve; A merges. Then the manual run with reason `BG-2 recovery` | push run: still blocked (every commit of the range is checked for protected paths, so the reverted edit still counts). Manual run: protected paths checked on the range's net diff, so `ci-test/scripts` no longer counts; ALLOWED (break-glass), TF-8's PR covered by the revert PR. Negative check before the revert: a manual run right after TF-8 stays blocked (critical, 0 approvals on the newest PR) |

## Mismatches and impossible expectations

1. **TF-6 / TF-7 cannot be critical on this stack.** The gate reads protected tags from a resource's own `tags`,
   `tags_all` or `labels` attribute (`internal/classify/classify.go`, `tags()`), and for Kubernetes objects from
   `metadata.labels`. No resource of the `random`, `null` or `local` providers has such an attribute; `local.tags`
   reaches only the `tags` output, so adding `pci = "true"` / `data-classification = "restricted"` is "only output
   changes", low. The branches are kept as the honest attempt (they show the gap: a protected tag that is only in
   locals/outputs is not seen). Testing the protected-tag rule in Terraform needs a provider whose resources carry
   `tags`/`labels` (a cloud provider: not allowed in this stack). K-4 / K-5 exercise the same policy rule on a
   Kubernetes label and give the requested 0/2 → 1/2 → 2/2 and "denied" flows.
2. **No control id** for TF-2/TF-3 (change-count threshold), TF-8 (protected path), K-2 (sensitive-type update) and
   K-3 (in-place update): the severity comes from built-in rules, not from a pack control. Expected severities match.
3. **TF-9 staleness is not reproducible locally**: typed `-approved-by` has no timestamp, so locally the follow-up
   is simply high with 1 approval allowed. The ignored-approval behaviour exists only with `-approvals-from github`.
