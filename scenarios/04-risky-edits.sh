#!/usr/bin/env bash
# Scenario 4: risky edits, each rated by the control catalogue; then a stale branch that deletes what main added.
#
# What it proves:
#   1. Four agent-written commits on the applied stack, one per risk: the EKS API endpoint opened to 0.0.0.0/0,
#      a security group opening SSH (22) to the world, ECR tags made mutable with scan-on-push off, and an IAM
#      inline policy granting `s3:*` on `*`. Each finding names the control that matched (AWS-EKS.1, AWS-EC2.1,
#      AWS-ECR.3, AWS-ECR.4, AWS-IAM.7) and its severity.
#   2. Critical + agent-authored needs two distinct humans: one approval blocks, bob and carol pass.
#   3. A stale branch: cut before main added the ECR lifecycle policies (now applied), it plans their deletion with
#      Terraform's action_reason "removed from configuration". Alone that is high; with -require-up-to-date main
#      the gate adds "branch is behind its target" as critical, because the plan deletes resources missing from
#      its configuration.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 04-risky-edits seeded
risky_edits
echo "--- the change: four commits"
(cd "$RUN/stack" && git --no-pager log --format='  %h %s' HEAD~4..HEAD)
show_diff 4

step "Plans of the three touched units"
plan_risky

step "classify each unit"
icc classify "${PACKS[@]}" -plan eks.json
expect_out '^severity: CRITICAL' "eks"
expect_out 'AWS-EKS.1' "public endpoint control"
icc classify "${PACKS[@]}" -plan network.json
expect_out 'AWS-EC2.1' "SSH to the world"
icc classify "${PACKS[@]}" -plan ecr.json
expect_out 'AWS-ECR.3' "mutable tags"

step "every control that matched, with its severity (JSON; text output names only the first)"
OUT=$(for u in network ecr eks; do controls_of "$u"; done); printf '%s\n' "$OUT"
expect_out 'aws_ecr_repository.*AWS-ECR.4' "scanning off"
expect_out 'node_s3.*AWS-IAM.7' "s3:* on *"
expect_out 'bastion_ssh +critical' "SSH to the world is critical"

step "attest the change (agent-authored from the trailers)"
icc attest "${PACKS[@]}" "${RISKY_PLANS[@]}" -git-dir ../stack -git-range HEAD~4..HEAD -out attestation.json
expect_out 'critical severity, agent-authored' "attest"

G=(gate "${PACKS[@]}" "${RISKY_PLANS[@]}" -attestation attestation.json -git-dir ../stack -git-range HEAD~4..HEAD -change-author alice)
step "gate, one human approval"
icc "${G[@]}" -approved-by bob
expect_rc 1 "critical agent change with one approval"
expect_out 'needs 2 human approval' "two approvals required"

step "gate, two human approvals"
icc "${G[@]}" -approved-by bob,carol
expect_rc 0 "critical agent change with two approvals"

# ---------------------------------------------------------------- stale branch
step "Stale branch: main added ECR lifecycle policies after the branch was cut"
new_run 04-stale-branch seeded
(
	cd "$RUN/stack"
	git checkout -q --orphan history
	python3 -I - modules/ecr/main.tf <<'EOF'
import re, sys
p = sys.argv[1]; s = open(p).read()
n = re.sub(r'# Only release tags expire;.*?(?=\noutput )', '', s, count=1, flags=re.S)
assert n != s, "lifecycle block not found"
open(p, "w").write(n)
EOF
	git add -A && git -c user.name=base -c user.email=base@example.invalid commit -qm "stack before lifecycle policies"
	base=$(git rev-parse HEAD)
	git checkout -q main -- modules/ecr/main.tf
	git -c user.name=bob -c user.email=bob@example.invalid commit -qam "ecr: expire old releases (applied)"
	git branch -q -f main HEAD && git checkout -q main && git branch -q -D history
	git checkout -q -b feature "$base"
)
edit modules/ecr/main.tf 's.replace("  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n", "  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n\n  tags = {\n    CostCenter = \"platform\"\n  }\n", 1)'
commit_as dave dave@example.invalid "ecr: tag repositories with their cost center"
echo "--- history (feature was cut before main's last commit)"
(cd "$RUN/stack" && git --no-pager log --graph --all --format='%h %s (%an)%d')
plan ecr
python3 -I -c 'import json,sys
for rc in json.load(open(sys.argv[1]))["resource_changes"]:
    if "delete" in rc["change"]["actions"]: print("  %s: %s, action_reason=%s" % (rc["address"], "/".join(rc["change"]["actions"]), rc.get("action_reason")))' "$RUN/out/ecr.json"

step "gate, human author, one approval, no up-to-date check"
icc gate "${PACKS[@]}" -plan ecr.json -git-dir ../stack -git-range main..HEAD -author human -change-author dave -approved-by bob
expect_out 'removed from configuration' "action_reason spelled out"
expect_rc 0 "stale delete, human, one approval (high)"

step "gate, same, with -require-up-to-date main"
icc gate "${PACKS[@]}" -plan ecr.json -git-dir ../stack -git-range main..HEAD -require-up-to-date main -author human -change-author dave -approved-by bob
expect_out 'behind its target' "stale branch finding"
expect_out '^severity: CRITICAL' "stale delete is critical"

say
say "OK: each risk named by its control; critical agent change needs two humans; stale-branch delete is critical"
