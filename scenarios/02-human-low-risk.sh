#!/usr/bin/env bash
# Scenario 2: a human-authored, low-risk edit: a tag on the three ECR repositories.
#
# What it proves:
#   1. On the "applied" stack (seeded state, scenarios/_seed.sh) the edit is three in-place updates and nothing else.
#   2. v0.2 rates in-place updates medium ("in-place updates" in the severity table); no control matches a tag. It is
#      never low: low is reserved for plans that only create non-sensitive resources.
#   3. A human-authored medium change needs no approval: the gate allows it with none, and says so.
#   4. Authorship comes from git, not from a flag: `attest -git-range` reads alice's commit (no agent trailer) and
#      records "human"; the gate takes it from the attestation.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 02-human-low-risk seeded
edit modules/ecr/main.tf 's.replace("  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n", "  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n\n  tags = {\n    CostCenter = \"platform\"\n  }\n", 1)'
commit_as alice alice@example.invalid "ecr: tag repositories with their cost center"
show_diff

step "Plan of the edited unit (seeded state = baseline applied)"
plan ecr

step "classify"
icc classify "${PACKS[@]}" -plan ecr.json
expect_out '^severity: MEDIUM' "tag edit severity"
expect_no '\[AWS-' "no control matches a tag"

step "attest: authorship read from the commits of the change (no -author)"
icc attest "${PACKS[@]}" -plan ecr.json -git-dir ../stack -git-range HEAD~1..HEAD -out attestation.json
expect_rc 0 "attest"
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); p=s["predicate"]; print("predicateType:", s["predicateType"]); print("author:", json.dumps(p.get("author") or p.get("authorship")))' "$RUN/out/attestation.json"

step "gate on the attestation, no approval"
icc gate "${PACKS[@]}" -plan ecr.json -attestation attestation.json -git-dir ../stack -git-range HEAD~1..HEAD -change-author alice
expect_rc 0 "human medium change without approval"
expect_out 'author: +human' "authorship from git"

say
say "OK: tag edit is medium, human-authored, allowed with no approval"
