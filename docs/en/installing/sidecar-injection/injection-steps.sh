#!/usr/bin/env bash
# 共享修订、Pod 及代理校验。
source "$FRAMEWORK_ROOT/projects/mesh/sidecar-fixtures.sh"

_injection_revision() {
    local istio strategy expected row example actual
    istio=$(kubectl get istio default -o json) || return 1
    rev=$(jq -er '.status.activeRevisionName | select(length > 0)' <<< "$istio") || return 1
    version=$(jq -er '.spec.version' <<< "$istio") || return 1
    strategy=$(jq -r '.spec.updateStrategy.type // "InPlace"' <<< "$istio") || return 1
    case "$strategy" in
        InPlace) expected=default ;;
        RevisionBased) expected="default-${version//./-}" ;;
        *) return 1 ;;
    esac
    log_info "更新策略 ${strategy}，活动修订 $rev"
    [ "$rev" = "$expected" ] || return 1
    actual=$(runme run "$1") || return 1
    example=$(runme print "$1-output") || return 1
    # PROFILE 可为空，从行尾匹配 Ready、状态和版本。
    row=$(awk -v r="$rev" '$1==r && NF>=7 {print $2,$(NF-4),$(NF-3),$(NF-1)}' <<< "$actual")
    expected=$(awk 'NR==2 && NF>=7 {print $2,$(NF-4),$(NF-3),$(NF-1)}' <<< "$example")
    [ "$row" = "$expected" ] && [ "$row" = "istio-system True Healthy $version" ] ||
        { log_error "修订与示例不符，预期 ${expected}，实际 $actual"; return 1; }
}

_injection_enable() {
    local actual expected
    actual=$(runme run "$1:enable-ns") || return 1
    expected=$(runme print "$1:enable-ns-output") || return 1
    __cmp_contains "$actual" "$expected"
}

# 只剥离 ReplicaSet 哈希和 Pod 随机后缀，保留版本、容器数和运行状态。
_injection_rows() {
    awk '$1 ~ /-v[123]-[[:alnum:]]+-[[:alnum:]]+$/ {
        sub(/-[[:alnum:]]+-[[:alnum:]]+$/, "", $1)
        print $1,$2,$3
    }' | LC_ALL=C sort
}

_injection_match() {
    local expected actual proxies
    expected=$(_injection_rows <<< "$1")
    actual=$(_injection_rows <<< "$2")
    [ "$expected" = "$actual" ] || return 1
    [ "$(awk '$1!="NAME" && NF {print $1}' <<< "$2" | LC_ALL=C sort)" = \
      "$(jq -r '.items[].metadata.name' <<< "$3" | LC_ALL=C sort)" ] || return 1
    [ "$(awk '{print $1}' <<< "$actual" | paste -sd ' ' -)" = "details-v1 productpage-v1 ratings-v1 reviews-v1 reviews-v2 reviews-v3" ] || return 1
    proxies=$(awk '$2=="2/2" {print $1}' <<< "$2" | LC_ALL=C sort)
    jq -e --arg proxies "$proxies" '
        [.items[] | select(.metadata.deletionTimestamp == null)] as $pods |
        ($pods|length)==6 and
        (all($pods[]; any(.status.conditions[]; .type=="Ready" and .status=="True"))) and
        ([$pods[] | select(any(.spec.containers[]; .name=="istio-proxy") or
            any(.spec.initContainers[]?; .name=="istio-proxy" and .restartPolicy=="Always"))
            | .metadata.name] | sort | join("\n")) == $proxies
    ' <<< "$3" >/dev/null
}

_injection_pods() {
    local example output pods i
    example=$(runme print "$1-output") || return 1
    kubectl rollout status -n bookinfo deployment --timeout=180s || return 1
    for ((i=0; i<24; i++)); do
        output=$(runme run "$1") || return 1
        output=${output//$'\r'/}
        pods=$(kubectl get pods -n bookinfo -o json) || return 1
        if _injection_match "$example" "$output" "$pods"; then
            log_success "$1 验证通过"
            printf '%s\n' "$output"
            return 0
        fi
        sleep 3
    done
    log_error "$1 预期 ${example}，实际 $output"
    return 1
}

_injection_proxies() {
    local cmd names output i name missing
    cmd=$(runme print "$1") || return 1
    names=$(kubectl -n bookinfo get pod -o json | jq -er --arg mode "$2" '
      [.items[] | select(.metadata.deletionTimestamp==null) | .metadata.name |
        select($mode=="all" or startswith("ratings-v1-"))] |
      select(length==(if $mode=="all" then 6 else 1 end)) | .[]') || return 1
    for ((i=0; i<24; i++)); do
        if output=$(bash -ec "${cmd//<revision-name>/$rev}" 2>&1); then
            missing=0
            for name in $names; do
                awk -v id="$name.bookinfo" '$1==id {found=1} END {exit !found}' <<< "$output" || missing=1
            done
            if [ "$missing" = 0 ]; then
                printf '%s\n' "$output"
                return 0
            fi
        fi
        sleep 3
    done
    log_error "代理未连接到 ${rev}，预期 ${names}，实际 $output"
    return 1
}
