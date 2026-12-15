#!/bin/sh
# TEST-ONLY (not in the shipped examples): rebuild the "deployed" state of the
# base ref into ./terraform.tfstate, so the plan of this commit shows the diff
# against base instead of a full create from empty state.
#   scripts/seed-state.sh <base-ref>
# Applies the base ref's Terraform config (random/null/local only, no cloud)
# in a temporary directory. TF_VAR_out_dir must be absolute so the seeded
# local_file and the later plan point at the same path.
set -eu
base=$1
: "${TF_VAR_out_dir:?TF_VAR_out_dir must be set (absolute path)}"
case $TF_VAR_out_dir in /*) ;; *) echo "seed-state: TF_VAR_out_dir must be absolute" >&2; exit 2 ;; esac
rm -f terraform.tfstate terraform.tfstate.backup
if ! git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then
	echo "seed-state: base $base not found: planning against empty state" >&2
	exit 0
fi
prefix=$(git rev-parse --show-prefix)
if ! git -C "$(git rev-parse --show-toplevel)" cat-file -e "$base:$prefix" 2>/dev/null; then
	echo "seed-state: ${prefix:-the repository root} does not exist at $base: planning against empty state" >&2
	exit 0
fi
seed=$(mktemp -d)
trap 'rm -rf "$seed"' EXIT INT TERM
# From the top level: in a subdirectory git archive filters even a tree object by the cwd.
git -C "$(git rev-parse --show-toplevel)" archive "$base:$prefix" | tar -x -C "$seed"
if ! ls "$seed"/*.tf >/dev/null 2>&1; then
	echo "seed-state: no Terraform config at $base: planning against empty state" >&2
	exit 0
fi
terraform -chdir="$seed" init -input=false >/dev/null
terraform -chdir="$seed" apply -input=false -auto-approve >/dev/null
cp "$seed/terraform.tfstate" terraform.tfstate
echo "seed-state: state seeded from $base ($(git rev-parse --short "$base"))" >&2
