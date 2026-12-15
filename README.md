# countersign-demo

A scenario recording of [infra-countersign](https://github.com/BlackWebWolf/infra-countersign) v0.2 (branch `main`,
commit 563439b) run against a real Terragrunt stack: a private EKS + Yardlock stack in a private AWS test account
(Terragrunt 0.85.0, Terraform 1.14.1, AWS provider 6.74.0, four units: `network`, `ecr`, `eks`, `yardlock`). It is
a demo and a validation: every scenario prints the commands it runs and the tool's real output, checks the outcome
it claims, and the [Findings](#findings) section says where v0.2 got this stack right and where it was wrong or noisy.

Each step is a script with a sanitised expected output next to it (`scenarios/NN-name.sh`, `NN-name.expected.txt`).

**Plan only.** Nothing here applies, destroys, imports, edits state or unlocks. Every `terragrunt plan` runs with
`-lock=false` (the backend's S3 lockfile is never written); stdin is closed, so a prompt (for example to create a
state bucket) is answered "no". The stack and the infra-countersign checkout are read only: the stack's working tree
is copied once into `.state/stack/` and every scenario edits a fresh copy of that; the tool is built from
`git archive main`, never from a checkout of the repository.

## The stack, and what is real

The account has **nothing deployed**: all four units' states in S3 are empty (the stack was destroyed the day
before this recording). So:

- **Scenario 1 is fully real**: the unchanged stack planned against its real S3 state with the real `priv` profile.
  Because the states are empty, "unchanged" is the full bootstrap: 75 creates over four units, no drift.
- **Scenarios 2-8 need an applied stack** to show updates, deletes and Terraform's `action_reason`, and this demo may
  not apply. They plan against a local, **synthetic "baseline applied" state** built by
  [`scenarios/_seed.sh`](scenarios/_seed.sh) from scenario 1's real plans, using infra-countersign's own
  `scripts/scenarios/synthstate` (deterministic placeholders for values known only after apply). The seed is
  re-planned and re-synthesised until each unit plans `No changes.`, so a scenario's plan shows only its own edit.
  Configuration, provider, credentials and data sources stay real (read only); only the prior state is synthetic,
  and those plans run with `-refresh=false`.
- Scenarios 2-8 use `network`, `ecr` and `eks`. `yardlock` cannot be seeded cleanly: its write-only attributes
  (`password_wo`, `value_wo`) cannot be put in a synthetic state, so an unchanged plan keeps 7 updates with identical
  before and after. It appears only in scenario 1.
- The two units that depend on others read the dependency's outputs; in scenario 1 those are Terragrunt's mock
  outputs (the real dependencies have no state), in 2-8 the seeded outputs.

## Personas

| Persona | In the demo |
|---|---|
| alice | opens every change; commits the agent's work (with its `Co-Authored-By` trailer) |
| dave | human author of the stale branch in scenario 4 |
| bob, carol | reviewers; carol is the second human that critical agent changes need |
| Claude | the coding agent, named in the commit trailer; cannot approve |
| deploy-bot[bot] | an automation account; cannot approve |

## Prerequisites

- The stack next to this repo (`../eks-priv`, or set `STACK_SRC`) with its gitignored `settings.hcl`, and the AWS
  profile it names, with read access to the account and its state bucket.
- An infra-countersign checkout next to this repo (`../infra-countersign`, or set `IC_REPO`); `IC_REF` (default
  `main`) is built with `go build` from `git archive` into `.state/`.
- asdf with terraform 1.14.1 and terragrunt 0.85.0, go, python3, rsync, git.
- Time and memory: about 25 s per plan, plans run one at a time (two aws providers in parallel fail on a machine
  with little free memory). `make walkthrough` takes about 10 minutes.

`.state/` (gitignored, mode 0700) holds the stack copy, the per-scenario copies with their throwaway git repos,
raw plans and binary plans, seed states, signing keys and uncut logs. None of it is committed.

## The walkthrough

`make walkthrough` runs scenario 1, builds the seed, then scenarios 2 to 8. Or run one step with `make scenario-NN`
(2-8 need the seed: `make scenario-01 seed` once). Each script exits non-zero if an outcome it claims does not
happen. `make capture` re-runs everything and rewrites the expected files through the sanitiser.

| # | Step | Make target | What it proves |
|---|---|---|---|
| 1 | [baseline](scenarios/01-baseline.sh) | `scenario-01` | Real plans of all four units read and classified: **CRITICAL** overall (network, ecr, yardlock HIGH; eks CRITICAL from AWS-EKS.2). No drift (empty state). `coverage`: no blind spots. Human author: blocked with no approval, allowed with one. "Allowed with no approval if low" does not happen: a bootstrap is never low. |
| 2 | [human, low-risk edit](scenarios/02-human-low-risk.sh) | `scenario-02` | A tag on the ECR repositories: three in-place updates, **MEDIUM**, no control. `attest -git-range` reads authorship from git (human); the gate allows it with **no approval**. |
| 3 | [agent-authored edit](scenarios/03-agent-authored.sh) | `scenario-03` | The same edit with a `Co-Authored-By: Claude` trailer: agent-authored, **MEDIUM, needs one human**. Approvals by alice (change author), "Claude" (the attested agent) and `deploy-bot[bot]` are each refused by name; bob passes it. Same with `-author agent` and no git. |
| 4 | [risky edits](scenarios/04-risky-edits.sh) | `scenario-04` | EKS endpoint opened to 0.0.0.0/0 (**AWS-EKS.1, critical**), SSH from 0.0.0.0/0 (**AWS-EC2.1, critical**), ECR mutable tags and no scan on push (**AWS-ECR.3, AWS-ECR.4, high**), `s3:*` on `*` (**AWS-IAM.7, high**, plus AWS-IAM.8). Agent + critical: one approval blocks, **two humans** pass. Stale branch: deletes with `action_reason` "removed from configuration" are **HIGH** (BASE-CHANGE.1); with `-require-up-to-date main`, **CRITICAL** ("branch is behind its target"). |
| 5 | [context and severity shift](scenarios/05-context-shift.sh) | `scenario-05` | `-context env=staging` with `severity_shift: -1`: criticals stay critical, plain highs (ECR) drop to medium, highs held by a capped critical control (AWS-IAM.8 without `ci_roles`, AWS-IAM.1, AWS-EC2.1 on unknowns) stay high; `ci_roles` set, IAM.7 drops too. Every lowered reason and a note report the shift. The whole change still needs two humans. |
| 6 | [overrides](scenarios/06-overrides.sh) | `scenario-06` | A lowered control (AWS-ECR.4 to medium until 2027-06-30), a disable scoped to one address (AWS-ECR.3 for devidp until 2027-03-31) and an expired entry (ignored, noted). Each takes effect with its reason as a note and on the finding; the attestation records all three. The agent committing its own overrides file makes the change **CRITICAL** ("change modifies its own gate"). |
| 7 | [attest, gate, verify](scenarios/07-attest-gate-verify.sh) | `scenario-07` | `keygen`; a signed DSSE/in-toto attestation over two plan JSONs and two binary plans; gate with `-verify-key` allows (critical, two humans); `verify -tfplan` accepts both binary plans. Refused with exit 2: a plan JSON edited after attest, an attestation edited after signing, the wrong key, a re-planned binary plan, a plan set with one plan missing or one extra. |
| 8 | [report-only](scenarios/08-report-only.sh) | `scenario-08` | `gate -report-only -format markdown`: the MR comment, exit 0, "REPORT ONLY (would have blocked)"; `-decision-out` evidence (digests, policy, packs, time); "would allow" with two approvals; a missing change author is still an error (exit 2). |

Scenario 6's expiry dates are fixed; after 2027-03-31 its outcome changes (the disable expires).

### Expected output, in short

Step 1, baseline (real plans, real state; text output names the first control of a finding):

```
$ infra-countersign classify -pack packs/base.json -pack packs/aws.json -plan eks.json
severity: CRITICAL  (24 changes, 18 create, 6 output)
  - aws_eks_access_policy_association.admin["arn:aws:iam::000000000000:user/<user>"]: [AWS-EKS.2] EKS access must not grant cluster administrator
...
BLOCKED: critical severity, human-authored, needs 1 human approval(s), has 0
```

Step 3, agent-authored tag edit:

```
author: {"type": "agent", "agent": "claude", "signals": ["<commit>: trailer \"Co-Authored-By: Claude <noreply@anthropic.com>\""], ...}
  ! ignored approval: alice (change author alice cannot approve)
  ! ignored approval: Claude (attested agent claude cannot approve)
  ! ignored approval: deploy-bot[bot] (automation cannot approve)
BLOCKED: medium severity, agent-authored, needs 1 human approval(s), has 0
ALLOWED: medium severity, agent-authored, 1 of 1 required approvals                       (bob)
```

Step 4, risky edits (every control, from `classify -json`):

```
network  aws_vpc_security_group_ingress_rule.bastion_ssh    critical AWS-EC2.1 (critical)
network  aws_security_group.bastion                         high     AWS-EC2.1 (high)
ecr      aws_ecr_repository.repo["yardlock/devidp"]         high     AWS-ECR.3 (high), AWS-ECR.4 (high)
eks      aws_eks_cluster.main                               critical AWS-EKS.1 (critical)
eks      aws_iam_role.ebs_csi                               high     AWS-IAM.1 (high), AWS-IAM.2 (high), AWS-IAM.3 (high)
eks      aws_iam_role_policy.node_s3                        high     AWS-IAM.7 (high), AWS-IAM.8 (high)
BLOCKED: critical severity, agent-authored, needs 2 human approval(s), has 1
...
  - main: branch is behind its target: plan may undo changes already merged (it deletes resources missing from its configuration: ...)
```

Step 5, staging:

```
  - aws_ecr_repository.repo["yardlock/devidp"]: [AWS-ECR.3] ECR image tags must not be made mutable; lowered by context env=staging (severity_shift -1)
  note: context env=staging: severity_shift -1 lowered 3 finding(s); critical findings, plan-fidelity findings and protected tags are never shifted
```

Step 7, refusals:

```
infra-countersign: attestation attestation.json was made for a different plan than network.json (digest mismatch)
infra-countersign: attestation attestation.edited.json: attestation signature does not verify against the given key
infra-countersign: ecr-replanned.tfplan is not covered by attestation attestation.json (no tfplan subject with its digest)
infra-countersign: attestation attestation.json also covers plan network, which was not given to the gate
```

Step 8, the MR comment: see [08-report-only.expected.txt](scenarios/08-report-only.expected.txt).

## Findings

What v0.2 got right on this stack, and what it rated wrongly or noisily. Severity ratings are from the default policy
with `packs/base.json` and `packs/aws.json`.

### Right

- **Every risk in scenario 4 was caught by the control written for it**, at the documented severity, on real
  provider output: AWS-EKS.1 (endpoint 0.0.0.0/0, critical), AWS-EC2.1 (SSH rule, critical), AWS-ECR.3 (it knows
  the newer `MUTABLE_WITH_EXCLUSION` value), AWS-ECR.4, AWS-IAM.7 (`s3:*` on `*`).
- **Authorship and approvals**: the trailer was detected through a human commit; change author, attested agent and
  bot approvals were refused by name; critical agent changes needed two humans; a missing change author is an
  error even in report-only.
- **Stale branch**: Terraform's `delete_because_no_resource_config` became BASE-CHANGE.1 with a readable reason,
  and `-require-up-to-date` turned it critical. A deleted lifecycle policy did not trigger AWS-ECR.5 (it only
  matches create/update), which is right.
- **Binding**: signatures, plan digests, binary plans and the exact plan set were all enforced (scenario 7).
- **Tuning is visible**: overrides, disables and expired entries appear as notes, on findings and in the
  attestation; an overrides file added by the change itself is critical.
- **Coverage**: `coverage` found no resource type in these plans that no control or list mentions.

### Wrong or noisy (on this stack)

1. **A bootstrap can never be "low" and is rated critical.** The real baseline is CRITICAL because of
   **AWS-EKS.2** on `aws_eks_access_policy_association.admin` (the operator's own cluster-admin access entry, the
   only way this cluster is administered). Correct by the letter of the control, but every fresh stack and every
   new cluster pays it. AWS-EKS.2 also fires a second time on `aws_eks_access_entry.admin`, capped at high, only
   because `kubernetes_groups` is unknown until apply.
2. **Unknown policy documents make every new bucket, key and role policy a finding.** On create, attributes that
   reference not-yet-created ARNs are unknown, and fail-closed controls match:
   **BASE-EXPOSURE.3** ("Resource policies must not allow any principal", `assume: full`, so not capped) on 8
   yardlock resources plus the S3 VPC endpoint, including `aws_s3_bucket` and `aws_kms_key`, whose `policy` is a
   computed attribute nobody set; **AWS-S3.2** on both buckets and both bucket policies, **AWS-S3.3** on both buckets; **AWS-IAM.9** (5),
   **AWS-KMS.2**, and **AWS-IAM.4/7/8** on all three role policies. None of these resources allows any principal.
   The rating stays high (not critical), so the cost is review noise: 30 control matches on yardlock alone.
3. **Collateral unknowns on untouched resources.** Opening the endpoint (scenario 4) updates the cluster, which
   defers the `pod_identity_assume` data source to apply; the untouched `aws_iam_role.ebs_csi` trust policy becomes
   unknown and gets **AWS-IAM.1/2/3** (capped high). Terraform behaviour, but the finding points at a role the
   change did not edit.
4. **AWS-EC2.1 on a security group with no inline rules.** `aws_security_group.bastion` (scenario 4) and
   `aws_default_security_group.main` (baseline) have computed `ingress`, so AWS-EC2.1 matches capped at high. On the
   bastion it duplicates the real critical on the rule; on the default group, whose purpose here is to *remove*
   all rules, it is a false positive, and so is **AWS-EC2.2** ("Default security groups must not allow traffic").
5. **AWS-EC2.8 on a brand-new VPC.** Creating the default routes of a VPC that carries no traffic yet is rated
   high ("Default routes must not change unreviewed"); twice with "assumed to match" on the route tables.
6. **AWS-ECR.5 on every new lifecycle policy**, regardless of content: this one keeps the last 20 `v*` releases and
   expires nothing else. High on each of the three repositories.
7. **AWS-IAM.8 fails closed without `ci_roles`** and is critical-capped-at-high, so in scenario 5 it keeps the
   node-role policy at high in staging although AWS-IAM.7 was lowered; the shift note says "lowered 0 finding(s)"
   without saying why. Set `-context ci_roles=...` in CI (documented in the control, easy to miss).
8. **`aws_ecr_repository` is not a stateful type.** Deleting a repository deletes its images (and with
   `force_delete` it succeeds), but it is rated high, like any other delete, not critical.
9. **Small UX gaps**: `classify` takes one `-plan` while `gate` and `attest` take several; text and markdown name
   only the first control of a finding and only top-severity reasons (use `-json` for the rest); an extra,
   unattested plan given to the gate is reported as "different plan ... (digest mismatch)" instead of "not in the
   attestation"; a binary built from source reports `infra-countersign dev` (this demo stamps `main-<sha>`).

## Sanitising

[`scenarios/_capture.sh`](scenarios/_capture.sh) writes each `.expected.txt`. It reads the real account id, state
bucket, tailnet name, VPC and service CIDRs from the stack copy at run time (none of them is in this repo) and
replaces them: account id with `000000000000`, the bucket with `<state-bucket>`, tailnet and `*.ts.net` host names
with `*.example.invalid`, IAM user names in ARNs with `<user>`, OAuth client ids and personal e-mail addresses with
placeholders, digests with `sha256:<digest>`, times with `<time>`, local paths with `<demo>`. It then refuses to
write the file if the account id, the bucket, the tailnet, a `.ts.net` name, a 12-digit number other than
`000000000000`, an e-mail address outside `example.invalid`, an IAM user name or a local path is left. Commits are
checked with `gitleaks detect --no-git` and a grep for the account id.

Committed: the scenario scripts, `_lib.sh`, `_seed.sh`, `_capture.sh`, `scripts/lib.sh`, the two policy files,
this README, the Makefile and the sanitised `.expected.txt` files. Never committed: plans, states, seeds, keys,
`settings.hcl`, the stack copy.

## Repository layout

| Path | Contents |
|---|---|
| `Makefile` | every step as a target; `make help` lists them |
| `scripts/lib.sh` | tool build from `git archive`, stack copy, per-scenario run directories, `plan` (Terragrunt, `-lock=false`), `ic` |
| `scenarios/_lib.sh` | personas, packs, assertions, the four risky edits shared by scenarios 4, 5 and 8 |
| `scenarios/_seed.sh` | the synthetic "baseline applied" state, from scenario 1's real plans |
| `scenarios/_capture.sh` | runs a scenario and writes its sanitised `.expected.txt`, or fails on a leak |
| `scenarios/NN-*.sh`, `NN-*.expected.txt` | one script and expected output per step |
| `policy/staging-shift.json`, `policy/overrides.json` | the policy and overrides files of scenarios 5 and 6 |
