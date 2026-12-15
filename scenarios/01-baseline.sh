#!/usr/bin/env bash
# Scenario 1: baseline. The unchanged stack, planned for real against its S3 backend, classified and gated.
#
# What it proves:
#   1. infra-countersign reads real Terragrunt plans (Terraform 1.14, AWS provider 6.x): four units, one plan each,
#      planned against the real state in the real account with -lock=false (no lockfile is written).
#   2. What v0.2 says about the stack as it is today. The account has nothing deployed (every unit's state is
#      empty), so the "unchanged" plan is the full bootstrap: every resource is a create, there is no drift.
#   3. `coverage` lists the resource types no control and no built-in list mentions (blind spots).
#   4. Gated as a human author with no approval: a bootstrap that creates IAM, KMS, security groups and an EKS
#      cluster-admin access entry is not low. v0.2 rates it critical (AWS-EKS.2) and blocks until one human approves;
#      with one approval (bob) it passes. The README's "Findings" says which of these ratings are noise.
# Afterwards the real plans seed the synthetic "applied" state of scenarios 2-8 (scenarios/_seed.sh).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 01-baseline real
step "Real plans, unchanged stack, real S3 state (read only, -lock=false)"
for u in $UNITS; do plan "$u"; done

step "Prior state and drift, from the plan JSON"
for u in $UNITS; do
	python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
ps=d.get("prior_state",{}).get("values",{}).get("root_module",{})
n=sum(1 for r in ps.get("resources",[]) if r.get("mode")=="managed")
acts={}
for rc in d["resource_changes"]:
    a="/".join(rc["change"]["actions"]); acts[a]=acts.get(a,0)+1
print("%-9s managed resources in prior state: %d, drift entries: %d, actions: %s" % (sys.argv[2], n, len(d.get("resource_drift",[])), acts))' "$RUN/out/$u.json" "$u"
done

step "classify, one unit at a time (classify takes a single -plan)"
for u in $UNITS; do icc classify "${PACKS[@]}" -plan "$u.json"; done

step "every control that matched, per unit (text output names only the first control of a finding)"
for u in $UNITS; do
	(cd "$RUN/out" && infra-countersign classify "${PACKS[@]}" -plan "$u.json" -json) | python3 -I -c 'import json,sys
d=json.load(sys.stdin); seen={}
for f in d.get("findings") or []:
    for c in f.get("controls") or []:
        k=(c["id"],c["severity"]); seen[k]=seen.get(k,0)+1
print("%-9s %s" % (sys.argv[1], ", ".join("%s (%s) x%d" % (i,s,n) for (i,s),n in sorted(seen.items())) or "no controls"))' "$u"
done

step "coverage: resource types in these plans that no control mentions"
for u in $UNITS; do icc coverage "${PACKS[@]}" -plan "$u.json"; done

step "gate, all four plans as one change, human author, no approval"
icc gate "${PACKS[@]}" -plan network=network.json -plan ecr=ecr.json -plan eks=eks.json -plan yardlock=yardlock.json \
	-author human -change-author alice
expect_rc 1 "baseline without approval"
expect_out 'AWS-EKS.2' "cluster-admin access entry"

step "gate, same, with one human approval"
icc gate "${PACKS[@]}" -plan network=network.json -plan ecr=ecr.json -plan eks=eks.json -plan yardlock=yardlock.json \
	-author human -change-author alice -approved-by bob
expect_rc 0 "baseline with bob's approval"

say
say "OK: real plans read; bootstrap rated critical, needs one human approval as a human-authored change"
