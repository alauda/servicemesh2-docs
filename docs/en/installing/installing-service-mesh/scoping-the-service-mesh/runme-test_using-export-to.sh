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
    local obj
    obj=$(kubectl get service details -n bookinfo --ignore-not-found -o json) || return 1
    [ -n "$obj" ] || return 0
    jq -ce 'select(.metadata.uid | type=="string" and length>0) |
        {uid:.metadata.uid,selector:.spec.selector,ports:.spec.ports,
         exportTo:.metadata.annotations["networking.istio.io/exportTo"]}' <<< "$obj"
}

test_using_export_to() {
    local original current
    _scope_guard && _export_visible + || return 1
    original=$(_export_service) && [ -n "$original" ] || return 1
    jq -e '.exportTo==null' <<< "$original" >/dev/null || return 1
    _mesh_save details "$original" || return 1
    _mesh_apply_file scope-export:service-patch details-export.yaml scope-export:patch || return 1
    current=$(_export_service) || return 1
    [ "$current" = "$(jq -c '.exportTo=".,client"' <<< "$original")" ] && _export_visible -
}

cleanup_using_export_to() {
    local original current limited
    [ -f "$MESH_FIXTURES/details" ] || return 0
    current=$(_export_service) || return 1
    [ -n "$current" ] || return 0
    original=$(cat "$MESH_FIXTURES/details") && [ -n "$original" ] || return 1
    # 补丁未生效或已经撤销，无需重复修改。
    [ "$current" != "$original" ] || return 0
    limited=$(jq -ce 'select(.exportTo==null) | .exportTo=".,client"' <<< "$original") || return 1
    [ "$current" = "$limited" ] || { log_error "details 与本轮补丁不匹配，停止清理"; return 1; }
    _scope_guard && runme run scope-export:cleanup || return 1
    current=$(_export_service) && [ "$current" = "$original" ] && _export_visible +
}
