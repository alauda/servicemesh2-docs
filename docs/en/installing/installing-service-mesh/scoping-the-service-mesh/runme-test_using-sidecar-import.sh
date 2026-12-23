#!/usr/bin/env bash
set -e
: "${FRAMEWORK_ROOT:?请通过 docs-runme-tests/run.sh 运行}"
source "$DOC_REPO_ROOT/docs/en/installing/installing-service-mesh/scoping-the-service-mesh/scope-steps.sh"

_import_visible() {
    _scope_check scope-import client curl '+80||curl.client.svc' '+9080||details.bookinfo.svc' \
        '+80||example.com' "$1"'80||curl.scope-other.svc' "$1"'80||other.test' &&
    _scope_check scope-import bookinfo productpage-v1 '+80||curl.scope-other.svc' '+80||other.test'
}

test_using_sidecar_import() {
    local existing
    _scope_guard || return 1
    existing=$(kubectl get sidecar.networking.istio.io -n client -o name) && [ -z "$existing" ] || return 1
    _import_visible + || return 1
    _mesh_apply_file scope-import:sidecar-yaml sidecar.yaml scope-import:apply || return 1
    _mesh_record sidecar.networking.istio.io/default -n client || return 1
    _import_visible -
}

_import_delete() {
    _scope_guard && runme run scope-import:cleanup && _import_visible +
}

cleanup_using_sidecar_import() {
    _mesh_remove sidecar.networking.istio.io/default _import_delete -n client
}
