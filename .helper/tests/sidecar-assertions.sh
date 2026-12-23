#!/usr/bin/env bash
# 在文档仓库离线验证关键断言，不访问集群。
set -eo pipefail
cd "$(dirname "$0")/../.."
FRAMEWORK_ROOT="${FRAMEWORK_ROOT:-$PWD/../docs-runme-tests}"
export PATH="$FRAMEWORK_ROOT/bin:$PATH"
source "$FRAMEWORK_ROOT/framework/common.sh"
source docs/en/installing/sidecar-injection/injection-steps.sh
source docs/en/installing/installing-service-mesh/scoping-the-service-mesh/scope-steps.sh

reject() {
    if "$@"; then
        echo "未拦截错误样本 $1" >&2
        exit 1
    fi
}

table=$(runme print injection-label:before-ns-output)
pods=$(awk 'NR>1 {print $1}' <<< "$table" | jq -Rn '
  {items:[inputs | {metadata:{name:.},spec:{containers:[{name:"app"}]},
    status:{conditions:[{type:"Ready",status:"True"}]}}]}')
_injection_match "$table" "$table" "$pods"
reject _injection_match "$table" "$(grep -v ratings-v1 <<< "$table")" "$pods"
reject _injection_match "$table" "$table" "$(jq '.items[0].spec.containers += [{name:"istio-proxy"}]' <<< "$pods")"
injected=$(runme print injection-label:after-ns-output)
native=$(jq '.items[].spec.initContainers=[{name:"istio-proxy",restartPolicy:"Always"}]' <<< "$pods")
_injection_match "$injected" "${table//1\/1/2\/2}" "$native"
reject _injection_match "$injected" "${table//1\/1/2\/2}" "$pods"

snapshot='[{"name":"outbound|9080||ratings.bookinfo.svc.test.local"},{"name":"outbound|80||other.test"}]'
_scope_match "$snapshot" '+80||other.test' '-80||example.com'
reject _scope_match "$snapshot" '-80||other.test'
reject _scope_match "$snapshot" '+80||other'
reject _scope_match '[]' '-80||other.test'
reject _scope_match '[{"name":"unrelated"}]' '-80||other.test'
reject _scope_match 'not-json' '-80||other.test' 2>/dev/null

# 命令失败不能当作排除成功。
runme() { echo 'exit 7'; }
reject _scope_check scope-import client curl '-80||other.test' 2>/dev/null
echo 'Sidecar 注入和网格范围断言通过'
