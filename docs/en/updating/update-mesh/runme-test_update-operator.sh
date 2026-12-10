#!/usr/bin/env bash
# Operator 升级测试（sidecar 模式）
# 流程：卸载现有 servicemesh-operator2（含 CRD，已卸载则跳过）→ 以 Manual 审批装旧版（2.2）
#       → 按 update-inplace 文档部署 Istio v1.30.4 + bookinfo
#       → 批准 Operator 升级到新版（文档 "About Operator update process"）
#       → 校验控制面未被自动升级、Pod 未重建、流量正常 → 按文档把 Istio 升到 v1.31.5
# 清理：update-inplace:cleanup；Operator 不是新版时卸载干净

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

source "$DOC_REPO_ROOT/docs/en/updating/operator-upgrade-steps.sh"
source "$DOC_REPO_ROOT/docs/en/updating/update-mesh/update-inplace-steps.sh"

test_update_operator() {
    log_info "=========================================="
    log_info "开始 Operator 升级测试（sidecar）"
    log_info "=========================================="

    local rc=0
    operator_upgrade_resolve "$MESH_OPERATOR" "${PKG_SERVICEMESH_OPERATOR2_FROM_URL:-}" \
        "${SERVICEMESH_OPERATOR2_FROM_VERSION:-v2.2}" "${PKG_SERVICEMESH_OPERATOR2_URL:-}" || rc=$?
    if [ "$rc" -eq 2 ]; then
        skip_test_env "目录中没有 $MESH_OPERATOR 的 ${SERVICEMESH_OPERATOR2_FROM_VERSION:-v2.2} 旧版和更新的版本，无法测试升级"
        return 0
    fi
    [ "$rc" -eq 0 ] || return 1

    # 1. 准备旧版 Operator
    log_info "步骤 1: 安装旧版 $OPUP_FROM_CSV"
    operator_upgrade_prepare "$MESH_OPERATOR" "$MESH_OPERATOR_NS" "$OPUP_FROM_CSV" \
        "$MESH_CRD_REGEX" uninstall-mesh "$MESH_CR_RESOURCES" || return 1

    # 2. 旧版 Operator 上部署网格与 bookinfo（update-inplace 文档 Procedure）
    log_info "步骤 2: 部署 Istio 起始版本与 bookinfo"
    update_inplace_deploy || return 1
    bookinfo_productpage_ok || return 1

    # 3. 批准 Operator 升级
    log_info "步骤 3: 批准 Operator 升级到 $OPUP_TO_CSV"
    local istiod_before cni_before
    istiod_before=$(pod_uids istio-system app=istiod)
    cni_before=$(pod_uids istio-cni k8s-app=istio-cni-node)
    approve_operator_upgrade "$MESH_OPERATOR" "$MESH_OPERATOR_NS" "$OPUP_TO_CSV" || return 1

    # 4. 校验：Operator 升级不自动升级控制面，网格不中断
    log_info "步骤 4: 校验 Operator 升级后网格状态"
    sleep 30  # 留出新 Operator 调和时间，再比较 Pod
    local output
    output=$(runme run update-inplace:get-istio-install 2>&1)
    if ! __cmp_lines "$output" "$(cat <<'EOF'
+ Healthy
+ v1.30.4
EOF
    )"; then
        log_error "Operator 升级后 Istio 状态异常"
        log_error "实际输出: $output"
        return 1
    fi
    output=$(kubectl get istiocni default --no-headers 2>&1)
    if ! __cmp_lines "$output" "$(cat <<'EOF'
+ Healthy
+ v1.30.4
EOF
    )"; then
        log_error "Operator 升级后 IstioCNI 状态异常"
        log_error "实际输出: $output"
        return 1
    fi
    assert_pods_unchanged "istiod" "$istiod_before" "$(pod_uids istio-system app=istiod)" || return 1
    assert_pods_unchanged "istio-cni-node" "$cni_before" "$(pod_uids istio-cni k8s-app=istio-cni-node)" || return 1
    bookinfo_productpage_ok || return 1

    # 5. 按 update-inplace 文档升级 Istio 到新版 Operator 支持的版本
    log_info "步骤 5: 升级 Istio 控制面与 Istio CNI"
    update_inplace_upgrade_istio || return 1
    bookinfo_productpage_ok || return 1

    log_success "=========================================="
    log_success "Operator 升级测试（sidecar）完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

cleanup_update_operator() {
    log_info "=========================================="
    log_info "清理 Operator 升级测试（sidecar）资源"
    log_info "=========================================="

    local rc=0
    # 测试跳过或中途失败时资源不全，文档块会因 NotFound 失败
    doc_cleanup_or_fallback update-inplace:cleanup \
        istio/default istiocni/default ns/bookinfo ns/istio-system ns/istio-cni ||
        { log_error "清理网格资源失败"; rc=1; }

    # Operator 停在旧版（测试中途失败）时卸载干净
    if operator_upgrade_resolve "$MESH_OPERATOR" "${PKG_SERVICEMESH_OPERATOR2_FROM_URL:-}" \
        "${SERVICEMESH_OPERATOR2_FROM_VERSION:-v2.2}" "${PKG_SERVICEMESH_OPERATOR2_URL:-}"; then
        operator_upgrade_reset "$MESH_OPERATOR" "$MESH_OPERATOR_NS" "$OPUP_TO_CSV" \
            "$MESH_CRD_REGEX" uninstall-mesh "$MESH_CR_RESOURCES" || rc=1
    fi

    [ "$rc" -eq 0 ] && log_success "测试资源清理完成"
    return "$rc"
}
