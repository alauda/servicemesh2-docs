#!/usr/bin/env bash
# 离线回归。读取真实文档代码块，集群操作全部由本地函数模拟。
set -eo pipefail
cd "$(dirname "$0")/../.."
FRAMEWORK_ROOT=${FRAMEWORK_ROOT:-$PWD/../docs-runme-tests}
source docs/en/uninstalling/runme-test_uninstalling-alauda-build-of-kiali.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
: > "$work/actions"
runme() {
    [[ "$1" == print ]] || return 1
    command runme "$@"
}
kubectl() {
    case "$*" in
        "get crd kialis.kiali.io --ignore-not-found -o name") echo kialis.kiali.io ;;
        "get kiali -A -o json")
            echo 'groups: cannot find name for group ID 65532' >&2
            [[ "$data" != denied ]] || return 1
            printf '%s\r\n' "$data" ;;
        delete*)
            echo "$*" >> "$work/actions"
            echo 'kiali.kiali.io "kiali" deleted' ;;
        *) return 1 ;;
    esac
}
SKIP_OPERATOR_AND_CRDS=true
data='{"items":[]}'
test_uninstalling_alauda_build_of_kiali
item='{"metadata":{"namespace":"istio-system","name":"kiali"}}'
for data in denied '{}' '{"items":[{}]}' "{\"items\":[$item,$item]}"; do
    if test_uninstalling_alauda_build_of_kiali; then exit 1; fi
done
[[ ! -s "$work/actions" ]]
data="{\"items\":[$item]}"
test_uninstalling_alauda_build_of_kiali
[[ $(cat "$work/actions") == 'delete kiali/kiali -n istio-system' ]]
