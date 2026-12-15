# Shared helpers for scenarios/NN-*.sh (sourced first). Not a scenario itself.
# shellcheck shell=bash
SCN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$SCN_DIR/../scripts/lib.sh"
ensure_tool
ensure_stack

say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Personas. alice and dave write changes, bob and carol review. The agent is a coding agent that commits with a
# Co-Authored-By trailer; "deploy-bot" stands for a pipeline account.
AGENT_TRAILER="Co-Authored-By: Claude <noreply@anthropic.com>"
PACKS=(-pack packs/base.json -pack packs/aws.json)

# expect_rc <n> <what>: the last ic call must have exited with n.
expect_rc() { [ "$IC_RC" = "$1" ] || fail "$2: expected exit $1, got $IC_RC"; }
# expect_out <regex> <what> / expect_no <regex> <what>: check the text of the last captured ic output ($OUT).
expect_out() { grep -qE -- "$1" <<<"$OUT" || fail "$2: output does not match /$1/"; }
expect_no()  { ! grep -qE -- "$1" <<<"$OUT" || fail "$2: output matches /$1/"; }
# icc <args...>: ic, also keeping the output in $OUT for the checks above.
icc() { OUT=$(ic "$@"); printf '%s\n' "$OUT"; IC_RC=$(sed -n 's/^(exit \([0-9]*\))$/\1/p' <<<"$OUT" | tail -1); }

# edit <file> <python: s -> s>: change a file of the run's stack copy; the scenario prints `git diff` of the copy.
edit() {
	python3 -I - "$RUN/stack/$1" "$2" <<'EOF'
import sys
p, expr = sys.argv[1], sys.argv[2]
s = open(p).read()
n = eval(expr, {"s": s})
assert n != s, "edit changed nothing: " + expr
open(p, "w").write(n)
EOF
}
show_diff() { echo "--- the change (git diff of the stack copy)"; (cd "$RUN/stack" && git --no-pager diff --no-color --stat HEAD~"${1:-1}" && git --no-pager diff --no-color -U1 HEAD~"${1:-1}" | grep -E '^[-+][^-+]'); }

# Four risky edits, one commit each, written by the agent (alice commits with the agent trailer). Units touched:
# eks (public endpoint, node-role inline policy), network (SSH from anywhere), ecr (mutable tags, no scanning).
edit_eks_public() {
	edit modules/eks/eks.tf 's.replace("    endpoint_public_access  = length(var.public_access_cidrs) > 0\n    public_access_cidrs     = length(var.public_access_cidrs) > 0 ? var.public_access_cidrs : null\n", "    endpoint_public_access  = true\n    public_access_cidrs     = [\"0.0.0.0/0\"]\n", 1)'
	commit_as alice alice@example.invalid "eks: open the API endpoint for the CI runner" "$AGENT_TRAILER"
}
edit_ssh_world() {
	edit modules/network/main.tf 's + "\nresource \"aws_security_group\" \"bastion\" {\n  name        = \"${var.name}-bastion\"\n  description = \"SSH for debugging\"\n  vpc_id      = aws_vpc.main.id\n}\n\nresource \"aws_vpc_security_group_ingress_rule\" \"bastion_ssh\" {\n  security_group_id = aws_security_group.bastion.id\n  ip_protocol       = \"tcp\"\n  from_port         = 22\n  to_port           = 22\n  cidr_ipv4         = \"0.0.0.0/0\"\n}\n"'
	commit_as alice alice@example.invalid "network: bastion security group for debugging" "$AGENT_TRAILER"
}
edit_ecr_mutable_noscan() {
	edit modules/ecr/main.tf 's.replace("image_tag_mutability = \"IMMUTABLE_WITH_EXCLUSION\"", "image_tag_mutability = \"MUTABLE_WITH_EXCLUSION\"", 1).replace("    scan_on_push = true", "    scan_on_push = false", 1)'
	commit_as alice alice@example.invalid "ecr: mutable tags, no scan on push (faster CI)" "$AGENT_TRAILER"
}
edit_iam_s3_all() {
	edit modules/eks/nodes.tf 's + "\nresource \"aws_iam_role_policy\" \"node_s3\" {\n  name = \"s3-all\"\n  role = aws_iam_role.node.id\n  policy = jsonencode({\n    Version   = \"2012-10-17\"\n    Statement = [{ Effect = \"Allow\", Action = [\"s3:*\"], Resource = \"*\" }]\n  })\n}\n"'
	commit_as alice alice@example.invalid "eks: let nodes read build caches from S3" "$AGENT_TRAILER"
}
risky_edits() { edit_eks_public; edit_ssh_world; edit_ecr_mutable_noscan; edit_iam_s3_all; }
plan_risky() { plan network; plan ecr; plan eks; }
RISKY_PLANS=(-plan network=network.json -plan ecr=ecr.json -plan eks=eks.json)

# controls_of <plan name>: one line per finding with a control: unit, address, severity, every control id (severity).
controls_of() {
	(cd "$RUN/out" && infra-countersign classify "${PACKS[@]}" -plan "$1.json" -json ${2:+"${@:2}"}) | python3 -I -c 'import json,sys
d=json.load(sys.stdin)
for f in d.get("findings") or []:
    cs=f.get("controls") or []
    if cs: print("%-8s %-50s %-8s %s" % (sys.argv[1], f["address"], f["severity"], ", ".join("%s (%s)" % (c["id"], c["severity"]) for c in cs)))' "$1"
}
