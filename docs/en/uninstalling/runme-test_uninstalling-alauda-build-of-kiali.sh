#!/usr/bin/env bash
# Kiali 卸载文档测试脚本（仅测试 Uninstalling via the CLI 部分）

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

# 加载框架函数库
source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

# runme 命令可以在项目的任意目录中执行

# 测试函数：执行文档中的代码块并验证
test_uninstalling_alauda_build_of_kiali() {
    log_info "=========================================="
    log_info "开始 Kiali 卸载测试 (CLI 方式)"
    log_info "=========================================="

    if [ "${SKIP_OPERATOR_AND_CRDS:-false}" = "true" ]; then
        log_info "启用轻量清理模式：跳过卸载 kiali-operator subscription 和 Kiali CRDs"
    fi

    # 没有 Kiali CRD 的集群（例如多集群 Kiali 用例因监控存储不共用的环境前提被跳过，
    # 未在该集群安装 kiali-operator/CRD）上，卸载用例不适用，按环境跳过而不是报失败。
    local crd
    crd=$(kubectl get crd kialis.kiali.io --ignore-not-found -o name) || {
        log_error "查询 Kiali CRD 失败"
        return 1
    }
    if [ -z "$crd" ]; then
        skip_test_env "集群上没有 Kiali CRD，跳过 Kiali 卸载测试"
        return 0
    fi

    # 1. 获取 Kiali 资源名称
    log_info "步骤 1: 获取 Kiali 资源名称"
    # 沿用文档的查询范围，单独读取 JSON，避免终端告警或空列表提示被当成资源。
    local get_cmd kiali_output row kiali_namespace kiali_name
    local -a get_args
    get_cmd=$(runme print uninstall-kiali:get-kiali) || return 1
    read -r -a get_args <<< "${get_cmd//$'\r'/}"
    [[ "${get_args[*]}" == "kubectl get kiali -A" ]] || {
        log_error "无法识别 Kiali 查询命令"
        return 1
    }
    kiali_output=$("${get_args[@]}" -o json) || {
        log_error "获取 Kiali 资源失败"
        return 1
    }
    row=$(jq -er '
        if (.items | type) != "array" then error("无效的 Kiali 列表")
        elif (.items | length) == 0 then ""
        elif (.items | length) > 1 then error("存在多个 Kiali 实例，无法确定卸载目标")
        else .items[0].metadata | [(.namespace // error("缺少 namespace")), (.name // error("缺少 name"))] | @tsv
        end' <<< "$kiali_output") || return 1

    # 多集群清理可能已删除 CR，仍需继续卸载 Operator 与 CRDs。
    if [ -z "$row" ]; then
        log_info "集群上没有 Kiali 资源，跳过删除 Kiali CR"
    else
        IFS=$'\t' read -r kiali_namespace kiali_name <<< "$row"
        [[ -n "$kiali_namespace" && -n "$kiali_name" ]] || return 1
        log_info "Kiali 资源: $kiali_namespace/$kiali_name"

        # 2. 删除 Kiali 资源（使用 runme print 获取命令模板，替换为实际名称后执行）
        log_info "步骤 2: 删除 Kiali 资源"
        local delete_kiali_cmd
        delete_kiali_cmd=$(runme print uninstall-kiali:delete-kiali) || return 1
        # 将模板中的占位符替换为实际资源名称和命名空间
        delete_kiali_cmd="${delete_kiali_cmd//<name_of_custom_resource>/$kiali_name}"
        delete_kiali_cmd="${delete_kiali_cmd//<namespace>/$kiali_namespace}"
        log_info "执行命令: $delete_kiali_cmd"

        local delete_kiali_output
        local -a delete_args
        read -r -a delete_args <<< "${delete_kiali_cmd//$'\r'/}"
        delete_kiali_output=$("${delete_args[@]}" 2>&1) || {
            log_error "删除 Kiali 资源失败"
            log_error "输出: $delete_kiali_output"
            return 1
        }

        # 验证删除输出
        local expected_delete_kiali_output
        expected_delete_kiali_output=$(runme print uninstall-kiali:delete-kiali-output)
        expected_delete_kiali_output="${expected_delete_kiali_output//<name_of_custom_resource>/$kiali_name}"
        if ! __cmp_contains "$delete_kiali_output" "$expected_delete_kiali_output"; then
            log_error "删除 Kiali 资源验证失败"
            log_error "期待输出: $expected_delete_kiali_output"
            log_error "实际输出: $delete_kiali_output"
            return 1
        fi
        log_success "删除 Kiali 资源成功"
    fi

    # 3-4. (可选) 删除 kiali-operator subscription 与 Kiali CRDs
    # 受 --skip-operator-and-crds 控制：传入时保留 Operator 与 CRDs 以便后续测试复用。
    if [ "${SKIP_OPERATOR_AND_CRDS:-false}" = "true" ]; then
        log_info "步骤 3-4: 跳过卸载 kiali-operator subscription 和删除 Kiali CRDs"
    else
        # 3. 删除 kiali-operator subscription
        log_info "步骤 3: 删除 kiali-operator subscription"
        local delete_subscription_output
        delete_subscription_output=$(runme run uninstall-kiali:delete-subscription 2>&1) || {
            log_error "删除 subscription 失败"
            log_error "输出: $delete_subscription_output"
            return 1
        }

        # 验证删除输出
        local expected_subscription_output
        expected_subscription_output=$(runme print uninstall-kiali:delete-subscription-output)
        if ! __cmp_contains "$delete_subscription_output" "$expected_subscription_output"; then
            log_error "删除 subscription 验证失败"
            log_error "期待输出: $expected_subscription_output"
            log_error "实际输出: $delete_subscription_output"
            return 1
        fi
        log_success "删除 subscription 成功"

        # 4. 删除 Kiali CRDs
        log_info "步骤 4: 删除 Kiali CRDs"
        local delete_crds_output
        delete_crds_output=$(runme run uninstall-kiali:delete-crds 2>&1) || {
            log_error "删除 Kiali CRDs 失败"
            log_error "输出: $delete_crds_output"
            return 1
        }
        log_success "删除 Kiali CRDs 成功"
    fi

    log_success "=========================================="
    log_success "Kiali 卸载测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}
