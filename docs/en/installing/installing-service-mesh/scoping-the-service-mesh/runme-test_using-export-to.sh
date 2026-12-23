#!/usr/bin/env bash
set -e
: "${FRAMEWORK_ROOT:?请通过 docs-runme-tests/run.sh 运行}"
source "$DOC_REPO_ROOT/docs/en/installing/installing-service-mesh/scoping-the-service-mesh/scope-steps.sh"

_export_visible() {
    _scope_check scope-export bookinfo productpage-v1 '+9080||details.bookinfo.svc' &&
    _scope_check scope-export client curl '+9080||details.bookinfo.svc' &&
    _scope_check scope-export scope-other curl "$1"'9080||details.bookinfo.svc' '+9080||ratings.bookinfo.svc'
}

_export_service() {
    kubectl get service details -n bookinfo -o json | jq -ce --arg mode "$1" '
        select(.metadata.annotations["networking.istio.io/exportTo"] ==
            (if $mode=="limited" then ".,client" else null end)) |
        {uid:.metadata.uid,selector:.spec.selector,ports:.spec.ports}'
}

test_using_export_to() {
    _scope_guard && _export_visible + || return 1
    _export_service all > "$MESH_FIXTURES/details" || return 1
    _mesh_apply_file scope-export:service-patch details-export.yaml scope-export:patch || return 1
    [ "$(_export_service limited)" = "$(cat "$MESH_FIXTURES/details")" ] && _export_visible -
}

cleanup_using_export_to() {
    [ -s "$MESH_FIXTURES/details" ] || return 0
    _scope_guard || return 1
    [ "$(_export_service limited)" = "$(cat "$MESH_FIXTURES/details")" ] || return 1
    runme run scope-export:cleanup || return 1
    [ "$(_export_service all)" = "$(cat "$MESH_FIXTURES/details")" ] && _export_visible +
}
