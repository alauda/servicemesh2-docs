#!/usr/bin/env bash
set -e
: "${FRAMEWORK_ROOT:?请通过 docs-runme-tests/run.sh 运行}"
source "$DOC_REPO_ROOT/docs/en/installing/sidecar-injection/injection-steps.sh"

test_sidecar_injection_with_labels() {
    local rev version before labeled after
    _mesh_owned namespace/bookinfo && _mesh_owned istio/default || return 1
    log_info "注入场景 ${INJECTION_SCENARIO:-未指定}"
    case "${INJECTION_SCENARIO:-}" in
        namespace)
            _injection_revision injection-label:get-default && [ "$rev" = default ] || return 1
            _injection_pods injection-label:before-ns || return 1
            before=$(runme run injection-label:check-existing-pods) || return 1
            _injection_enable injection-label || return 1
            labeled=$(runme run injection-label:check-existing-pods) || return 1
            [ "$before" = "$labeled" ] && _injection_pods injection-label:before-ns || return 1
            runme run injection-label:restart || return 1
            _injection_pods injection-label:after-ns || return 1
            _injection_proxies injection-label:verify-default all || return 1
            after=$(runme run injection-label:check-existing-pods) || return 1
            awk 'FNR==1 {next} NR==FNR {seen[$2]=1; next} $2 in seen {exit 1}' \
                <(printf '%s\n' "$before") <(printf '%s\n' "$after") || return 1
            _mesh_apply_file injection-label:exclude-patch exclude-ratings.yaml injection-label:exclude || return 1
            _injection_pods injection-label:after-exclude ;;
        pod)
            _injection_revision injection-label:get-revision && [ "$rev" != default ] || return 1
            _injection_pods injection-label:before-pod || return 1
            _mesh_apply_file injection-label:select-patch select-ratings.yaml injection-label:select "$rev" || return 1
            _injection_pods injection-label:after-pod || return 1
            _injection_proxies injection-label:verify-proxies ratings ;;
        *) log_error "请指定 INJECTION_SCENARIO=namespace 或 pod"; return 1 ;;
    esac
}
