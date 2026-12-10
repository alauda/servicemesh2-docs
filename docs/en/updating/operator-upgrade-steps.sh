#!/usr/bin/env bash
# Operator 升级测试公共步骤库（先装旧版 Operator，再经 OLM 升级到新版）
#
# 被以下测试脚本 source 复用：
#   - update-mesh/runme-test_update-operator.sh（servicemesh-operator2，sidecar）
#   - update-ambient-mode/runme-test_update-operator-ambient.sh（servicemesh-operator2，ambient）
#   - upgrade-kiali/runme-test_upgrade-kiali.sh（kiali-operator）
#
# 依赖 docs-runme-tests 框架函数：operator_upgrade_csvs / operator_installed_csv /
#   ensure_operator_uninstalled / install_operator_cli / approve_operator_upgrade
# 注意：本文件是 source 库，函数名不带 test_ 前缀（run.sh 按字母序取第一个 test_* 函数）。

# 以下常量供 source 本库的测试脚本使用
# shellcheck disable=SC2034
# servicemesh-operator2 卸载参数（与 uninstalling-alauda-service-mesh.mdx 的 delete-crds 块一致）
MESH_OPERATOR=servicemesh-operator2
MESH_OPERATOR_NS=sail-operator
MESH_CRD_REGEX='istio\.io|sailoperator\.io'
MESH_CR_RESOURCES=istios.sailoperator.io,istiocnis.sailoperator.io,ztunnels.sailoperator.io,istiorevisions.sailoperator.io,istiorevisiontags.sailoperator.io

# kiali-operator 卸载参数（与 uninstalling-alauda-build-of-kiali.mdx 一致）
# shellcheck disable=SC2034
KIALI_OPERATOR=kiali-operator
KIALI_OPERATOR_NS=kiali-operator
KIALI_CRD_REGEX='kiali\.io'
KIALI_CR_RESOURCES=kialis.kiali.io

# 解析起止 CSV，结果写入 OPUP_FROM_CSV / OPUP_TO_CSV
# 用法: operator_upgrade_resolve <operator> <from_url> <from_prefix> <to_url>
# 返回: 0 成功；2 目录中没有旧版；1 其他错误
operator_upgrade_resolve() {
    local out rc=0
    out=$(operator_upgrade_csvs "$1" "$2" "$3" "$4") || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    read -r OPUP_FROM_CSV OPUP_TO_CSV <<< "$out"
    log_info "$1 升级测试: $OPUP_FROM_CSV → $OPUP_TO_CSV"
    return 0
}

# 准备旧版 Operator：已装旧版则跳过；否则卸载现有版本（含 CRD）后以 Manual 审批装旧版
# 用法: operator_upgrade_prepare <operator> <ns> <from_csv> <crd_regex> <runme_prefix> <cr_resources>
operator_upgrade_prepare() {
    local operator_name="$1" namespace="$2" from_csv="$3"
    local installed phase leftovers
    installed=$(operator_installed_csv "$operator_name" "$namespace")
    if [ "$installed" = "$from_csv" ]; then
        # 上次失败残留的 CR 会干扰本次部署，与卸载路径一样拒绝
        if leftovers=$(operator_crs_present "$6"); then
            log_error "集群中仍有以下资源（上次测试残留？），请先清理:"
            printf '%s' "$leftovers" >&2
            return 1
        fi
        phase=$(kubectl -n "$namespace" get csv "$from_csv" -o jsonpath='{.status.phase}' 2>/dev/null || true)
        if [ "$phase" = "Succeeded" ]; then
            log_info "$operator_name 已是旧版 ${from_csv}，跳过卸载与安装"
            return 0
        fi
    fi
    ensure_operator_uninstalled "$operator_name" "$namespace" "$4" "$5" "$6" || return 1
    install_operator_cli "$operator_name" "$namespace" stable Manual "$from_csv" || return 1
}

# 测试失败后的收尾：Operator 不是新版（含订阅卡住未装出 CSV）时卸载干净，
# 让后续 case 的 --force-init 从零装新版；已卸载时 ensure_operator_uninstalled 自动跳过
# 用法: operator_upgrade_reset <operator> <ns> <to_csv> <crd_regex> <runme_prefix> <cr_resources>
operator_upgrade_reset() {
    local installed
    installed=$(operator_installed_csv "$1" "$2")
    [ "$installed" = "$3" ] && return 0
    log_warn "$1 停留在 ${installed:-<未安装>}（非新版 ${3}），卸载以免影响后续 case"
    ensure_operator_uninstalled "$1" "$2" "$4" "$5" "$6"
}

# 执行文档清理块；块中资源不全（测试跳过或中途失败）时不执行该块，只删除存在的资源
# 用法: doc_cleanup_or_fallback <runme_block> <resource>...（按删除顺序，如 istio/default ns/bookinfo）
doc_cleanup_or_fallback() {
    local block="$1" r rc=0
    shift
    if kubectl get "$@" >/dev/null 2>&1; then
        runme run "$block"
        return
    fi
    log_info "${block} 涉及的资源不全，改为只删除存在的资源"
    for r in "$@"; do
        kubectl get "$r" >/dev/null 2>&1 || continue
        kubectl delete "$r" || rc=1
    done
    return "$rc"
}

# 输出 Pod 的 "名称 UID 镜像" 列表（排序），用于比较升级前后是否被重建
# 用法: snap=$(pod_uids <ns> <selector>)
pod_uids() {
    kubectl -n "$1" get pods -l "$2" \
        -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.uid}{" "}{.spec.containers[0].image}{"\n"}{end}' 2>/dev/null | sort
}

# 比较升级前后的 Pod；被重建只告警：新 Operator 可能为同一 Istio 版本换用新构建的镜像并滚动更新组件
# 用法: note_pods_changed <描述> <before> <after>
note_pods_changed() {
    if [ "$2" = "$3" ]; then
        log_info "$1: Pod 未被重建"
        return 0
    fi
    log_warn "$1: Operator 升级后 Pod 被重建（新 Operator 重新渲染了组件，如镜像变化）"
    log_warn "升级前:"; printf '%s\n' "${2:-<none>}" >&2
    log_warn "升级后:"; printf '%s\n' "${3:-<none>}" >&2
    return 0
}

# 等待 sail 资源（名称 default）全部 Healthy 且仍为指定版本（Operator 升级后组件可能在滚动更新）
# 用法: wait_mesh_healthy <version> <resource>...（如 istio istiocni ztunnel）
wait_mesh_healthy() {
    local version="$1" res out="" ok _
    shift
    for _ in $(seq 1 "${MESH_HEALTHY_WAIT_RETRIES:-30}"); do
        ok=true
        for res in "$@"; do
            out=$(kubectl get "$res" default --no-headers 2>&1)
            if [[ " $out " != *" Healthy "* ]] || [[ " $out " != *" ${version} "* ]]; then
                ok=false
                break
            fi
        done
        if [ "$ok" = true ]; then
            log_success "$* 均为 Healthy，版本 ${version}"
            return 0
        fi
        sleep "${MESH_HEALTHY_WAIT_INTERVAL:-10}"
    done
    log_error "${res} 未在限定时间内变为 Healthy（期望版本 ${version}）"
    log_error "实际输出: $out"
    return 1
}

# sidecar 模式下从 ratings 访问 productpage，期望 200（重试 10 次）
bookinfo_productpage_ok() {
    local pod="" code="" _
    for _ in $(seq 1 10); do
        # 每次重新选 Pod：升级后工作负载重启，跳过正在终止的旧 Pod
        pod=$(kubectl -n bookinfo get pod -l app=ratings -o json 2>/dev/null | jq -r \
            '[.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running")][0].metadata.name // empty')
        if [ -z "$pod" ]; then
            sleep 3
            continue
        fi
        code=$(kubectl -n bookinfo exec "$pod" -c ratings -- \
            curl -s -o /dev/null -w '%{http_code}' productpage:9080/productpage 2>/dev/null || true)
        if [ "$code" = "200" ]; then
            log_success "productpage 访问正常 (HTTP 200)"
            return 0
        fi
        sleep 3
    done
    log_error "productpage 访问失败 (Pod ${pod:-<none>}, HTTP ${code:-<none>})"
    return 1
}

# 失败时提示 FIPS：Operator 在 FIPS 节点上会给 istiod 设置 COMPLIANCE_POLICY
fips_hint() {
    local policy
    policy=$(kubectl -n istio-system get deploy istiod \
        -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="COMPLIANCE_POLICY")].value}' 2>/dev/null || true)
    if [ -n "$policy" ]; then
        log_warn "istiod COMPLIANCE_POLICY=${policy}（FIPS 节点）。2.3 Operator 对 Istio 1.30.x 的 ztunnel 不再注入 TLS12_ENABLED，" \
            "ztunnel 只用 TLS 1.3，与 istiod 的 TLS 1.2 不兼容，ambient 流量会中断（已知问题）"
    fi
}
