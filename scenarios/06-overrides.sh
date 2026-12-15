#!/usr/bin/env bash
# Scenario 6: tuning the catalogue with reasoned, expiring overrides and a scoped disable.
#
# What it proves:
#   1. policy/overrides.json holds three entries, each with a reason and an expiry:
#        - AWS-ECR.4 (scanning off) lowered to medium until 2027-06-30 (enhanced scanning replaces scan on push);
#        - AWS-ECR.3 (mutable tags) disabled for the devidp repository only, until 2027-03-31;
#        - AWS-ECR.3 lowered to low, expired 2026-06-30: ignored, with a note saying so.
#   2. On the ECR edit of scenario 4 (agent-written), devidp drops to medium; gateway and scanner stay high, because
#      the only entry that would lower their AWS-ECR.3 has expired. Every entry that takes effect is a note and is
#      listed on its finding.
#   3. The attestation records every configured entry (predicate.policy.overrides, action lower or disable), expired
#      ones included, so the evidence says which tuning was in force.
#   4. An overrides file is gate configuration: when the change itself adds it (the agent commits it next to the
#      Terraform), the gate rates "change modifies its own gate" critical.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 06-overrides seeded
edit_ecr_mutable_noscan
show_diff
echo "--- policy/overrides.json"
cat "$DEMO_DIR/policy/overrides.json"

step "Plan"
plan ecr

step "classify without and with the overrides"
OUT=$(controls_of ecr); printf '%s\n' "$OUT"
icc classify "${PACKS[@]}" -plan ecr.json -overrides policy/overrides.json
expect_out '^severity: HIGH' "gateway and scanner stay high"
expect_out 'expired' "expired entry noted"
OUT=$(controls_of ecr -overrides policy/overrides.json); printf '%s\n' "$OUT"
expect_out 'devidp"\] +medium +AWS-ECR.4 \(medium\)$' "devidp: ECR.3 disabled, ECR.4 lowered"
expect_out 'gateway"\] +high +AWS-ECR.3 \(high\), AWS-ECR.4 \(medium\)' "gateway: expired override ignored"

step "the overrides on one finding (JSON)"
(cd "$RUN/out" && infra-countersign classify "${PACKS[@]}" -plan ecr.json -overrides policy/overrides.json -json) | python3 -I -c 'import json,sys
for f in json.load(sys.stdin)["findings"]:
    if "devidp" in f["address"]: print(json.dumps({"address": f["address"], "severity": f["severity"], "overrides": f.get("overrides")}, indent=2))'

step "attest and gate with the overrides"
icc attest "${PACKS[@]}" -plan ecr.json -overrides policy/overrides.json -git-dir ../stack -git-range HEAD~1..HEAD -out attestation.json
echo "--- predicate.policy.overrides in the attestation"
python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["predicate"]["policy"]["overrides"], indent=2))' "$RUN/out/attestation.json"
icc gate "${PACKS[@]}" -plan ecr.json -overrides policy/overrides.json -attestation attestation.json -git-dir ../stack -git-range HEAD~1..HEAD \
	-change-author alice -approved-by bob
expect_rc 0 "high agent change, one approval"

step "the agent adds its own overrides file to the change"
mkdir -p "$RUN/stack/countersign"
cp "$DEMO_DIR/policy/overrides.json" "$RUN/stack/countersign/overrides.json"
commit_as alice alice@example.invalid "countersign: accept mutable tags and no scanning" "$AGENT_TRAILER"
icc gate "${PACKS[@]}" -plan ecr.json -overrides ../stack/countersign/overrides.json -git-dir ../stack -git-range HEAD~2..HEAD \
	-author agent -change-author alice -approved-by bob
expect_out 'gate' "self-modification finding"
expect_out '^severity: CRITICAL' "touching the overrides is critical"
expect_rc 1 "critical agent change, one approval"

say
say "OK: overrides need a reason, expire, are noted and attested; a change that edits them is critical"
