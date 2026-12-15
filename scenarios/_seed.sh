#!/usr/bin/env bash
# Build .state/seed/<unit>.tfstate from the real baseline plans of scenario 1 (.state/runs/01-baseline/out/<unit>.json).
#
# Why: the account behind the stack has nothing deployed (every unit's state in S3 is empty), and this demo may
# never apply. A plan of an edit is then only creates. To show updates, deletes and action reasons, scenarios 2-8
# plan against a local state that says "the baseline is applied": the real baseline plan's planned values, turned
# into a state by infra-countersign's own scripts/scenarios/synthstate (placeholders for values known only after
# apply). The seed is then re-planned unchanged and re-synthesised until that plan has no resource changes, so a scenario's
# plan shows only its own edit. Configuration, provider, credentials and data sources stay real (read only).
# Only network, ecr and eks are seeded: yardlock's write-only attributes (password_wo, value_wo) cannot be put in a
# synthetic state, so an unchanged yardlock plan keeps 7 updates with identical before and after. yardlock is only
# planned for real, in scenario 1.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

BASE="$DEMO_STATE/runs/01-baseline"
for u in $UNITS; do [ -s "$BASE/out/$u.json" ] || fail "no baseline plan $u.json: run scenarios/01-baseline.sh"; done
SEED_UNITS="network ecr eks"
mkdir -p "$SEED"; rm -f "$SEED"/*.tfstate
schema="$SEED/schema.json"
if [ ! -s "$schema" ]; then
	cache=$(find "$BASE/stack/$STACK_DIR/.terragrunt-stack/yardlock/.terragrunt-cache" -mindepth 3 -maxdepth 3 -type d -name yardlock | head -1)
	terraform -chdir="$cache" providers schema -json >"$schema"
fi

# Placeholders that a provider validates: give them a valid shape.
fixup() {
	python3 -I - "$1" <<'EOF'
import json, sys
p = sys.argv[1]; st = json.load(open(p))
for r in st["resources"]:
    for i in r["instances"]:
        a = i["attributes"]
        if r["type"] == "aws_launch_template" and not str(a.get("id", "")).startswith("lt-"):
            a["id"] = "lt-0123456789abcdef0"
json.dump(st, open(p, "w"))
EOF
}

# add_outputs <plan.json> <state>: the unit's root outputs, as planned, into the seed. Dependent units then read
# them instead of the dependency mocks, so network converges first and eks after it.
add_outputs() {
	python3 -I - "$1" "$2" <<'EOF'
import json, sys
plan, st = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
def ty(v):
    if isinstance(v, bool): return "bool"
    if isinstance(v, (int, float)): return "number"
    if isinstance(v, str): return "string"
    if isinstance(v, list): return ["tuple", [ty(x) for x in v]]
    if isinstance(v, dict): return ["object", {k: ty(x) for k, x in v.items()}]
    return "string"
outs = plan.get("planned_values", {}).get("outputs", {})
st["outputs"] = {k: dict({"value": o["value"], "type": ty(o["value"])}, **({"sensitive": True} if o.get("sensitive") else {}))
                 for k, o in outs.items() if "value" in o}
st["serial"] = st.get("serial", 1) + 1
json.dump(st, open(sys.argv[2], "w"))
EOF
}

for u in $SEED_UNITS; do
	synthstate -plan "$BASE/out/$u.json" -schema "$schema" -out "$SEED/$u.tfstate" 2>/dev/null
	fixup "$SEED/$u.tfstate"
done

# Converge: plan each unit unchanged against its seed; while it has changes, re-synthesise from that plan.
for u in $SEED_UNITS; do
	for round in 1 2 3 4 5 6; do
		new_run seed-check seeded
		summary=$(plan "$u" | tail -1)
		log "seed $u round $round: $summary"
		if python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
sys.exit(any(set(rc["change"]["actions"])-{"no-op","read"} for rc in d["resource_changes"]))' "$RUN/out/$u.json"; then
			add_outputs "$RUN/out/$u.json" "$SEED/$u.tfstate"
			break
		fi
		[ "$round" = 6 ] && fail "seed for $u does not converge: $summary"
		synthstate -plan "$RUN/out/$u.json" -schema "$schema" -out "$SEED/$u.tfstate" 2>/dev/null
		fixup "$SEED/$u.tfstate"
	done
done
# Final check: with outputs in place every seeded unit plans "No changes." (dependency outputs included).
new_run seed-check seeded
for u in $SEED_UNITS; do
	summary=$(plan "$u" | tail -1)
	log "seed $u: $summary"
	case $summary in "No changes."*) ;; *) fail "seed for $u is not a no-op: $summary" ;; esac
done
rm -rf "$DEMO_STATE/runs/seed-check"
echo "seed states written to .state/seed (each unit plans with no resource changes)"
