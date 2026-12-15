# countersign-demo

A scenario recording of [infra-countersign](https://github.com/BlackWebWolf/infra-countersign) run against a real Terragrunt stack: a private EKS + Yardlock stack in a private AWS test account
(Terragrunt 0.85.0, Terraform 1.14.1, AWS provider 6.74.0, four units: `network`, `ecr`, `eks`, `yardlock`). It is
a demo and a validation: every scenario prints the commands it runs and the tool's real output, checks the outcome
it claims, and the [Findings](#findings) section says where the tool got this stack right and where it was wrong or noisy.

The first run used v0.2 (`main`, 563439b) and found nine rating problems on this stack. They were fixed on branch
`k8s-input`, and the outputs here are from the re-run on that build (4d85282). [Findings](#findings) lists each
problem with what changed.

Each step is a script with a sanitised expected output next to it (`scenarios/NN-name.sh`, `NN-name.expected.txt`).

**Plan only.** Nothing here applies, destroys, imports, edits state or unlocks. Every `terragrunt plan` runs with
`-lock=false` (the backend's S3 lockfile is never written); stdin is closed, so a prompt (for example to create a
state bucket) is answered "no". The stack and the infra-countersign checkout are read only: the stack's working tree
is copied once into `.state/stack/` and every scenario edits a fresh copy of that; the tool is built from
`git archive $IC_REF`, never from a checkout of the repository.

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

Step 1, baseline (real plans, real state):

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
ecr      aws_ecr_repository.repo["yardlock/devidp"]         high     AWS-ECR.3 (high), AWS-ECR.4 (high)
eks      aws_eks_cluster.main                               critical AWS-EKS.1 (critical)
eks      aws_iam_role_policy.node_s3                        high     AWS-IAM.7 (high), AWS-IAM.8 (high)
BLOCKED: critical severity, agent-authored, needs 2 human approval(s), has 1
...
  - main: branch is behind its target: plan may undo changes already merged (it deletes resources missing from its configuration: ...)
```

Step 5, staging:

```
  note: context env=staging: severity_shift -1 lowered 1 finding(s); 1 held at high by undecided critical controls: AWS-IAM.8 (set ci_roles to decide); ...
  - aws_ecr_repository.repo["yardlock/devidp"]: [AWS-ECR.3, AWS-ECR.4] ECR image tags must not be made mutable; lowered by context env=staging (severity_shift -1)
```

Step 7, refusals:

```
infra-countersign: attestation attestation.json was made for a different plan than network.json (digest mismatch)
infra-countersign: attestation attestation.edited.json: attestation signature does not verify against the given key
infra-countersign: ecr-replanned.tfplan is not covered by attestation attestation.json (no tfplan subject with its digest)
infra-countersign: attestation attestation.json also covers plan network, which was not given to the gate
infra-countersign: plan ecr-replanned.json is not in the attestation attestation.json
```

Step 8, the MR comment: see [08-report-only.expected.txt](scenarios/08-report-only.expected.txt).

## Findings

What the tool got right on this stack, and what the first (v0.2) run rated wrongly or noisily, with what changed.
Severity ratings are from the default policy with `packs/base.json` and `packs/aws.json`.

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

### Wrong or noisy in the first run, and what changed

| # | First run (v0.2) | Now |
|---|---|---|
| 1 | Every bootstrap critical through AWS-EKS.2 (the operator's own cluster-admin access entry); EKS.2 also fired a second time on the access entry because `kubernetes_groups` is unknown | **Open, by design**: granting cluster-admin is critical. The second, unknown-only match is gone |
| 2 | Unknown policy documents made every new bucket, key and role policy a finding: 30 control matches on yardlock, BASE-EXPOSURE.3 even on `aws_s3_bucket` and `aws_kms_key`, whose policy nobody set | **Fixed in part**: an argument the configuration does not set is the provider default on create, not unknown. 18 matches remain, on policies built from ARNs of resources still being created; those are genuinely unknown and stay capped at high |
| 3 | Opening the endpoint deferred a data source, and the untouched `aws_iam_role.ebs_csi` trust policy got AWS-IAM.1/2/3 | **Fixed**: a policy unknown only because its document is re-read during apply is rated on its current value when the document renders that same policy |
| 4 | AWS-EC2.1 on security groups with no inline rules; AWS-EC2.2 on the default group that removes all rules | **Fixed**: a rule set unknown as a whole is ignored; EC2.2 checks rules one by one |
| 5 | AWS-EC2.8 on the default routes of a brand-new VPC | **Fixed**: EC2.8 needs an existing route table. Network bootstrap: high → medium (batch size only) |
| 6 | AWS-ECR.5 on every new lifecycle policy | **Fixed**: only rules that age out tagged images or count all images match. ECR bootstrap: high → low |
| 7 | AWS-IAM.8 held a staging finding at high and the note said "lowered 0" without saying why | **Fixed**: the note names the held control and the context key that decides it (`set ci_roles to decide`) |
| 8 | Deleting an `aws_ecr_repository` (and its images) was high | **Fixed**: it is a stateful type, so delete is critical |
| 9 | Text named only the first control; an extra plan was "digest mismatch"; `classify` takes one `-plan` | **Fixed in part**: every control is named; an extra plan is "not in the attestation". `classify` still takes one plan |

Overall severities per scenario did not change: the baseline and the risky edits are still critical, and every
risk in scenario 4 is still caught by its control.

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
