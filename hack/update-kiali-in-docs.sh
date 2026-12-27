#!/bin/bash

# Copyright Istio Authors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# ============================================================================
# 参考脚本：hack/update-istio-in-docs.sh
#
# 说明：
#   此脚本仅更新 docs/en/integration/observability/kiali.mdx 中的 Kiali 版本。
#   CSV 和 VERSION 列统一使用 -r0 示例。
#
# 用法：
#   ./hack/update-kiali-in-docs.sh <NEW_VERSION> <OLD_VERSION>
#
# 示例：
#   ./hack/update-kiali-in-docs.sh 2.33.2 2.27.1
# ============================================================================

set -euo pipefail

# 参数校验
if [ "$#" -ne 2 ]; then
    echo "Error: Incorrect number of arguments." >&2
    echo "Usage: $0 <NEW_VERSION> <OLD_VERSION>" >&2
    exit 1
fi

NEW_VERSION="$1"
OLD_VERSION="$2"

# 仅更新基础版本，兼容传入候选版或正式版包号。
VERSION_REGEX='^[0-9]+\.[0-9]+\.[0-9]+(-(rc\.|r)[0-9]+)?$'
if ! [[ "$NEW_VERSION" =~ $VERSION_REGEX && "$OLD_VERSION" =~ $VERSION_REGEX ]]; then
    echo "请使用 X.Y.Z、X.Y.Z-rc.N 或 X.Y.Z-rN" >&2
    exit 1
fi
NEW_VERSION="${NEW_VERSION%%-*}-r0"
OLD_VERSION="${OLD_VERSION%%-*}-r0"
if [ "$NEW_VERSION" = "$OLD_VERSION" ]; then
    echo "插件版本未变，无需更新。"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
TARGET_FILE="$REPO_ROOT/docs/en/integration/observability/kiali.mdx"

if [ ! -f "$TARGET_FILE" ]; then
    echo "Error: Target file '$TARGET_FILE' does not exist." >&2
    exit 1
fi

# 设置 sed 命令以兼容 macOS
SED_CMD="sed"
if [[ "$(uname)" == "Darwin" ]]; then
    SED_CMD="gsed"
fi

# 检查 sed/gsed 是否可用
if ! command -v "$SED_CMD" &> /dev/null; then
    echo "Error: '$SED_CMD' command not found." >&2
    if [[ "$SED_CMD" == "gsed" ]]; then
        echo "Please install GNU sed (for example, run 'brew install gnu-sed')." >&2
    else
        echo "Please install sed." >&2
    fi
    exit 1
fi

echo "The Kiali versions to update are:"
echo "NEW_VERSION: $NEW_VERSION"
echo "OLD_VERSION: $OLD_VERSION"

if ! grep -Fq -- "$OLD_VERSION" "$TARGET_FILE"; then
    echo "Updated 0 Kiali version references in docs/en/integration/observability/kiali.mdx."
    exit 0
fi

# 为 sed 正则表达式转义版本号中的点号和加号
ESCAPED_OLD_VERSION=$(printf '%s' "$OLD_VERSION" | sed 's/[.+]/\\&/g')
MATCH_COUNT=$(grep -Fo -- "$OLD_VERSION" "$TARGET_FILE" | wc -l | tr -d ' ')

"$SED_CMD" -i -E "s/$ESCAPED_OLD_VERSION/$NEW_VERSION/g" "$TARGET_FILE"

echo "Updated $MATCH_COUNT Kiali version references in docs/en/integration/observability/kiali.mdx."
