#!/usr/bin/env bash
source "$FRAMEWORK_ROOT/projects/mesh/sidecar-fixtures.sh"

# 只在本轮新建的网格执行，防止单跑时修改共享控制面。
_scope_guard() {
    local obj
    [ -n "${MESH_FIXTURES:-}" ] || { log_error "请使用 CASE_TYPE=scoping ./run-mesh-all.sh"; return 1; }
    for obj in istio/default namespace/istio-system namespace/client namespace/bookinfo namespace/scope-other; do
        _mesh_owned "$obj" || return 1
    done
}

# 从始终可见的 ratings 推导域名。+/- 后为目标端口和服务名。
_scope_match() {
    local snapshot="$1" domain item name sign present
    shift
    domain=$(jq -er '
        select(type=="array" and length>0 and all(.[]; .name|type=="string")) |
        [.[].name | select(startswith("outbound|9080||ratings.bookinfo.svc."))] |
        select(length==1) | .[0] | ltrimstr("outbound|9080||ratings.bookinfo.svc.") |
        select(length>0)' <<< "$snapshot") || return 1
    for item in "$@"; do
        sign=${item:0:1}
        name="outbound|${item:1}"
        case "$name" in *.svc) name="$name.$domain" ;; esac
        present=$(jq -r --arg n "$name" 'any(.[]; .name==$n)' <<< "$snapshot") || return 1
        case "$sign$present" in +true|-false) ;; *) return 1 ;; esac
    done
}

_scope_check() {
    local block="$1" ns="$2" workload="$3" cmd snapshot deadline consecutive=0
    shift 3
    cmd=$(runme print "$block:clusters") && [ -n "$cmd" ] || return 1
    cmd=${cmd//<namespace>/$ns}
    cmd=${cmd//<workload>/$workload}
    log_info "观察 $ns/${workload}，预期 $*"
    deadline=$((SECONDS+120))
    while [ "$SECONDS" -lt "$deadline" ]; do
        snapshot=$(bash -ec "$cmd") || { log_error "查询失败 $cmd"; return 1; }
        if _scope_match "$snapshot" "$@"; then
            consecutive=$((consecutive+1))
            [ "$consecutive" -lt 2 ] || return 0
        else
            consecutive=0
        fi
        sleep 3
    done
    log_error "$ns/$workload 配置超时，预期 $*，实际相关集群如下"
    jq -r '.[].name | select(test("bookinfo|scope-other|client|example[.]com|other[.]test"))' <<< "$snapshot" >&2
    kubectl get pod,svc -n "$ns" >&2
    kubectl get sidecar.networking.istio.io -A >&2
    kubectl get istio default -o jsonpath='{.spec.values.meshConfig.discoverySelectors}' >&2
    return 1
}
