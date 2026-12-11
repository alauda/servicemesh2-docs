#!/bin/bash
# ============================================================================
# Description:
#   把 Istio 的网关注入模板同步到 linux-kernel-compatibility-notice.mdx。
#   文档让用户用整份模板覆盖默认模板，模板落后时网关会停在旧版本的模板上，
#   所以每次升级 Istio 都要同步。唯一有意的改动：sysctls 换成 `sysctls: []`（带 callout）。
#
# Usage:
#   ./hack/sync-gateway-template-in-docs.sh [--check] <gateway-injection-template.yaml>
#
#   模板取自 Istio fork 对应分支：
#   manifests/charts/istio-control/istio-discovery/files/gateway-injection-template.yaml
#   --check：只比较，不一致时退出码 1。
#
# Example:
#   git -C ../service-mesh/istio show origin/istio-1.31:manifests/charts/istio-control/istio-discovery/files/gateway-injection-template.yaml > /tmp/gw.yaml
#   ./hack/sync-gateway-template-in-docs.sh /tmp/gw.yaml
# ============================================================================

set -euo pipefail

check=false
if [ "${1:-}" = "--check" ]; then
  check=true
  shift
fi
if [ $# -ne 1 ] || [ ! -f "$1" ]; then
  echo "Usage: $0 [--check] <gateway-injection-template.yaml>" >&2
  exit 1
fi
src="$1"
doc="$(cd "$(dirname "$0")/.." && pwd)/docs/en/gateways/gateway-installation/linux-kernel-compatibility-notice.mdx"
marker='{name=kernel-compat:istio-injection-template}'
indent='     '

# 上游 sysctls 三行必须原样存在，否则模板结构变了，需要人工处理
if ! grep -qxF '    sysctls:' "$src" ||
  ! grep -qxF '    - name: net.ipv4.ip_unprivileged_port_start' "$src"; then
  echo "Error: $src 中找不到 sysctls 的 net.ipv4.ip_unprivileged_port_start，模板结构有变化，请人工核对" >&2
  exit 1
fi
grep -qF "$marker" "$doc" || { echo "Error: $doc 中找不到代码块 $marker" >&2; exit 1; }

# 生成文档里的代码块内容：替换 sysctls，非空行缩进 5 格
block="$(mktemp)"
out="$(mktemp)"
trap 'rm -f "$block" "$out"' EXIT
awk -v ind="$indent" '
  $0 == "    sysctls:" { getline n; getline v
    if (n != "    - name: net.ipv4.ip_unprivileged_port_start" || v != "      value: \"0\"") { exit 2 }
    print ind "    sysctls: []  # [!code callout]"; next }
  { print ($0 == "" ? "" : ind $0) }
' "$src" >"$block" || { echo "Error: sysctls 块格式有变化，请人工核对" >&2; exit 1; }

# 替换代码块：从标记行的下一行到缩进的结束围栏
awk -v marker="$marker" -v fence="${indent}\`\`\`" -v blockfile="$block" '
  state == 0 && index($0, marker) { print; while ((getline l < blockfile) > 0) print l; state = 1; next }
  state == 1 { if ($0 == fence) { print; state = 2 }; next }
  { print }
  END { if (state != 2) exit 3 }
' "$doc" >"$out" || { echo "Error: 找不到代码块的结束围栏" >&2; exit 1; }
# 保持原文件末尾有无换行
if [ -n "$(tail -c1 "$doc")" ]; then
  perl -pi -e 'chomp if eof' "$out"
fi

if cmp -s "$doc" "$out"; then
  echo "网关注入模板已是最新"
  exit 0
fi
if $check; then
  diff -u "$doc" "$out" || true
  echo "网关注入模板与 $src 不一致" >&2
  exit 1
fi
cat "$out" >"$doc"
echo "已更新 $doc"
