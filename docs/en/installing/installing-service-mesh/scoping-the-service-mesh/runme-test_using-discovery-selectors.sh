#!/usr/bin/env bash
set -e
: "${FRAMEWORK_ROOT:?请通过 docs-runme-tests/run.sh 运行}"
source "$DOC_REPO_ROOT/docs/en/installing/installing-service-mesh/scoping-the-service-mesh/scope-steps.sh"

_discovery_visible() {
    _scope_check scope-discovery client curl '+80||curl.client.svc' '+9080||details.bookinfo.svc' \
        "$1"'80||curl.scope-other.svc' && kubectl get service curl -n scope-other
}

_discovery_clean() {
    kubectl get istio default -o json | jq -e '.spec.values.meshConfig.discoverySelectors == null' &&
    kubectl get ns istio-system client bookinfo scope-other -o json |
        jq -e '(.items|length)==4 and all(.items[]; .metadata.labels["istio-discovery"]==null)'
}

test_using_discovery_selectors() {
    _scope_guard && _discovery_clean && _discovery_visible + || return 1
    touch "$MESH_FIXTURES/discovery" || return 1
    runme run scope-discovery:label-control-plane || return 1
    runme run scope-discovery:label-workloads || return 1
    _mesh_apply_file scope-discovery:istio-patch discovery.yaml scope-discovery:patch || return 1
    _discovery_visible - || return 1
    runme run scope-discovery:include-other && _discovery_visible + || return 1
    runme run scope-discovery:exclude-other && _discovery_visible -
}

cleanup_using_discovery_selectors() {
    [ -f "$MESH_FIXTURES/discovery" ] || return 0
    _scope_guard || return 1
    local label
    label=$(kubectl get ns scope-other -o jsonpath='{.metadata.labels.istio-discovery}') || return 1
    if [ "$label" = enabled ]; then
        runme run scope-discovery:exclude-other || return 1
    fi
    _mesh_block scope-discovery:cleanup && _discovery_clean && _discovery_visible +
}
