# Sourced by every scenario. Runs infra-countersign v0.2 against a copy of a real Terragrunt stack.
# Nothing here applies, imports, unlocks or writes to AWS: plans only, always with -lock=false.
# No account ids, bucket names, host names or keys live in this repo; they stay in the stack copy under .state/.
set -euo pipefail

DEMO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DEMO_STATE="${DEMO_STATE:-$DEMO_DIR/.state}"
mkdir -p "$DEMO_STATE"
chmod 0700 "$DEMO_STATE"

# The stack under test (read only: copied once into .state/stack, never initialised or planned in place) and the
# infra-countersign checkout (read only: `git archive` of IC_REF into .state/src, built there).
STACK_SRC="${STACK_SRC:-$DEMO_DIR/../eks-priv}"
IC_REPO="${IC_REPO:-$DEMO_DIR/../infra-countersign}"
IC_REF="${IC_REF:-main}"
STACK_DIR="live/priv/eu-central-1"     # the region stack inside the copy
UNITS="network ecr eks yardlock"
# Fixed commit times in the throwaway repos, so commit ids in the output are the same on every run.
export GIT_AUTHOR_DATE="2026-12-01T12:00:00Z" GIT_COMMITTER_DATE="2026-12-01T12:00:00Z"

PRISTINE="$DEMO_STATE/stack"
SRC="$DEMO_STATE/src"
BIN="$DEMO_STATE/bin"
SEED="$DEMO_STATE/seed"
export PATH="$BIN:$PATH"
# Versions come from the stack's .tool-versions (asdf); pinned here so commands run from any directory.
export ASDF_TERRAFORM_VERSION="${ASDF_TERRAFORM_VERSION:-1.14.1}" ASDF_TERRAGRUNT_VERSION="${ASDF_TERRAGRUNT_VERSION:-0.85.0}"
export TF_PLUGIN_CACHE_DIR="$DEMO_STATE/plugin-cache" TF_IN_AUTOMATION=1 TF_INPUT=0 CHECKPOINT_DISABLE=1
export TG_LOG_FORMAT="${TG_LOG_FORMAT:-bare}" TG_NO_COLOR=1
mkdir -p "$TF_PLUGIN_CACHE_DIR"
# The gate reads these from the environment; a stray value would change a scenario.
unset INFRA_COUNTERSIGN_CONTEXT INFRA_COUNTERSIGN_RULES INFRA_COUNTERSIGN_PACKS INFRA_COUNTERSIGN_OVERRIDES \
	INFRA_COUNTERSIGN_APPROVED_BY INFRA_COUNTERSIGN_AGENT_IDENTITIES INFRA_COUNTERSIGN_SIGNING_KEY \
	INFRA_COUNTERSIGN_VERIFY_KEY INFRA_COUNTERSIGN_POLICY_REF 2>/dev/null || true

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# ensure_tool: infra-countersign from IC_REF of the checkout (never its working tree, never a branch checkout there).
ensure_tool() {
	local want have
	want=$(git -C "$IC_REPO" rev-parse --short "$IC_REF")
	have=$(cat "$SRC/.ref" 2>/dev/null || true)
	if [ "$want" != "$have" ] || [ ! -x "$BIN/infra-countersign" ]; then
		log "building infra-countersign $IC_REF ($want) from a git archive into .state/src"
		rm -rf "$SRC"; mkdir -p "$SRC" "$BIN"
		git -C "$IC_REPO" archive "$IC_REF" | tar -x -C "$SRC"
		(cd "$SRC" && CGO_ENABLED=0 go build -ldflags "-X main.version=$IC_REF-$want" -o "$BIN/infra-countersign" . && go build -o "$BIN/synthstate" ./scripts/scenarios/synthstate)
		echo "$want" >"$SRC/.ref"
	fi
}

# ensure_stack: the private copy of the stack's working tree (caches, .git and local/ secrets left out).
ensure_stack() {
	[ -f "$PRISTINE/root.hcl" ] && return 0
	[ -f "$STACK_SRC/root.hcl" ] || die "no stack at $STACK_SRC (set STACK_SRC)"
	log "copying the stack's working tree into .state/stack (read only on the source)"
	mkdir -p "$PRISTINE"
	rsync -a --exclude .terragrunt-cache --exclude .terraform --exclude .git --exclude .terragrunt-stack \
		--exclude /local/ "$STACK_SRC/" "$PRISTINE/"
}

# Values of the real account, read from the copy at run time, for the sanitiser and its leak check.
stack_local() { sed -n "s/^ *$1 *= *\"\(.*\)\"/\1/p" "$PRISTINE/live/priv/account.hcl" | head -1; }

# new_run <name> [real|seeded]: a fresh copy of the stack in .state/runs/<name>/stack, as a throwaway git repo whose
# first commit (by "base") is the unchanged stack. `seeded` switches the S3 backend to a local state seeded from the
# real baseline plan (see scenarios/_seed.sh): the account has nothing deployed, so updates and deletes need a state.
new_run() {
	local name=$1 mode=${2:-seeded}
	RUN="$DEMO_STATE/runs/$name"; RUN_MODE=$mode
	rm -rf "$RUN"; mkdir -p "$RUN/out" "$RUN/tfstate"
	rsync -a "$PRISTINE/" "$RUN/stack/"
	if [ "$mode" = seeded ]; then
		[ -s "$SEED/ecr.tfstate" ] || die "no seed state: run scenarios/01-baseline.sh first (it builds .state/seed)"
		local_backend "$RUN/stack/root.hcl"
		cp "$SEED"/*.tfstate "$RUN/tfstate/"
	fi
	ln -s "$SRC/packs" "$RUN/out/packs"; ln -s "$SRC/controls" "$RUN/out/controls"
	ln -s "$DEMO_DIR/policy" "$RUN/out/policy"
	(cd "$RUN/stack" && git init -q -b main && git add -A && git -c user.name=base -c user.email=base@example.invalid commit -qm "stack as copied")
	export SEED_STATE_DIR="$RUN/tfstate" RUN RUN_MODE
}

# local_backend <root.hcl>: replace the S3 remote_state with a local one under $SEED_STATE_DIR (copy only).
local_backend() {
	python3 -I - "$1" <<'EOF'
import re, sys
p = sys.argv[1]; s = open(p).read()
new = '''remote_state {
  backend = "local"
  generate = {
    path      = "backend.tf"
    if_exists = "overwrite_terragrunt"
  }
  config = {
    path = "${get_env("SEED_STATE_DIR")}/${local.unit}.tfstate"
  }
}'''
s2 = re.sub(r'remote_state \{.*?\n\}', new, s, count=1, flags=re.S)
assert s2 != s, "remote_state block not found"
open(p, 'w').write(s2)
EOF
}

# commit_as <name> <email> <message> [trailer]: commit the edits in the run's stack (the change under review).
commit_as() {
	local msg=$3
	[ -n "${4:-}" ] && msg=$(printf '%s\n\n%s' "$3" "$4")
	(cd "$RUN/stack" && git add -A && git -c user.name="$1" -c user.email="$2" commit -qm "$msg")
}

# plan <unit> [name]: terragrunt plan of one unit of the run's stack, -lock=false always (seeded: also -refresh=false,
# the state is synthetic). Writes out/<name>.tfplan and out/<name>.json; prints the plan summary line.
plan() {
	local unit=$1 name=${2:-$1} sd="$RUN/stack/$STACK_DIR" extra=() cache
	[ -d "$sd/.terragrunt-stack/$unit" ] || (cd "$sd" && terragrunt stack generate </dev/null >"$RUN/out/stack-generate.log" 2>&1) \
		|| die "stack generate failed: $RUN/out/stack-generate.log"
	[ "$RUN_MODE" = seeded ] && extra=(-refresh=false)
	echo "--- terragrunt plan -lock=false ${extra[*]:+${extra[*]} }($unit)"
	if ! (cd "$sd/.terragrunt-stack/$unit" && terragrunt plan -lock=false ${extra[@]+"${extra[@]}"} -input=false -no-color \
		-out="$RUN/out/$name.tfplan" </dev/null >"$RUN/out/$name.plan.log" 2>&1); then
		tail -20 "$RUN/out/$name.plan.log" >&2; die "plan of $unit failed (full log: $RUN/out/$name.plan.log)"
	fi
	grep -hoE '(Plan: .*|No changes\..*)$' "$RUN/out/$name.plan.log" | head -1 | grep . \
		|| { grep -q 'Changes to Outputs' "$RUN/out/$name.plan.log" && echo "No resource changes (outputs only)."; }
	# `terragrunt show` refuses the dependency mocks outside init/plan; terraform show in the unit's cache dir does not.
	cache=$(find "$sd/.terragrunt-stack/$unit/.terragrunt-cache" -mindepth 3 -maxdepth 3 -type d -name "$unit" | head -1)
	terraform -chdir="$cache" show -json "$RUN/out/$name.tfplan" >"$RUN/out/$name.json"
}

# ic <args...>: print the command (paths relative to out/), run it in out/, print its exit code. Never fails the script.
IC_RC=0
ic() {
	printf '$ infra-countersign %s\n' "$*"
	set +e
	(cd "$RUN/out" && infra-countersign "$@" 2>&1)
	IC_RC=$?
	set -e
	printf '(exit %s)\n' "$IC_RC"
}
