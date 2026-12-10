#!/usr/bin/env bash
# Kiali 文档测试脚本
# 测试范围：Installing via the CLI、Configuring Monitoring with Kiali、
#           Integrating distributed tracing platform，以及（可选）监控功能验证

set -e

: "${FRAMEWORK_ROOT:?该脚本需经 docs-runme-tests/run.sh 运行}"

# 加载框架函数库
source "$FRAMEWORK_ROOT/framework/common.sh"
source "$FRAMEWORK_ROOT/framework/verify.sh"
source "$FRAMEWORK_ROOT/projects/mesh/project.sh"

# 加载 Kiali 实例部署公共步骤
source "$DOC_REPO_ROOT/docs/en/integration/observability/kiali-steps.sh"

# runme 命令可以在项目的任意目录中执行

# 调用链集成配置（原 test_kiali 的步骤 8-11，抽成函数以便按 jaeger 是否就绪分支调用）
# 依赖 test_kiali 中已 export 的 PLATFORM_URL / CLUSTER_NAME
_kiali_configure_tracing() {
    # 步骤 8: 计算 external_url
    # 沿用 install-tracing:set-jaeger-defaults 中的 JAEGER_BASEPATH 约定：
    #   JAEGER_BASEPATH="/clusters/${CLUSTER_NAME}/jaeger"
    local jaeger_basepath="/clusters/${CLUSTER_NAME}/jaeger"
    local external_url="${PLATFORM_URL}${jaeger_basepath}"
    log_info "步骤 8: external_url = $external_url"

    # 步骤 9: 获取调用链集成 YAML 模板
    log_info "步骤 9: 获取 config-kiali:tracing-yaml 模板"
    runme print config-kiali:tracing-yaml > /tmp/kiali_cr.yaml || {
        log_error "获取 tracing-yaml 模板失败"
        return 1
    }

    # 步骤 10: 改写 YAML
    #   - disable_version_check: true -> false（启用 external_url 后允许版本探测）
    #   - 将注释行 `# external_url: "<platform-url>/clusters/<cluster-name>/jaeger"`
    #     替换为实际可用的 `external_url: "${PLATFORM_URL}${JAEGER_BASEPATH}"` 值
    # 使用 "sed > tmp && mv" 模式替代 `sed -i`，兼容 GNU sed (Linux) 与 BSD sed (macOS)：
    # 后者 -i 必须显式带备份扩展名参数，与 GNU 不一致；改用 POSIX 重定向写法可在两端通用。
    log_info "步骤 10: 改写 disable_version_check / external_url"
    if ! sed \
            -e 's/disable_version_check: true/disable_version_check: false/' \
            -e "s|# external_url: \"<platform-url>/clusters/<cluster-name>/jaeger\"|external_url: \"${external_url}\"|" \
            /tmp/kiali_cr.yaml > /tmp/kiali_cr.yaml.new; then
        rm -f /tmp/kiali_cr.yaml.new
        log_error "改写 disable_version_check / external_url 失败"
        return 1
    fi
    mv /tmp/kiali_cr.yaml.new /tmp/kiali_cr.yaml

    # 校验 sed 改写结果
    if ! grep -q "disable_version_check: false" /tmp/kiali_cr.yaml; then
        log_error "disable_version_check 未改写为 false"
        cat /tmp/kiali_cr.yaml
        return 1
    fi
    if ! grep -qE "^[[:space:]]*external_url:" /tmp/kiali_cr.yaml; then
        log_error "external_url 注释未被放开"
        cat /tmp/kiali_cr.yaml
        return 1
    fi
    # 校验 use_waypoint_name: false（Istio 1.31 起 waypoint 按目标服务 FQDN 上报 span，
    # Kiali 按服务名查询；为 true 时会去查 waypoint.<ns>，ambient 调用链为空）
    if ! grep -q "use_waypoint_name: false" /tmp/kiali_cr.yaml; then
        log_error "use_waypoint_name: false 未包含在 tracing 配置模板中"
        cat /tmp/kiali_cr.yaml
        return 1
    fi
    log_success "kiali_cr.yaml 改写完成"

    # 步骤 11: 在 /tmp 下应用 patch（命令使用 `cat kiali_cr.yaml` 相对路径）
    log_info "步骤 11: 应用 Kiali 调用链集成 patch"
    local patch_cmd patch_output expected_patch
    patch_cmd=$(runme print config-kiali:apply-tracing-patch)
    patch_output=$(cd /tmp && eval "$patch_cmd" 2>&1) || {
        log_error "应用调用链集成 patch 失败: $patch_output"
        return 1
    }

    expected_patch=$(runme print config-kiali:apply-tracing-patch-output)
    if ! __cmp_contains "$patch_output" "$expected_patch"; then
        log_error "调用链集成 patch 输出验证失败"
        log_error "期待包含: $expected_patch"
        log_error "实际输出: $patch_output"
        return 1
    fi

    log_info "等待 Kiali CR 就绪"
    kubectl -nistio-system wait --for=condition=Successful kiali/kiali --timeout=3m || {
        log_warn "等待 Kiali CR 就绪超时，继续执行..."
    }
    log_info "等待 Kiali Deployment 就绪"
    _wait_for_deployment istio-system kiali || {
        log_error "等待 Kiali Deployment 就绪超时"
        return 1
    }

    log_success "Kiali 调用链集成配置完成"
    return 0
}

test_kiali() {
    log_info "=========================================="
    log_info "开始 Kiali 文档测试"
    log_info "=========================================="
    
    log_info "开始安装 Kiali Operator"
    # 使用通用 install_operator 函数安装 kiali-operator
    install_operator \
        "kiali-operator" \
        "kiali-operator" \
        "$PKG_KIALI_OPERATOR_URL" \
        "install-kiali"
    log_success "Kiali Operator 安装测试完成"

    log_info "=========================================="
    log_info "开始配置 Kiali 与监控集成"
    log_info "=========================================="

    kiali_deploy_instance || return 1

    # ==========================================================================
    # 调用链集成配置（仅在 jaeger-system/jaeger-collector svc 存在时执行）
    # ==========================================================================
    log_info "=========================================="
    log_info "检查是否启用 Kiali 调用链集成"
    log_info "=========================================="

    # 是否已对接调用链平台——决定后面的监控功能验证要不要把 tracing 探活当作硬性条件
    local tracing_integrated=false
    if kubectl -n jaeger-system get svc jaeger-collector >/dev/null 2>&1; then
        log_info "检测到 jaeger-collector svc，继续执行调用链集成测试"
        _kiali_configure_tracing || return 1
        tracing_integrated=true
    else
        log_warn "未检测到 jaeger-system/jaeger-collector，跳过 Kiali 调用链集成测试"
    fi

    # ==========================================================================
    # 监控功能验证（默认关闭，KIALI_VERIFY_MONITORING=true 时执行）
    #
    # 上面的步骤只能证明「Kiali 装起来了」：CSV Succeeded、Kiali CR Successful、
    # Deployment 就绪。而 kiali.yaml 里最容易配错的 external_services
    # （prometheus 的 url / basic-auth Secret / thanos_proxy，tracing 的
    # internal_url / use_grpc）配错时 Kiali 照样能起来，必须真查一次监控后端才暴露。
    # 具体断言见 docs-runme-tests/projects/mesh/kiali-monitoring.sh。
    # ==========================================================================
    # 两个仓库的改动可能不同时落地（lynx/docs-refs.tsv 里 mesh 指向的是会移动的分支），
    # 框架尚未带上 kiali-monitoring.sh 时不应让整篇文档测试挂掉——但开关已打开却做不了
    # 验证属于配置错误，必须报错而不是静默跳过。
    if declare -f verify_kiali_monitoring > /dev/null 2>&1; then
        verify_kiali_monitoring "$PLATFORM_URL" "$CLUSTER_NAME" "$tracing_integrated" || return 1
    elif [ "${KIALI_VERIFY_MONITORING:-false}" = "true" ]; then
        log_error "当前 docs-runme-tests 框架缺少 verify_kiali_monitoring（projects/mesh/kiali-monitoring.sh），无法执行监控功能验证"
        return 1
    else
        log_info "当前 docs-runme-tests 框架不含 verify_kiali_monitoring，跳过监控功能验证"
    fi

    log_success "=========================================="
    log_success "Kiali 文档测试完成，所有验证通过！"
    log_success "=========================================="
    return 0
}
