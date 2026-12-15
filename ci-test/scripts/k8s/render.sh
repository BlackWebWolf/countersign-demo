#!/bin/sh
# Render the two sides of a Kubernetes change into the JSON sets that
# `infra-countersign classify -k8s-before/-k8s-after` reads, with no cluster
# access:
#
#   scripts/k8s/render.sh helm -out DIR -release NAME -namespace NS \
#       [-before-chart REF [-before-version V] [-before-values FILE]...] \
#       -after-chart REF [-after-version V] [-after-values FILE]... \
#       [-before-repository URL] [-after-repository URL] \
#       [-operation install|upgrade|rollback|uninstall] [-skip-crds] [-kube-version 1.34.0]
#
#   scripts/k8s/render.sh kustomize -out DIR -before-dir DIR -after-dir DIR
#   scripts/k8s/render.sh kustomize -out DIR -dir PATH -base REF [-head REF]
#
# helm: REF is a chart directory, repo/chart (a `helm repo add` name) or an
# oci:// reference. Both sides are rendered with `helm template --include-crds
# --skip-tests` and the same --kube-version, then converted with yq. Without
# -before-chart the change is a first install: before.json is [] and the
# operation defaults to install. DIR/release.json is the release metadata for
# `-k8s-release`: chart name, versions and app versions from `helm show chart`,
# the repository (derived from REF unless given), the operation and the CRDs
# each side ships in crds/ (what --include-crds adds). Helm 3 and Helm 4 both
# work; the version in use is printed.
#
# kustomize: `kubectl kustomize` of two directories, or of PATH in two git
# refs of the repository holding PATH: -base is the target branch, -head the
# change (default: the working tree). Refs are exported with `git archive`
# into temporary directories, so the working tree and its git state are not
# touched.
#
# Writes DIR/before.json and DIR/after.json (one JSON array each). Fails when
# helm, kubectl or yq is missing, when a render fails, or when an output
# holds a local path, the user name or the host name. Paths must not contain
# whitespace.
set -eu

usage() {
	sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
}
die() {
	echo "render.sh: $*" >&2
	exit 2
}
need() {
	for t in "$@"; do
		command -v "$t" >/dev/null 2>&1 || die "$t is not installed (needed for this mode)"
	done
}

[ $# -ge 1 ] || usage
mode=$1
shift

out= release= namespace= before_chart= after_chart= before_version= after_version=
before_values= after_values= before_repo= after_repo= operation= skip_crds=false kube_version=1.34.0
before_dir= after_dir= dir= base= head=
while [ $# -gt 0 ]; do
	case $1 in
	-skip-crds) skip_crds=true; shift; continue ;;
	-h | -help | --help) usage ;;
	esac
	[ $# -ge 2 ] || die "$1 needs a value"
	case $1 in
	-out) out=$2 ;;
	-release) release=$2 ;;
	-namespace) namespace=$2 ;;
	-before-chart) before_chart=$2 ;;
	-after-chart) after_chart=$2 ;;
	-before-version) before_version=$2 ;;
	-after-version) after_version=$2 ;;
	-before-values) before_values="$before_values $2" ;;
	-after-values) after_values="$after_values $2" ;;
	-before-repository) before_repo=$2 ;;
	-after-repository) after_repo=$2 ;;
	-operation) operation=$2 ;;
	-kube-version) kube_version=$2 ;;
	-before-dir) before_dir=$2 ;;
	-after-dir) after_dir=$2 ;;
	-dir) dir=$2 ;;
	-base) base=$2 ;;
	-head) head=$2 ;;
	*) die "unknown flag $1" ;;
	esac
	shift 2
done
[ -n "$out" ] || die "-out is required"
mkdir -p "$out"

# No cluster may be contacted, whatever the caller's environment holds.
export KUBECONFIG=/dev/null
need yq

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM

# YAML stream on stdin -> one JSON array (empty documents dropped).
tojson() {
	yq ea -o=json -I=2 '[.] | map(select(. != null))'
}

# Names of the CustomResourceDefinitions in a JSON array file, one per line.
crd_names() {
	yq -r '.[] | select(.kind == "CustomResourceDefinition") | .metadata.name' "$1" | sort -u
}

# helm_side chart version values file: renders one side into file.json.
helm_side() {
	hs_chart=$1 hs_version=$2 hs_values=$3 hs_file=$4
	set -- template "$release" "$hs_chart" -n "$namespace" --skip-tests --kube-version "$kube_version"
	[ -n "$hs_version" ] && set -- "$@" --version "$hs_version"
	for f in $hs_values; do
		[ -f "$f" ] || die "values file $f: not found"
		set -- "$@" -f "$f"
	done
	helm "$@" --include-crds >"$work/render.yaml" || die "helm template $hs_chart failed"
	tojson <"$work/render.yaml" >"$hs_file"
	helm "$@" | tojson >"$work/nocrds.json" || die "helm template $hs_chart failed"
	# CRDs from crds/ are those --include-crds adds.
	crd_names "$hs_file" >"$work/all.txt"
	crd_names "$work/nocrds.json" >"$work/tmpl.txt"
	comm -23 "$work/all.txt" "$work/tmpl.txt" | tr '\n' ' '
}

# chart_meta chart version field: a field of Chart.yaml (name, version, appVersion).
chart_meta() {
	cm_field=$3
	set -- show chart "$1" ${2:+--version "$2"}
	helm "$@" >"$work/chart.yaml" || die "helm show chart $1 failed"
	yq -r ".$cm_field // \"\"" "$work/chart.yaml"
}

# repo_of chart: the repository a chart reference comes from.
repo_of() {
	case $1 in
	oci://*) echo "${1%/*}" ;;
	/* | ./* | ../* | .) echo "" ;;
	*/*)
		[ -d "$1" ] && { echo ""; return; }
		rn=${1%%/*}
		helm repo list -o json 2>/dev/null | yq -r ".[] | select(.name == \"$rn\") | .url" | grep . || echo "$rn"
		;;
	*) echo "" ;;
	esac
}

render_helm() {
	need helm
	[ -n "$release" ] || die "-release is required"
	[ -n "$namespace" ] || die "-namespace is required"
	[ -n "$after_chart" ] || [ "$operation" = uninstall ] || die "-after-chart is required"
	hv=$(helm version --template '{{.Version}}' 2>/dev/null) || die "helm version failed"
	case $hv in
	v3.*) echo "render.sh: helm $hv (Helm 3)" >&2 ;;
	v4.*) echo "render.sh: helm $hv (Helm 4)" >&2 ;;
	*) die "helm $hv: only Helm 3 and Helm 4 are supported" ;;
	esac
	if [ -z "$operation" ]; then
		if [ -z "$before_chart" ]; then operation=install; else operation=upgrade; fi
	fi
	case $operation in
	install | upgrade | rollback | uninstall) ;;
	*) die "-operation $operation: want install, upgrade, rollback or uninstall" ;;
	esac
	crds_from= crds_to= name_from= ver_from= app_from= name_to= ver_to= app_to=
	if [ -n "$before_chart" ]; then
		crds_from=$(helm_side "$before_chart" "$before_version" "$before_values" "$out/before.json")
		name_from=$(chart_meta "$before_chart" "$before_version" name)
		ver_from=$(chart_meta "$before_chart" "$before_version" version)
		app_from=$(chart_meta "$before_chart" "$before_version" appVersion)
		[ -n "$before_repo" ] || before_repo=$(repo_of "$before_chart")
	else
		echo "[]" >"$out/before.json"
	fi
	if [ -n "$after_chart" ]; then
		crds_to=$(helm_side "$after_chart" "$after_version" "$after_values" "$out/after.json")
		name_to=$(chart_meta "$after_chart" "$after_version" name)
		ver_to=$(chart_meta "$after_chart" "$after_version" version)
		app_to=$(chart_meta "$after_chart" "$after_version" appVersion)
		[ -n "$after_repo" ] || after_repo=$(repo_of "$after_chart")
	else
		echo "[]" >"$out/after.json"
		name_to=$name_from
	fi
	REL=$release NS=$namespace OP=$operation SKIP=$skip_crds \
		NAME_TO=$name_to NAME_FROM=$name_from REPO_TO=$after_repo REPO_FROM=$before_repo \
		VER_FROM=$ver_from VER_TO=$ver_to APP_FROM=$app_from APP_TO=$app_to \
		CRDS_FROM=$crds_from CRDS_TO=$crds_to \
		yq -n -o=json -I=2 '
		.release = strenv(REL) | .namespace = strenv(NS) |
		.chart.name = strenv(NAME_TO) |
		.chart.nameFrom = strenv(NAME_FROM) |
		.chart.repository = strenv(REPO_TO) |
		.chart.repositoryFrom = strenv(REPO_FROM) |
		.chart.from = strenv(VER_FROM) | .chart.to = strenv(VER_TO) |
		.chart.appFrom = strenv(APP_FROM) | .chart.appTo = strenv(APP_TO) |
		.chart |= with_entries(select(.value != "")) |
		.operation = strenv(OP) |
		.flags.skipCrds = (strenv(SKIP) == "true") |
		.crds.from = [strenv(CRDS_FROM) | split(" ") | .[] | select(. != "")] |
		.crds.to = [strenv(CRDS_TO) | split(" ") | .[] | select(. != "")]
		' >"$out/release.json"
}

kustomize_dir() {
	[ -d "$1" ] || die "$1: not a directory"
	kubectl kustomize "$1" >"$work/render.yaml" || die "kubectl kustomize $1 failed"
	tojson <"$work/render.yaml" >"$2"
}

# export_ref ref dest: the repository tree at ref, without touching the worktree.
export_ref() {
	mkdir -p "$2"
	git -C "$repo" rev-parse --verify --quiet "$1^{commit}" >/dev/null || die "git ref $1: not found"
	git -C "$repo" archive --format=tar "$1" | tar -xf - -C "$2"
}

render_kustomize() {
	need kubectl
	if [ -n "$before_dir$after_dir" ]; then
		[ -n "$before_dir" ] && [ -n "$after_dir" ] || die "give both -before-dir and -after-dir"
		[ -z "$dir$base$head" ] || die "-before-dir/-after-dir and -dir/-base/-head do not mix"
		kustomize_dir "$before_dir" "$out/before.json"
		kustomize_dir "$after_dir" "$out/after.json"
		return
	fi
	[ -n "$dir" ] && [ -n "$base" ] || die "give -dir and -base (or -before-dir and -after-dir)"
	need git
	[ -d "$dir" ] || die "$dir: not a directory"
	repo=$(git -C "$dir" rev-parse --show-toplevel) || die "$dir is not in a git repository"
	prefix=$(git -C "$dir" rev-parse --show-prefix)
	export_ref "$base" "$work/base"
	kustomize_dir "$work/base/$prefix" "$out/before.json"
	if [ -n "$head" ]; then
		export_ref "$head" "$work/head"
		kustomize_dir "$work/head/$prefix" "$out/after.json"
	else
		kustomize_dir "$dir" "$out/after.json"
	fi
}

case $mode in
helm) render_helm ;;
kustomize) render_kustomize ;;
*) usage ;;
esac

# The outputs must not carry anything from this machine.
user=$(id -un 2>/dev/null || echo)
for f in "$out/before.json" "$out/after.json" "$out/release.json"; do
	[ -f "$f" ] || continue
	for s in "$work" "$HOME" "$(pwd)" "$(hostname)" "$user"; do
		[ -n "$s" ] || continue
		if grep -qF -- "$s" "$f"; then
			rm -f "$out/before.json" "$out/after.json" "$out/release.json"
			die "$f contains a local path, user or host name ($s); nothing written"
		fi
	done
done
echo "render.sh: wrote $out/before.json $out/after.json$([ "$mode" = helm ] && echo " $out/release.json")" >&2
