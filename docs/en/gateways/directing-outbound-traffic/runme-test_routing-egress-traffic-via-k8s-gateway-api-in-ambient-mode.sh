#!/usr/bin/env bash
# Ambient 模式下通过 K8s Gateway API 路由 Egress 流量测试脚本

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

# 加载框架函数库
source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

# runme 命令可以在项目的任意目录中执行

# kubectl exec 分离 stdout/stderr，runme 以 PTY 捕获后再合并，curl -v 的状态行可能没有前导 <。
# < 是 curl 的输出标记，不是 HTTP 协议字段。只校验最终 HTTP 200 和 Envoy 响应头。
_ambient_egress_verify_output() {
    local output=$1 normalized status_line
    normalized=${output//$'\r'}
    case "$normalized" in
        *$'\033'*) normalized=$(__strip_ansi "$normalized") ;;
    esac
    status_line=$(printf '%s\n' "$normalized" |
        grep -E '^<?[[:space:]]*HTTP/[0-9.]+ [0-9]{3}([[:space:]]|$)' | tail -n 1 || true)

    printf '%s\n' "$status_line" | grep -Eq '^<?[[:space:]]*HTTP/[0-9.]+ 200([[:space:]]|$)' &&
        __cmp_contains "$output" 'server: istio-envoy'
}

test_ambient_egress_gateway() {
    log_info "=========================================="
    log_info "开始 Ambient 模式 Egress Gateway 测试"
    log_info "=========================================="

    # 前置：EGRESS_EXTERNAL_MOCK=true 时部署集群内的模拟外部服务（不依赖外网），否则 no-op
    egress_mock_setup || return 1

    # 步骤 1: 创建 egress-gateway 命名空间
    log_info "步骤 1: 创建 egress-gateway 命名空间"
    _create_namespace_safe ambient-egress:create-namespace egress-gateway || {
        log_error "创建 egress-gateway 命名空间失败"
        return 1
    }

    # 步骤 2: 添加 istio-discovery 标签
    log_info "步骤 2: 添加 istio-discovery=enabled 标签"
    runme run ambient-egress:label-discovery || {
        log_error "添加 istio-discovery 标签失败"
        return 1
    }

    # 步骤 3: 启用 ambient 模式
    log_info "步骤 3: 启用 ambient 模式"
    runme run ambient-egress:label-ambient || {
        log_error "启用 ambient 模式失败"
        return 1
    }

    # 步骤 4: 生成 egress-se.yaml 文件
    log_info "步骤 4: 生成 egress-se.yaml 文件"
    runme print ambient-egress:service-entry-yaml > /tmp/egress-se.yaml || {
        log_error "生成 egress-se.yaml 失败"
        return 1
    }

    # 步骤 5: 应用 ServiceEntry
    log_info "步骤 5: 应用 ServiceEntry"
    kubectl_apply_runme_block "ambient-egress:apply-service-entry" "/tmp/" || {
        log_error "应用 ServiceEntry 失败"
        return 1
    }
    # 内网模拟时 ServiceEntry 的 endpoints 指向模拟服务（默认 no-op）。
    # ambient 不加 hostAliases：ztunnel 的 DNS 代理把主机解析成 ServiceEntry 的 VIP
    egress_mock_patch_service_entry egress-gateway httpbin-ext || return 1

    # 步骤 6: 为 istio-waypoint 网关类打 seccompProfile overlay
    # egress-gateway 命名空间启用 Restricted PSA，waypoint pod 需要 RuntimeDefault seccomp 才能准入；
    # 必须在创建 Gateway 之前打，否则 waypoint Deployment 会被准入控制拒绝
    log_info "步骤 6: 为 istio-waypoint 网关类打 seccompProfile overlay"
    runme run ambient-egress:patch-gatewayclass || {
        log_error "配置 istio-waypoint 网关类 seccompProfile 失败"
        return 1
    }

    # 步骤 7: 生成 waypoint.yaml 文件
    log_info "步骤 7: 生成 waypoint.yaml 文件"
    runme print ambient-egress:waypoint-yaml > /tmp/waypoint.yaml || {
        log_error "生成 waypoint.yaml 失败"
        return 1
    }

    # 步骤 8: 应用 waypoint 配置
    log_info "步骤 8: 应用 waypoint 配置"
    kubectl_apply_runme_block "ambient-egress:apply-waypoint" "/tmp/" || {
        log_error "应用 waypoint 失败"
        return 1
    }

    # 步骤 8a: (仅 ENABLE_GW_LINUX_KERNEL_COMPAT=true 生效) waypoint 监听高端口，按 Scenario 1 非 root 处理
    apply_kernel_compat_k8s_gateway_api egress-gateway waypoint false || return 1

    # 步骤 9: 等待 waypoint 部署就绪
    log_info "步骤 9: 等待 waypoint 部署就绪"
    _wait_for_deployment egress-gateway waypoint

    # 步骤 10: 验证 Gateway 状态
    # 输出包含动态值（ADDRESS、AGE），使用 __cmp_lines 验证关键字段
    log_info "步骤 10: 验证 Gateway 状态"
    local gw_output
    gw_output=$(runme run ambient-egress:verify-gateway 2>&1)

    if ! __cmp_lines "$gw_output" "$(cat <<'EOF'
+ waypoint
+ istio-waypoint
+ True
EOF
    )"; then
        log_error "Gateway 状态验证失败"
        log_error "实际输出: $gw_output"
        return 1
    fi
    log_success "Gateway 状态验证通过"

    # 步骤 11: 部署 curl 客户端
    log_info "步骤 11: 部署 curl 客户端"
    kubectl_apply_with_mirror ambient-egress:deploy-curl || {
        log_error "部署 curl 客户端失败"
        return 1
    }

    # 步骤 12: 等待 curl 部署就绪
    log_info "步骤 12: 等待 curl 部署就绪"
    _wait_for_deployment egress-gateway curl

    # 步骤 13: 获取 curl pod 名称
    log_info "步骤 13: 获取 curl pod 名称"
    eval "$(runme print ambient-egress:get-curl-pod)" || {
        log_error "获取 curl pod 名称失败"
        return 1
    }
    log_info "CURL_POD=$CURL_POD"

    # 步骤 14: 验证 egress 连通性
    # 请求外部服务 httpbingo.org，可能受网络波动影响，使用 retry_command 重试
    log_info "步骤 14: 验证 egress 连通性"
    local egress_output
    egress_output=$(retry_command "runme run ambient-egress:verify-egress 2>&1" 10 5)

    if ! _ambient_egress_verify_output "$egress_output"; then
        log_error "Egress 连通性验证失败"
        log_error "实际输出: $egress_output"
        return 1
    fi
    log_success "Egress 连通性验证通过"

    log_success "=========================================="
    log_success "Ambient 模式 Egress Gateway 测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

# cleanup 函数：清理测试资源
cleanup_ambient_egress_gateway() {
    log_info "=========================================="
    log_info "清理 Ambient Egress Gateway 测试资源"
    log_info "=========================================="

    runme run ambient-egress:cleanup || {
        log_error "清理资源失败"
        return 1
    }
    egress_mock_cleanup || return 1

    log_success "测试资源清理完成"
    return 0
}
