#!/usr/bin/env bash
# Scenario 7: attest -> gate -> verify, with a signing key, and what each step refuses.
#
# What it proves:
#   1. `keygen` writes an ed25519 key pair (into .state, never committed). `attest` signs a DSSE envelope over an
#      in-toto statement whose subjects are both plan JSONs and both binary plans of the change (ecr and network).
#   2. `gate -verify-key` checks the signature and re-classifies the plans itself; `verify -tfplan` right before
#      apply accepts each binary plan the attestation covers.
#   3. Refusals (exit 2, never a pass): a plan JSON edited after attest; an attestation edited after signing
#      (authorship flipped to human); the wrong public key; a binary plan of a different edit, planned after the
#      attestation; and a plan set that is not exactly the attested one (one plan missing, or one extra).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 07-attest-gate-verify seeded
edit modules/ecr/main.tf 's.replace("  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n", "  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n\n  tags = {\n    CostCenter = \"platform\"\n  }\n", 1)'
commit_as alice alice@example.invalid "ecr: tag repositories with their cost center" "$AGENT_TRAILER"
edit_ssh_world
(cd "$RUN/stack" && git --no-pager log --format='  %h %s' HEAD~2..HEAD)

step "Plans (JSON and binary)"
plan ecr
plan network

step "keygen into .state (the private key never leaves it)"
mkdir -p "$RUN/out/keys" "$RUN/out/other"
icc keygen -out keys/infra-countersign
icc keygen -out other/infra-countersign
ls "$RUN/out/keys"

P=(-plan ecr=ecr.json -plan network=network.json)
step "attest: sign both plans and both binary plans"
icc attest "${PACKS[@]}" "${P[@]}" -tfplan ecr=ecr.tfplan -tfplan network=network.tfplan -sign-key keys/infra-countersign.key \
	-git-dir ../stack -git-range HEAD~2..HEAD -out attestation.json
expect_rc 0 "attest"
python3 -I -c 'import json,sys,base64
e=json.load(open(sys.argv[1])); print("envelope payloadType:", e["payloadType"], "| signatures:", len(e["signatures"]))
s=json.loads(base64.b64decode(e["payload"])); print("statement:", s["_type"]); print("predicateType:", s["predicateType"])
for sub in s["subject"]: print("  subject:", sub["name"], "sha256:" + sub["digest"]["sha256"])
p=s["predicate"]; print("author:", p["author"]["type"], "| severity:", p["plan"]["severity"], "| tool:", p["tool"])' "$RUN/out/attestation.json"

G=(gate "${PACKS[@]}" -attestation attestation.json -verify-key keys/infra-countersign.pub -git-dir ../stack -git-range HEAD~2..HEAD -change-author alice -approved-by bob,carol)
step "gate with the verify key"
icc "${G[@]}" "${P[@]}"
expect_rc 0 "signed, two approvals"
expect_no 'NOT verified' "signature verified"

step "verify each binary plan before apply"
icc verify -attestation attestation.json -verify-key keys/infra-countersign.pub -tfplan ecr.tfplan
expect_rc 0 "verify ecr.tfplan"
icc verify -attestation attestation.json -verify-key keys/infra-countersign.pub -tfplan network.tfplan
expect_rc 0 "verify network.tfplan"

step "refused: plan JSON edited after attest (the SSH rule narrowed to 10.0.0.0/8 to look harmless)"
cp "$RUN/out/network.json" "$RUN/out/network.orig.json"
python3 -I - "$RUN/out/network.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
for rc in d["resource_changes"]:
    if rc["address"].endswith("bastion_ssh"): rc["change"]["after"]["cidr_ipv4"] = "10.0.0.0/8"
json.dump(d, open(p, "w"))
PY
icc "${G[@]}" "${P[@]}"
expect_rc 2 "tampered plan JSON"
cp "$RUN/out/network.orig.json" "$RUN/out/network.json"

step "refused: attestation edited after signing (author flipped to human)"
python3 -I - "$RUN/out/attestation.json" "$RUN/out/attestation.edited.json" <<'PY'
import json, sys, base64
e = json.load(open(sys.argv[1])); s = json.loads(base64.b64decode(e["payload"]))
s["predicate"]["author"] = {"type": "human"}
e["payload"] = base64.b64encode(json.dumps(s).encode()).decode()
json.dump(e, open(sys.argv[2], "w"))
PY
icc gate "${PACKS[@]}" "${P[@]}" -attestation attestation.edited.json -verify-key keys/infra-countersign.pub -change-author alice -approved-by bob
expect_rc 2 "edited attestation"

step "refused: the wrong public key"
icc verify -attestation attestation.json -verify-key other/infra-countersign.pub -tfplan ecr.tfplan
expect_rc 2 "wrong key"

step "refused: a binary plan of a different edit, planned after the attestation"
edit modules/ecr/main.tf 's.replace("CostCenter = \"platform\"", "CostCenter = \"finance\"", 1)'
commit_as alice alice@example.invalid "ecr: cost center is finance" "$AGENT_TRAILER"
plan ecr ecr-replanned
icc verify -attestation attestation.json -verify-key keys/infra-countersign.pub -tfplan ecr-replanned.tfplan
expect_rc 2 "re-planned binary plan"

step "refused: not exactly the attested plan set"
icc "${G[@]}" -plan ecr=ecr.json
expect_rc 2 "one plan missing"
icc "${G[@]}" "${P[@]}" -plan ecr2=ecr-replanned.json
expect_rc 2 "one plan extra"

say
say "OK: signed attestation binds the plans; gate and verify refuse edits, wrong keys, re-plans and partial sets"
