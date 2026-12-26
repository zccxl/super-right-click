#!/bin/zsh
# 日常调试：Debug 构建 → 安装到 /Applications → 注册扩展
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/install_app.zsh

require_signing_identity
./scripts/build.sh Debug
echo "即将更新 /Applications/SuperRightClick.app 并重启访达。"
install_app "build/DerivedData/Build/Products/Debug/SuperRightClick.app"

echo "---- 注册状态（应该只有 /Applications 这一份）----"
pluginkit -m -v -i "$EXTENSION_ID"
echo "完成。在访达里右键试试。"
