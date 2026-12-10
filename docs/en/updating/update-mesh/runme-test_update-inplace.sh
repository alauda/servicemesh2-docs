#!/usr/bin/env bash
# InPlace 更新策略文档测试脚本

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

# 加载框架函数库
source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

# 加载 InPlace 更新公共步骤（内部已加载 Istio CNI 升级公共步骤，对应文档步骤 4）
source "$DOC_REPO_ROOT/docs/en/updating/update-mesh/update-inplace-steps.sh"

# runme 命令可以在项目的任意目录中执行

test_update_inplace() {
    log_info "=========================================="
    log_info "开始 InPlace 更新策略测试"
    log_info "=========================================="

    update_inplace_deploy || return 1

    update_inplace_upgrade_istio || return 1

    log_success "=========================================="
    log_success "InPlace 更新策略测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

# cleanup 函数：清理测试资源
cleanup_update_inplace() {
    log_info "=========================================="
    log_info "清理 InPlace 更新策略测试资源"
    log_info "=========================================="

    runme run update-inplace:cleanup || {
        log_error "清理资源失败"
        return 1
    }

    log_success "测试资源清理完成"
    return 0
}
