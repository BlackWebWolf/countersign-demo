#!/usr/bin/env bash
# Scenario 8: report-only, the markdown comment a merge request would get.
#
# What it proves:
#   1. `gate -report-only -format markdown` on the agent's risky change (scenario 4) never blocks (exit 0) and says
#      what it would have done: the verdict starts "REPORT ONLY (would have blocked)".
#   2. The markdown is a ready MR/PR comment: verdict, severity, top reasons, approvals table, notes.
#   3. `-decision-out` writes the decision with plan, policy and attestation digests, the CI source and the time, as
#      audit evidence next to the attestation.
#   4. With enough approvals the same comment says "would allow"; errors still exit 2 (a missing change author when
#      approvals are needed is an error, not a pass).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

new_run 08-report-only seeded
risky_edits
(cd "$RUN/stack" && git --no-pager log --format='  %h %s' HEAD~4..HEAD)

step "Plans"
plan_risky
icc attest "${PACKS[@]}" "${RISKY_PLANS[@]}" -git-dir ../stack -git-range HEAD~4..HEAD -out attestation.json

step "gate -report-only -format markdown (one approval: would have blocked)"
icc gate "${PACKS[@]}" "${RISKY_PLANS[@]}" -attestation attestation.json -git-dir ../stack -git-range HEAD~4..HEAD \
	-change-author alice -approved-by bob -report-only -format markdown -decision-out decision.json
expect_rc 0 "report-only never blocks"
expect_out 'REPORT ONLY \(would have blocked\)' "verdict"

step "the decision written by -decision-out (keys and digests)"
python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
def walk(x, p=""):
    if isinstance(x, dict):
        for k, v in x.items(): walk(v, p + "." + k if p else k)
    elif isinstance(x, list): print("%-40s [%d items]" % (p, len(x)))
    else: print("%-40s %s" % (p, str(x)[:90]))
walk(d)' "$RUN/out/decision.json" | grep -vE '^(findings|reasons|notes)\.' | head -60

step "report-only with two approvals: would allow"
icc gate "${PACKS[@]}" "${RISKY_PLANS[@]}" -attestation attestation.json -git-dir ../stack -git-range HEAD~4..HEAD \
	-change-author alice -approved-by bob,carol -report-only
expect_rc 0 "would allow"
expect_out 'REPORT ONLY \(would allow\)' "verdict"

step "report-only does not hide errors: no -change-author"
icc gate "${PACKS[@]}" "${RISKY_PLANS[@]}" -attestation attestation.json -approved-by bob -report-only
expect_rc 2 "missing change author is an error"

say
say "OK: report-only explains without blocking, the markdown is MR-ready, the decision is kept as evidence"
