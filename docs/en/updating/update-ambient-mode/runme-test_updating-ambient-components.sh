#!/usr/bin/env bash
# Ambient 模式组件升级文档测试脚本
# 流程：铺垫安装 v1.30.4 ambient 环境（Istio/IstioCNI/ZTunnel + bookinfo）
#       → 按 控制面 → IstioCNI → ZTunnel 顺序升级到 v1.31.5 → 验证工作负载
# 清理：cleanup 函数执行文档 update-ambient:cleanup 块（含 bookinfo 与三组件回收）

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

# 加载框架函数库
source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

# 加载 ambient 组件升级公共步骤（Section 1–5）
source "$DOC_REPO_ROOT/docs/en/updating/update-ambient-mode/updating-ambient-components-steps.sh"

# runme 命令可以在项目的任意目录中执行

test_updating_ambient_components() {
    log_info "=========================================="
    log_info "开始 Ambient 模式组件升级测试"
    log_info "=========================================="

    ambient_update_deploy || return 1
    ambient_update_upgrade || return 1
    ambient_update_verify || return 1

    # ==========================================
    # Section 6: 升级后 Kiali tracing 配置（use_waypoint_name）
    # ==========================================
    # Istio 1.30 的 waypoint 把 span 上报在 waypoint.<ns> 下，1.31 起改回目标服务 FQDN，
    # 从 1.30 升到 1.31 后需关闭 use_waypoint_name，Kiali 才能查到 ambient 工作负载的调用链。
    # 文档该步骤以"已安装 Kiali 并集成 tracing"为前提；本测试流程不安装 Kiali，
    # 故先守卫 Kiali CR 是否存在（参照 runme-test_kiali.sh 对 jaeger 的守卫方式），
    # 不存在时跳过，避免 patch 不存在的资源导致误报失败。

    # 28. 关闭 use_waypoint_name（仅在 istio-system/kiali CR 存在时执行）
    if kubectl -nistio-system get kiali kiali >/dev/null 2>&1; then
        log_info "步骤 28: 关闭 Kiali use_waypoint_name"
        local kiali_patch_output kiali_patch_expected
        kiali_patch_output=$(runme run update-ambient:disable-kiali-waypoint-tracing 2>&1) || {
            log_error "关闭 use_waypoint_name 失败"
            log_error "输出: $kiali_patch_output"
            return 1
        }
        kiali_patch_expected=$(runme print update-ambient:disable-kiali-waypoint-tracing-output)
        if ! __cmp_contains "$kiali_patch_output" "$kiali_patch_expected"; then
            log_error "关闭 use_waypoint_name 输出验证失败"
            log_error "期待输出: $kiali_patch_expected"
            log_error "实际输出: $kiali_patch_output"
            return 1
        fi
        log_success "use_waypoint_name 已关闭"

        # 29. 等待 Kiali Operator 调和并滚动重启 Kiali
        log_info "步骤 29: 等待 Kiali CR 就绪与 Deployment 滚动完成"
        runme run update-ambient:wait-kiali-waypoint-tracing || {
            log_error "等待 Kiali 调和/滚动失败"
            return 1
        }
        log_success "Kiali tracing 配置更新完成"
    else
        log_warn "未检测到 istio-system/kiali CR，跳过 Kiali use_waypoint_name 配置步骤"
    fi

    log_success "=========================================="
    log_success "Ambient 模式组件升级测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

# cleanup 函数：清理测试资源（bookinfo + 三组件 CR + 三命名空间）
cleanup_updating_ambient_components() {
    log_info "=========================================="
    log_info "清理 Ambient 模式组件升级测试资源"
    log_info "=========================================="

    runme run update-ambient:cleanup || {
        log_error "清理资源失败"
        return 1
    }

    log_success "测试资源清理完成"
    return 0
}
