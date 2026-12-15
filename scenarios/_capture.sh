#!/usr/bin/env bash
# Capture a scenario's output as its .expected.txt: scenarios/_capture.sh 04-risky-edits
# Replaces the real account id with 000000000000, the state bucket with <state-bucket>, tailnet and host names with
# *.example.invalid, IAM user names, e-mail addresses and OAuth client ids with placeholders, digests and times with
# placeholders, local paths with <demo>. Then FAILS if any real value is left: the account id, the bucket, .ts.net,
# a 12-digit number other than 000000000000, an e-mail other than *@example.invalid / noreply@anthropic.com, a
# local path. The real values are read from the stack copy at run time; none of them is written in this repo.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
ensure_stack
name=$1
out=scenarios/$name.expected.txt
acct=$(stack_local account_id)
bucket=$(stack_local state_bucket)
tailnet=$(stack_local tailnet_domain)
[ -n "$acct" ] && [ -n "$bucket" ] && [ -n "$tailnet" ] || { echo "cannot read account_id, state_bucket, tailnet_domain from the stack copy" >&2; exit 1; }
region_hcl="$PRISTINE/$STACK_DIR/region.hcl"
vpc_cidr=$(sed -n 's/^ *vpc_cidr *= *"\(.*\)"/\1/p' "$region_hcl")
svc_cidr=$(sed -n 's/^ *service_cidr *= *"\(.*\)"/\1/p' "$region_hcl")
tmp=$(mktemp "$DEMO_STATE/capture.XXXXXX")
trap 'rm -f "$tmp"' EXIT
bash "scenarios/$name.sh" >"$tmp" 2>&1 || { tail -30 "$tmp" >&2; echo "scenario $name failed; not writing $out" >&2; exit 1; }

python3 -I - "$tmp" "$out" "$acct" "$bucket" "$tailnet" "$vpc_cidr" "$svc_cidr" "$DEMO_DIR" "$HOME" <<'PY'
import re, sys
src, out, acct, bucket, tailnet, vpc, svc, demo, home = sys.argv[1:]
t = open(src).read()
t = "".join(l for l in t.splitlines(True) if not l.startswith("==> building infra-countersign"))
subs = [
    (re.escape(demo), "<demo>"), (re.escape(home), "~"),
    (r"sha256:[0-9a-f]{64}", "sha256:<digest>"), (r"\b[0-9a-f]{64}\b", "<digest>"),
    (re.escape(bucket), "<state-bucket>"),
    (re.escape(acct), "000000000000"),
    (re.escape(tailnet), "example.invalid"), (r"\b(?:[a-z0-9-]+\.)+ts\.net\b", "host.example.invalid"),
    (r"(:user/)[A-Za-z0-9+=,.@_-]+", r"\1<user>"),
    (r"\b[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com\b", "<google-client-id>"),
    (r"\b[A-Za-z0-9._%+-]+@(?!example\.invalid\b)(?!anthropic\.com\b)[A-Za-z0-9.-]+\.[a-z]{2,}\b", "<email>"),
    (re.escape(vpc), "10.0.0.0/16"), (re.escape(svc), "172.16.0.0/16"),
    (r"\b\d{4}-\d{2}-\d{2}T[0-9:.]+Z\b", "<time>"),
]
for pat, rep in subs:
    t = re.sub(pat, rep, t)
leaks = []
for what, pat in [("account id", re.escape(acct)), ("state bucket", re.escape(bucket)), ("tailnet name", re.escape(tailnet)),
                  ("tailnet host", r"\.ts\.net\b"), ("local path", r"/Users/|/home/"), ("IAM user name", r":user/[^<]"),
                  ("Google client id", r"googleusercontent")]:
    if re.search(pat, t): leaks.append(what)
if any(n != "000000000000" for n in re.findall(r"(?<![0-9A-Za-z])[0-9]{12}(?![0-9A-Za-z])", t)): leaks.append("12-digit number")
for e in re.findall(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}\b", t):
    if not (e.endswith("@example.invalid") or e == "noreply@anthropic.com"): leaks.append("e-mail " + e.split("@")[1])
if leaks:
    sys.exit("LEAK in %s: %s (not written)" % (out, ", ".join(sorted(set(leaks)))))
open(out, "w").write(t)
PY
echo "wrote $out"
