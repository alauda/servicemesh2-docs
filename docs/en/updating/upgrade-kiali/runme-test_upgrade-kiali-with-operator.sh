#!/usr/bin/env bash
# Kiali Operator 升级测试（upgrade-kiali 文档）
# 前提：集群上已有 istio-system 网格（Case 12 中由 update-sidecar-mode-inplace-with-operator --no-cleanup 提供）
# 流程：卸载现有 kiali-operator（含 CRD，已卸载则跳过）→ 以 Manual 审批装旧版（2.27）
#       → 按 kiali.mdx 部署 Kiali 实例 → 批准 Operator 升级
#       → 按文档 Post-Upgrade Verification 校验 Kiali Server 已随之升级
# 清理：按 uninstalling-alauda-build-of-kiali 文档删除 Kiali 实例、订阅与 CRD

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

source "$DOC_REPO_ROOT/docs/en/updating/operator-upgrade-steps.sh"
source "$DOC_REPO_ROOT/docs/en/integration/observability/kiali-steps.sh"

# 输出最新 Running 的 Kiali Pod 日志中的版本号（如 v2.33.2-rc.2），取不到输出空
_kiali_server_version() {
    local pod cmd
    pod=$(kubectl -n istio-system get pods -l app.kubernetes.io/name=kiali \
        --field-selector=status.phase=Running --sort-by=.metadata.creationTimestamp \
        -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null || true)
    [ -n "$pod" ] || return 0
    # 文档块：kubectl -n <namespace> logs <kiali-pod-name> | grep "Version:"
    cmd=$(runme print upgrade-kiali:get-kiali-version | \
        sed -e "s/<namespace>/istio-system/g" -e "s/<kiali-pod-name>/$pod/g")
    eval "$cmd" 2>/dev/null | grep -oE 'Version: v[0-9][^, ]*' | head -n 1 | sed 's/^Version: //'
}

test_upgrade_kiali_with_operator() {
    log_info "=========================================="
    log_info "开始 Kiali Operator 升级测试"
    log_info "=========================================="

    local rc=0
    operator_upgrade_resolve "$KIALI_OPERATOR" "${PKG_KIALI_OPERATOR_FROM_URL:-}" \
        "${KIALI_OPERATOR_FROM_VERSION:-v2.27}" "${PKG_KIALI_OPERATOR_URL:-}" || rc=$?
    if [ "$rc" -eq 2 ]; then
        skip_test_env "目录中没有 $KIALI_OPERATOR 的 ${KIALI_OPERATOR_FROM_VERSION:-v2.27} 旧版和更新的版本，无法测试升级"
        return 0
    fi
    [ "$rc" -eq 0 ] || return 1

    # 前提网格由 update-sidecar-mode-inplace-with-operator --no-cleanup 提供；它跳过或提前失败时这里没有网格
    if ! kubectl get istio default >/dev/null 2>&1; then
        skip_test_env "未找到 Istio 资源 default（前置的 update-sidecar-mode-inplace-with-operator 未部署网格）"
        return 0
    fi

    # 1. 准备旧版 Operator（残留的 Kiali 实例由 ensure_operator_uninstalled 拒绝，不静默删除）
    log_info "步骤 1: 安装旧版 $OPUP_FROM_CSV"
    operator_upgrade_prepare "$KIALI_OPERATOR" "$KIALI_OPERATOR_NS" "$OPUP_FROM_CSV" \
        "$KIALI_CRD_REGEX" uninstall-kiali "$KIALI_CR_RESOURCES" || return 1

    # 2. 部署 Kiali 实例（kiali.mdx）
    log_info "步骤 2: 部署 Kiali 实例"
    kiali_deploy_instance || return 1
    local before
    before=$(_kiali_server_version)
    log_info "升级前 Kiali Server 版本: ${before:-<unknown>}"

    # 3. 批准 Operator 升级（文档 Upgrade Steps：升级 Operator 会自动升级 Kiali Server）
    log_info "步骤 3: 批准 Operator 升级到 $OPUP_TO_CSV"
    approve_operator_upgrade "$KIALI_OPERATOR" "$KIALI_OPERATOR_NS" "$OPUP_TO_CSV" || return 1

    # 4. Post-Upgrade Verification：Kiali Server 版本与新 Operator 同一 minor
    local to_minor version="" _
    to_minor=$(printf '%s' "$OPUP_TO_CSV" | grep -oE 'v[0-9]+\.[0-9]+')
    log_info "步骤 4: 等待 Kiali Server 升级到 ${to_minor}.x"
    for _ in $(seq 1 60); do
        version=$(_kiali_server_version)
        [[ "$version" == "${to_minor}."* ]] && break
        sleep 10
    done
    if [[ "$version" != "${to_minor}."* ]]; then
        log_error "Kiali Server 未升级: 当前 ${version:-<unknown>}，期望 ${to_minor}.x"
        kubectl -n istio-system get kiali kiali -o jsonpath='{.status}' >&2 || true
        return 1
    fi
    _wait_for_deployment istio-system kiali || return 1
    log_success "Kiali Server 版本: ${before:-<unknown>} → $version"

    local output
    output=$(runme run upgrade-kiali:get-kiali-pods 2>&1)
    if ! __cmp_lines "$output" "$(cat <<'EOF'
+ istio-system
+ kiali-
+ 1/1
+ Running
EOF
    )"; then
        log_error "Kiali Pod 状态异常"
        log_error "实际输出: $output"
        return 1
    fi
    log_success "Kiali Pod 运行正常"

    log_success "=========================================="
    log_success "Kiali Operator 升级测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

cleanup_upgrade_kiali_with_operator() {
    log_info "=========================================="
    log_info "清理 Kiali Operator 升级测试资源"
    log_info "=========================================="

    local rc=0 cmd
    if kubectl -n istio-system get kiali kiali >/dev/null 2>&1; then
        cmd=$(runme print uninstall-kiali:delete-kiali | \
            sed -e "s/<name_of_custom_resource>/kiali/g" -e "s/<namespace>/istio-system/g")
        # Operator 异常时 finalizer 无人处理，限时等待后去掉 finalizer 再删
        if ! eval "$cmd --timeout=3m"; then
            log_error "删除 Kiali 实例超时，移除 finalizer 后重试"
            rc=1
            kubectl -n istio-system patch kiali kiali --type=merge -p '{"metadata":{"finalizers":null}}' || true
            kubectl -n istio-system delete kiali kiali --ignore-not-found --timeout=1m || true
        fi
    fi
    ensure_operator_uninstalled "$KIALI_OPERATOR" "$KIALI_OPERATOR_NS" \
        "$KIALI_CRD_REGEX" uninstall-kiali "$KIALI_CR_RESOURCES" || rc=1

    [ "$rc" -eq 0 ] && log_success "测试资源清理完成"
    return "$rc"
}
