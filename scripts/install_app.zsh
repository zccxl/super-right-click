# 签名检查、取消构建临时副本的注册，以及按需安装到「应用程序」。
# 用法: source scripts/install_app.zsh; install_app <构建出来的 .app>

APP_DST="/Applications/SuperRightClick.app"
EXTENSION_ID="com.zxl.superrightclick.FinderExtension"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

unregister_build() {
  # 部分 Xcode 版本即使设置 REGISTER_WITH_LAUNCH_SERVICES=NO 也会注册已签名的副本。
  "$LSREG" -u "$1" 2>/dev/null || true
  pluginkit -r "$1/Contents/PlugIns/FinderExtension.appex" 2>/dev/null || true
}

require_signing_identity() {
  if [[ -z "${SIGN_IDENTITY:-}" || "$SIGN_IDENTITY" == "-" ]]; then
    echo "请用 SIGN_IDENTITY 指定钥匙串里的代码签名证书。可用 security find-identity -v -p codesigning 查看。" >&2
    echo "只编译和测试时可以直接执行 make build 和 make test。" >&2
    return 1
  fi
}

install_app() {
  local src="$1"
  local appex="Contents/PlugIns/FinderExtension.appex"

  # 正在复制、解压时超右会先做完再退出，所以要等它，不能直接换掉文件
  if killall SuperRightClick 2>/dev/null; then
    echo "等待超右退出…"
    local waited=0
    while pgrep -x SuperRightClick >/dev/null; do
      if (( waited++ >= 120 )); then
        echo "超右还在处理文件，没有退出。等它做完再运行一次。" >&2
        return 1
      fi
      sleep 0.5
    done
  fi

  # 在目标卷准备好完整且签名有效的新副本，再替换当前应用。
  local staging
  staging=$(mktemp -d "/Applications/.SuperRightClick.XXXXXX")
  if ! ditto "$src" "$staging/new.app" || ! codesign --verify --deep --strict "$staging/new.app"; then
    rm -rf "$staging"
    return 1
  fi
  if [[ -e "$APP_DST" ]]; then
    mv "$APP_DST" "$staging/previous.app"
  fi
  if ! mv "$staging/new.app" "$APP_DST"; then
    if [[ -e "$staging/previous.app" ]]; then
      mv "$staging/previous.app" "$APP_DST"
    fi
    rm -rf "$staging"
    return 1
  fi
  rm -rf "$staging"
  "$LSREG" -f "$APP_DST"
  pluginkit -a "$APP_DST/$appex"
  sleep 1
  pluginkit -e use -i "$EXTENSION_ID"

  # 只结束超右自己的扩展：FinderExtension 这个名字别的 App 也可能在用
  pkill -f "$APP_DST/$appex/" 2>/dev/null || true

  # 等访达换到新进程再启动超右，避开退出时的 -600。
  local old_finder new_finder attempt
  old_finder=$(pgrep -n -x -u "$UID" Finder || true)
  if [[ -n "$old_finder" ]] && kill "$old_finder" 2>/dev/null; then
    for attempt in {1..25}; do
      sleep 0.2
      new_finder=$(pgrep -n -x -u "$UID" Finder || true)
      [[ -n "$new_finder" && "$new_finder" != "$old_finder" ]] && break
    done
  fi
  open -g "$APP_DST"

  # 访达重启时 PlugInKit 偶尔会取消首次加载。仅在扩展未运行时重新申请启用。
  sleep 1
  if ! pgrep -u "$UID" -f "$APP_DST/$appex/Contents/MacOS/FinderExtension" >/dev/null; then
    pluginkit -e use -i "$EXTENSION_ID"
  fi
}
