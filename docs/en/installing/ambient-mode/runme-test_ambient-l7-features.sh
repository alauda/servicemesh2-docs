#!/usr/bin/env bash
# Ambient 模式 L7 特性（流量路由 + 授权策略）测试脚本

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

# 加载框架函数库
source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

# runme 命令可以在项目的任意目录中执行

# 循环执行 verify-traffic-split 块，累计 v1/v2 命中数，二者都出现即通过
# 参数: $1 总超时秒数
_verify_traffic_split() {
    local timeout=$1 deadline round=0 rc output v1 v2 other
    local total_v1=0 total_v2=0 total_other=0
    deadline=$(( $(date +%s) + timeout ))

    while :; do
        round=$((round + 1))
        # 最后一个响应未命中时 grep 返回 1，块整体非 0；不据此判失败，以计数为准
        rc=0
        output=$(runme run ambient-l7-features:verify-traffic-split 2>&1) || rc=$?
        output=$(__strip_ansi "$output")

        v1=$(grep -cx 'reviews-v1' <<<"$output" || true)
        v2=$(grep -cx 'reviews-v2' <<<"$output" || true)
        other=$(grep -cvx 'reviews-v[12]' <<<"$output" || true)
        total_v1=$((total_v1 + v1))
        total_v2=$((total_v2 + v2))
        total_other=$((total_other + other))
        log_info "第 ${round} 轮(rc=${rc}): reviews-v1=${v1} reviews-v2=${v2} 其他=${other}；累计 v1=${total_v1} v2=${total_v2} 其他=${total_other}"

        if (( total_v1 > 0 && total_v2 > 0 )); then
            return 0
        fi
        if (( $(date +%s) >= deadline )); then
            log_error "最后一轮输出: $output"
            return 1
        fi
        sleep 5
    done
}

# 流量分发失败时的诊断信息，全部容错
_dump_traffic_split_diagnostics() {
    log_info "---- 诊断: HTTPRoute reviews status ----"
    kubectl get httproute reviews -n bookinfo -o jsonpath='{.status}' 2>&1 || true
    echo

    log_info "---- 诊断: waypoint Deployment / Pod ----"
    kubectl get deployment,pod -n bookinfo -l gateway.networking.k8s.io/gateway-name=waypoint -o wide 2>&1 || true

    log_info "---- 诊断: reviews Pod ----"
    kubectl get pod -n bookinfo -l app=reviews -o wide 2>&1 || true

    log_info "---- 诊断: waypoint 路由（istioctl proxy-config routes） ----"
    istioctl proxy-config routes deploy/waypoint -n bookinfo 2>&1 || true
    # 只摘 reviews 的加权集群，确认 80/20 是否已下发
    istioctl proxy-config routes deploy/waypoint -n bookinfo -o json 2>&1 \
        | grep -E '"name": "outbound\|9080\|\|reviews-v[12]|"weight"' || true
}

test_ambient_l7_features() {
    log_info "=========================================="
    log_info "开始 Ambient 模式 L7 特性测试"
    log_info "=========================================="

    # ==========================================
    # Section 1: 流量路由（Traffic Routing）
    # ==========================================

    # 步骤 1.1: 保存 HTTPRoute YAML 到 /tmp
    log_info "步骤 1.1: 生成 traffic-route.yaml 文件"
    runme print ambient-l7-features:traffic-route-yaml > /tmp/traffic-route.yaml || {
        log_error "生成 traffic-route.yaml 失败"
        return 1
    }

    # 步骤 1.2: 在 /tmp 目录执行 kubectl apply
    log_info "步骤 1.2: 应用流量路由配置"
    kubectl_apply_runme_block "ambient-l7-features:apply-traffic-route" "/tmp/" || {
        log_error "应用流量路由配置失败"
        return 1
    }

    kubectl wait \
      --for=jsonpath='{.status.parents[?(@.parentRef.name=="reviews")].conditions[?(@.type=="Accepted")].status}'=True \
      httproute/reviews -n bookinfo --timeout=60s || {
        log_error "等待 HTTPRoute 被接受失败"
        return 1
    }
    log_success "HTTPRoute 已被接受"

    # 步骤 1.3: 验证流量分发（80/20 概率性输出，检查 reviews-v1 和 reviews-v2 都出现）
    # NOTE: Accepted 只代表控制面已接受，waypoint 的路由可能还没下发；且单轮 20 次全中 v1
    # 的概率约 1%（ACP-59670）。故按轮执行文档块（每轮 50 次）累计计数，限时 60s。
    log_info "步骤 1.3: 验证流量分发"
    if ! _verify_traffic_split 60; then
        log_error "流量分发验证失败：60s 内未同时出现 reviews-v1 和 reviews-v2"
        _dump_traffic_split_diagnostics
        return 1
    fi
    log_success "流量分发验证通过（reviews-v1 和 reviews-v2 均出现）"

    # ==========================================
    # Section 2: 授权策略（Authorization Policy）
    # ==========================================

    # 步骤 2.1: 保存 AuthorizationPolicy YAML 到 /tmp
    log_info "步骤 2.1: 生成 authorization-policy.yaml 文件"
    runme print ambient-l7-features:authz-policy-yaml > /tmp/authorization-policy.yaml || {
        log_error "生成 authorization-policy.yaml 失败"
        return 1
    }

    # 步骤 2.2: 在 /tmp 目录执行 kubectl apply
    log_info "步骤 2.2: 应用授权策略"
    kubectl_apply_runme_block "ambient-l7-features:apply-authz-policy" "/tmp/" || {
        log_error "应用授权策略失败"
        return 1
    }

    # 步骤 2.3: 创建 curl 命名空间
    log_info "步骤 2.3: 创建 curl 命名空间"
    runme run ambient-l7-features:create-ns-curl || {
        log_error "创建 curl 命名空间失败"
        return 1
    }

    # 步骤 2.4: 部署 curl 客户端
    log_info "步骤 2.4: 部署 curl 客户端"
    kubectl_apply_with_mirror ambient-l7-features:deploy-curl || {
        log_error "部署 curl 客户端失败"
        return 1
    }

    # 步骤 2.5: 标记 discovery 标签
    log_info "步骤 2.5: 标记 istio-discovery=enabled 标签"
    runme run ambient-l7-features:label-curl-discovery || {
        log_error "标记 discovery 标签失败"
        return 1
    }

    # 步骤 2.6: 标记 ambient 标签
    log_info "步骤 2.6: 启用 curl 命名空间的 ambient 模式"
    runme run ambient-l7-features:label-curl-ambient || {
        log_error "标记 ambient 标签失败"
        return 1
    }

    # 步骤 2.7: 等待 curl deployment 就绪
    log_info "步骤 2.7: 等待 curl deployment 就绪"
    _wait_for_deployment curl curl

    # 步骤 2.8: 验证 GET 请求返回 HTTP 200
    log_info "步骤 2.8: 验证 GET 请求被允许（HTTP 200）"
    local get_output get_expected
    get_output=$(runme run ambient-l7-features:verify-get-allowed 2>&1)
    get_expected=$(runme print ambient-l7-features:verify-get-allowed-output)

    if ! __cmp_contains "$get_output" "$get_expected"; then
        log_error "GET 请求验证失败"
        log_error "期待输出: $get_expected"
        log_error "实际输出: $get_output"
        return 1
    fi
    log_success "GET 请求验证通过（HTTP 200）"

    # 步骤 2.9: 验证 POST 请求返回 HTTP 403
    log_info "步骤 2.9: 验证 POST 请求被拒绝（HTTP 403）"
    local post_output post_expected
    post_output=$(runme run ambient-l7-features:verify-post-denied 2>&1)
    post_expected=$(runme print ambient-l7-features:verify-post-denied-output)

    if ! __cmp_contains "$post_output" "$post_expected"; then
        log_error "POST 请求验证失败"
        log_error "期待输出: $post_expected"
        log_error "实际输出: $post_output"
        return 1
    fi
    log_success "POST 请求验证通过（HTTP 403）"

    # 步骤 2.10: 验证其他服务 GET 被 RBAC 拒绝
    log_info "步骤 2.10: 验证其他服务 GET 请求被 RBAC 拒绝"
    local rbac_output rbac_expected
    rbac_output=$(runme run ambient-l7-features:verify-get-denied 2>&1)
    rbac_expected=$(runme print ambient-l7-features:verify-get-denied-output)

    if ! __cmp_contains "$rbac_output" "$rbac_expected"; then
        log_error "RBAC 拒绝验证失败"
        log_error "期待输出: $rbac_expected"
        log_error "实际输出: $rbac_output"
        return 1
    fi
    log_success "RBAC 拒绝验证通过"

    log_success "=========================================="
    log_success "Ambient 模式 L7 特性测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}

# cleanup 函数：清理测试资源（兜底清理，容错处理）
cleanup_ambient_l7_features() {
    log_info "=========================================="
    log_info "清理 L7 特性测试资源"
    log_info "=========================================="

    # 清理流量路由
    runme run ambient-l7-features:cleanup-traffic-route || {
        log_error "清理流量路由失败"
        return 1
    }

    # 清理授权策略资源
    # NOTE: 测试可能在创建这些资源之前就失败退出（如步骤 1.3 未通过，curl 命名空间尚未建）。
    # 文档块里的 `kubectl label namespace curl ...-` 不支持 --ignore-not-found，命名空间不存在
    # 时会整块报错，把一次早退放大成额外的 cleanup 失败。故先探测，缺失时只做幂等的删除。
    if kubectl get namespace curl >/dev/null 2>&1; then
        runme_run_with_assets ambient-l7-features:cleanup-authorization-policy || {
            log_error "清理授权策略资源失败"
            return 1
        }
    else
        log_warn "curl 命名空间不存在，跳过文档 cleanup 块（测试可能在创建资源前已退出）"
        kubectl delete -n bookinfo authorizationpolicy productpage-waypoint --ignore-not-found || {
            log_error "清理授权策略失败"
            return 1
        }
    fi

    log_success "测试资源清理完成"
    return 0
}
