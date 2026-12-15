#!/usr/bin/env bash
# Scenario 3: the same tag edit, written by a coding agent (a Co-Authored-By trailer on alice's commit).
#
# What it proves:
#   1. `attest -git-range` finds the agent trailer and records the change as agent-authored, though alice committed.
#   2. Same plan, same severity (medium), but an agent-authored medium change needs one human approval.
#   3. Who cannot approve: alice (the change author and commit author), the agent named in the attestation
#      ("Claude"), and a bot account. Each is refused by name, and the gate stays blocked.
#   4. A named human who did not write the change (bob) passes it.
#   5. Without git (an agent harness that passes `-author agent`), the result is the same.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 03-agent-authored seeded
edit modules/ecr/main.tf 's.replace("  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n", "  image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"\n\n  tags = {\n    CostCenter = \"platform\"\n  }\n", 1)'
commit_as alice alice@example.invalid "ecr: tag repositories with their cost center" "$AGENT_TRAILER"
echo "--- the commit"
(cd "$RUN/stack" && git --no-pager log -1 --format='author: %an <%ae>%n%B')
show_diff

step "Plan of the edited unit"
plan ecr

step "attest: the trailer makes the change agent-authored"
icc attest "${PACKS[@]}" -plan ecr.json -git-dir ../stack -git-range HEAD~1..HEAD -out attestation.json
expect_out 'agent-authored' "agent detected from the trailer"
python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1]))["predicate"]; print("author:", json.dumps(p["author"]))' "$RUN/out/attestation.json"

G=(gate "${PACKS[@]}" -plan ecr.json -attestation attestation.json -git-dir ../stack -git-range HEAD~1..HEAD -change-author alice)

step "gate, no approval"
icc "${G[@]}"
expect_rc 1 "agent medium change without approval"

step "gate, approved by the change author (alice)"
icc "${G[@]}" -approved-by alice
expect_rc 1 "self-approval"

step "gate, approved by the agent (Claude) and by a bot"
icc "${G[@]}" -approved-by 'Claude,deploy-bot[bot]'
expect_rc 1 "agent and bot approvals"

step "gate, approved by bob"
icc "${G[@]}" -approved-by bob
expect_rc 0 "bob approves"

step "Without git: an agent harness passes -author agent"
icc gate "${PACKS[@]}" -plan ecr.json -author agent -change-author alice
expect_rc 1 "-author agent, no approval"
icc gate "${PACKS[@]}" -plan ecr.json -author agent -change-author alice -approved-by bob
expect_rc 0 "-author agent, bob approves"

say
say "OK: agent-authored medium change needs a human approval; author, agent and bot approvals do not count"
