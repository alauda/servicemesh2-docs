#!/usr/bin/env bash
# Operator 升级测试（ambient 模式）
# 流程：卸载现有 servicemesh-operator2（含 CRD，已卸载则跳过）→ 以 Manual 审批装旧版（2.2）
#       → 按 updating-ambient-components 文档部署 v1.30.4 的 ambient 网格 + bookinfo
#       → 批准 Operator 升级到新版
#       → 校验三组件未被自动升级、Pod 未重建、工作负载与连通性正常
#       → 按文档 控制面 → IstioCNI → ZTunnel 升到 v1.31.5 并再次校验
# 注意：FIPS 节点上 2.3 Operator 对 1.30.x 的 ztunnel 不再注入 TLS12_ENABLED（已知问题），
#       步骤 4 预期失败；不做规避，修复后即为回归用例。
# 清理：update-ambient:cleanup；Operator 不是新版时卸载干净

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

source "$DOC_REPO_ROOT/docs/en/updating/operator-upgrade-steps.sh"
source "$DOC_REPO_ROOT/docs/en/updating/update-ambient-mode/updating-ambient-components-steps.sh"

test_update_operator_ambient() {
    log_info "=========================================="
    log_info "开始 Operator 升级测试（ambient）"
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

    # 2. 旧版 Operator 上部署 ambient 网格（updating-ambient-components 文档）
    log_info "步骤 2: 部署起始版本的 ambient 网格与 bookinfo"
    ambient_update_deploy || return 1
    ambient_update_verify || return 1

    # 3. 批准 Operator 升级
    log_info "步骤 3: 批准 Operator 升级到 $OPUP_TO_CSV"
    local istiod_before cni_before ztunnel_before
    istiod_before=$(pod_uids istio-system app=istiod)
    cni_before=$(pod_uids istio-cni k8s-app=istio-cni-node)
    ztunnel_before=$(pod_uids ztunnel app=ztunnel)
    approve_operator_upgrade "$MESH_OPERATOR" "$MESH_OPERATOR_NS" "$OPUP_TO_CSV" || return 1

    # 4. 校验：三组件未被自动升级，Pod 未重建，ambient 流量正常
    log_info "步骤 4: 校验 Operator 升级后 ambient 网格状态"
    sleep 30  # 留出新 Operator 调和时间，再比较 Pod
    local res output
    for res in istio istiocni ztunnel; do
        output=$(kubectl get "$res" default --no-headers 2>&1)
        if ! __cmp_lines "$output" "$(cat <<'EOF'
+ Healthy
+ v1.30.4
EOF
        )"; then
            log_error "Operator 升级后 $res 状态异常"
            log_error "实际输出: $output"
            fips_hint
            return 1
        fi
    done
    if ! assert_pods_unchanged "istiod" "$istiod_before" "$(pod_uids istio-system app=istiod)" ||
        ! assert_pods_unchanged "istio-cni-node" "$cni_before" "$(pod_uids istio-cni k8s-app=istio-cni-node)" ||
        ! assert_pods_unchanged "ztunnel" "$ztunnel_before" "$(pod_uids ztunnel app=ztunnel)" ||
        ! ambient_update_verify; then
        fips_hint
        return 1
    fi

    # 5. 按文档升级三组件并再次校验
    log_info "步骤 5: 升级 ambient 组件"
    ambient_update_upgrade || { fips_hint; return 1; }
    ambient_update_verify || { fips_hint; return 1; }

    log_success "=========================================="
    log_success "Operator 升级测试（ambient）完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

cleanup_update_operator_ambient() {
    log_info "=========================================="
    log_info "清理 Operator 升级测试（ambient）资源"
    log_info "=========================================="

    local rc=0
    # 测试跳过或中途失败时资源不全，文档块会因 NotFound 失败
    doc_cleanup_or_fallback update-ambient:cleanup \
        ns/bookinfo istio/default istiocni/default ztunnel/default ns/istio-system ns/istio-cni ns/ztunnel ||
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
