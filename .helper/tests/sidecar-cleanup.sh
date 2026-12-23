#!/usr/bin/env bash
# 离线模拟补丁、UID 登记和跨进程清理。
set -eo pipefail
cd "$(dirname "$0")/../.."
DOC_REPO_ROOT=$PWD
FRAMEWORK_ROOT=${FRAMEWORK_ROOT:-$PWD/../docs-runme-tests}
source "$FRAMEWORK_ROOT/framework/common.sh"
source docs/en/installing/installing-service-mesh/scoping-the-service-mesh/runme-test_using-export-to.sh
source docs/en/installing/installing-service-mesh/scoping-the-service-mesh/runme-test_using-sidecar-import.sh
source docs/en/installing/sidecar-injection/runme-test_sidecar-injection-with-istiorevisiontag.sh

MESH_FIXTURES=$(mktemp -d)
trap 'rm -rf "$MESH_FIXTURES"' EXIT
_scope_guard() { [ "${SCOPE_GONE:-0}" = 0 ]; }
_import_visible() { return 0; }
_export_visible() { return 0; }

kubectl() {
    [ "$*" != 'get sidecar.networking.istio.io -n client -o name' ] || return 0
    case "$*" in
        'get service details -n bookinfo --ignore-not-found -o json') echo "$service" ;;
        'get sidecar.networking.istio.io/default -n client --ignore-not-found -o json' | \
        'get istiorevisiontag/default --ignore-not-found -o json') [ "${GET_FAILED:-0}" = 0 ] || return 1; echo "$live_resource" ;;
        *) return 1 ;;
    esac
}
runme() {
    echo "$*" >> "$MESH_FIXTURES/actions"
    case "$*" in
        'run scope-export:cleanup') service=$baseline ;;
        'run scope-import:cleanup'|'run injection-tag:cleanup') live_resource='' ;;
        *) return 1 ;;
    esac
}
_mesh_apply_file() {
    case "$3" in
        scope-import:apply) live_resource=$created ;;
        scope-export:patch) [ "${PATCH_OK:-0}" = 1 ] && service=$limited ;;
        *) return 1 ;;
    esac
}
reject() {
    if "$@" 2>"$MESH_FIXTURES/error"; then
        echo "应拒绝 $*" >&2
        exit 1
    fi
}

baseline='{"metadata":{"uid":"original"},"spec":{"selector":{"app":"details"},"ports":[{"port":9080}]}}'
limited=$(jq '.metadata.annotations["networking.istio.io/exportTo"]=".,client"' <<< "$baseline")
service=$baseline
reject test_using_export_to
[ -s "$MESH_FIXTURES/details" ]
cleanup_using_export_to
service=''
cleanup_using_export_to
for change in '.metadata.uid="new"' '.spec.ports=[]' '.spec.selector={}' '.metadata.annotations["networking.istio.io/exportTo"]="*"'; do
    service=$(jq "$change" <<< "$limited")
    reject cleanup_using_export_to
done
[ ! -e "$MESH_FIXTURES/actions" ]
service=$baseline
PATCH_OK=1 test_using_export_to
cleanup_using_export_to
cleanup_using_export_to
[ "$service" = "$baseline" ]
[ "$(cat "$MESH_FIXTURES/actions")" = 'run scope-export:cleanup' ]
echo 'exportTo 补丁失败、资源缺失、字段变化与重复清理通过'

created='{"metadata":{"uid":""}}'
reject test_using_sidecar_import
marker="$MESH_FIXTURES/sidecar.networking.istio.io_default"
[ ! -e "$marker" ]
live_resource='{"metadata":{"uid":"other"}}'
reject cleanup_using_sidecar_import
: > "$marker"
reject cleanup_using_sidecar_import
created='{"metadata":{"uid":"original"}}'
test_using_sidecar_import
[ "$(cat "$marker")" = original ]
live_resource=''
SCOPE_GONE=1 cleanup_using_sidecar_import
[ ! -e "$marker" ]

for kind in sidecar.networking.istio.io istiorevisiontag; do
    if [ "$kind" = istiorevisiontag ]; then
        cleanup=cleanup_sidecar_injection_with_istiorevisiontag
        block=injection-tag:cleanup
    else
        cleanup=cleanup_using_sidecar_import
        block=scope-import:cleanup
    fi
    : > "$MESH_FIXTURES/actions"
    marker="$MESH_FIXTURES/${kind}_default"
    echo original > "$marker"
    live_resource=''
    GET_FAILED=1 reject "$cleanup"
    [ -s "$marker" ]
    "$cleanup"
    [ ! -e "$marker" ]
    echo original > "$marker"
    live_resource='{"metadata":{"uid":"other"}}'
    reject "$cleanup"
    [ ! -s "$MESH_FIXTURES/actions" ]
    live_resource=$created
    "$cleanup"
    "$cleanup"
    [ "$(cat "$MESH_FIXTURES/actions")" = "run $block" ]
    [ ! -e "$marker" ]
done
echo 'Sidecar 和 Tag 缺失、UID 不匹配与重复清理通过'
