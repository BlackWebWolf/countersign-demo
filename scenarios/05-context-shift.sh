#!/usr/bin/env bash
# Scenario 5: the same risky change gated in staging, with a policy that shifts severity one level down there.
#
# What it proves:
#   1. policy/staging-shift.json: one `contexts` entry, `env=staging` -> `severity_shift: -1`. The same plans are
#      classified with -context env=production (entry does not match) and -context env=staging (it does).
#   2. Criticals stay critical in staging (AWS-EKS.1, AWS-EC2.1 on the SSH rule): a critical change is critical
#      everywhere. Plain highs drop to medium (AWS-ECR.3/4 on the repositories).
#   3. A finding held at high by a *capped critical* control is not lowered either: AWS-IAM.8 on the `s3:*` policy
#      (critical, fails closed while the `ci_roles` context is unset), and the note names it and the context key
#      that would decide it. Setting -context ci_roles=gitlab-runner scopes IAM.8 away from the node role, and that
#      finding then drops to medium.
#   4. The shift is never silent: each lowered reason ends "lowered by context env=staging (severity_shift -1)",
#      and a note names the context entry and how many findings it lowered.
#   5. Consequence at the gate: the whole agent change is still critical and needs two humans in staging; the ECR
#      unit alone drops from high to medium (still one approval, because it is agent-authored).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 05-context-shift seeded
risky_edits
echo "--- the change: the four commits of scenario 4"
(cd "$RUN/stack" && git --no-pager log --format='  %h %s' HEAD~4..HEAD)
echo "--- policy/staging-shift.json"
cat "$DEMO_DIR/policy/staging-shift.json"

step "Plans"
plan_risky

step "Findings with controls, production vs staging"
for env in production staging; do
	echo "--- -context env=$env"
	OUT=$(for u in network ecr eks; do controls_of "$u" -policy policy/staging-shift.json -context env=$env; done); printf '%s\n' "$OUT"
	if [ "$env" = staging ]; then
		expect_out 'aws_eks_cluster.main +critical' "EKS.1 stays critical"
		expect_out 'bastion_ssh +critical' "SSH rule stays critical"
		expect_out 'aws_ecr_repository.*medium' "ECR highs drop to medium"
		expect_out 'node_s3 +high' "IAM.8 fails closed without ci_roles: stays high"
	fi
done

step "staging with the CI role names set (-context ci_roles=gitlab-runner): IAM.8 no longer applies to the node role"
OUT=$(controls_of eks -policy policy/staging-shift.json -context env=staging -context ci_roles=gitlab-runner); printf '%s\n' "$OUT"
expect_out 'node_s3 +medium +AWS-IAM.7' "IAM.7 alone drops to medium"
icc classify "${PACKS[@]}" -plan eks.json -policy policy/staging-shift.json -context env=staging
expect_out 'held at high by undecided critical controls: AWS-IAM.8 \(set ci_roles to decide\)' "note names the held finding"
icc classify "${PACKS[@]}" -plan eks.json -policy policy/staging-shift.json -context env=staging -context ci_roles=gitlab-runner
expect_out 'lowered [0-9]+ finding' "note counts the lowered findings"

step "classify ecr in staging: reasons and the shift note"
icc classify "${PACKS[@]}" -plan ecr.json -policy policy/staging-shift.json -context env=staging
expect_out '^severity: MEDIUM' "ecr unit in staging"
expect_out 'lowered by context env=staging \(severity_shift -1\)' "shift spelled out in the reason"

step "gate the whole change in staging, agent-authored, one approval"
icc attest "${PACKS[@]}" "${RISKY_PLANS[@]}" -policy policy/staging-shift.json -context env=staging -git-dir ../stack -git-range HEAD~4..HEAD -out attestation.json
icc gate "${PACKS[@]}" "${RISKY_PLANS[@]}" -policy policy/staging-shift.json -context env=staging -attestation attestation.json \
	-git-dir ../stack -git-range HEAD~4..HEAD -change-author alice -approved-by bob
expect_rc 1 "critical stays critical in staging"
expect_out 'needs 2 human approval' "still two approvals"
expect_out 'severity_shift' "shift note"

say
say "OK: in staging highs drop one level, criticals do not, and every shift is reported"
