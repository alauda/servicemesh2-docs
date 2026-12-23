#!/usr/bin/env bash
set -e
: "${FRAMEWORK_ROOT:?请通过 docs-runme-tests/run.sh 运行}"
source "$DOC_REPO_ROOT/docs/en/installing/sidecar-injection/injection-steps.sh"

_injection_tag_status() {
    local output example i
    example=$(runme print injection-tag:get-tag-output) || return 1
    for ((i=0; i<30; i++)); do
        output=$(runme run injection-tag:get-tag) || return 1
        if awk -v rev="$rev" -v phase="$1" -v state="$(awk 'NR==2 {print $2}' <<< "$example")" '
            $1=="default" && $4==rev {
                if (phase=="created" && $2==state && $3=="False") ok=1
                if (phase=="used" && $2=="Healthy" && $3=="True") ok=1
            }
            END {exit !ok}' <<< "$output"; then
            printf '%s\n' "$output"
            return 0
        fi
        sleep 3
    done
    log_error "Tag 状态不符合预期 $output"
    return 1
}

test_sidecar_injection_with_istiorevisiontag() {
    local rev output example
    _mesh_owned istio/default && _mesh_owned namespace/bookinfo || return 1
    output=$(runme run injection-tag:get-istio) || return 1
    example=$(runme print injection-tag:get-istio-output) || return 1
    rev=$(kubectl get istio default -o jsonpath='{.status.activeRevisionName}') || return 1
    [ -n "$rev" ] && [ "$rev" != default ] || return 1
    [ "$(awk '$1=="default" {print $2,$(NF-3),$(NF-2),$(NF-1)}' <<< "$output")" = \
      "$(awk 'NR==2 {print $2,$(NF-3),$(NF-2),$(NF-1)}' <<< "$example")" ] || return 1
    local existing
    existing=$(_mesh_uid istiorevisiontag/default) && [ -z "$existing" ] || return 1
    _mesh_apply_file injection-tag:tag-yaml istioRevisionTag.yaml injection-tag:apply || return 1
    _mesh_record istiorevisiontag/default || return 1
    _injection_tag_status created || return 1
    kubectl get istiorevisiontag default -o json | jq -e --arg rev "$rev" '
        .spec.targetRef.kind=="Istio" and .spec.targetRef.name=="default" and .status.istioRevision==$rev and
        any(.status.conditions[]; .type=="Reconciled" and .status=="True")' || return 1
    _injection_pods injection-tag:before || return 1
    _injection_enable injection-tag || return 1
    runme run injection-tag:restart || return 1
    _injection_pods injection-tag:after || return 1
    _injection_proxies injection-tag:verify-proxies all && _injection_tag_status used
}

cleanup_sidecar_injection_with_istiorevisiontag() {
    [ -f "$MESH_FIXTURES/istiorevisiontag_default" ] || return 0
    _mesh_owned istiorevisiontag/default && runme run injection-tag:cleanup
}
