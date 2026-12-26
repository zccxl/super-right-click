#!/bin/zsh
# 发布流程：本地签名的 Release 构建 → DMG → SHA-256
# 用法: ./scripts/release.sh [版本号] [--force]
#   不写版本号时用 project.yml 里的 MARKETING_VERSION
#   同一版本的 DMG 已经存在时会停下来，加 --force 才覆盖
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/install_app.zsh
require_signing_identity

VERSION="" FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    [0-9]*.[0-9]*) VERSION="$arg" ;;
    *) echo "看不懂的参数：$arg（用法: ./scripts/release.sh [版本号] [--force]）" >&2; exit 2 ;;
  esac
done
[[ -n "$VERSION" ]] || VERSION=$(sed -nE 's/^ *MARKETING_VERSION: *"?([0-9][0-9.]*)"?.*/\1/p' project.yml | head -1)
if ! [[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "版本号需要三个数字段，例如 3.1.0" >&2
  exit 2
fi

DMG="dist/SuperRightClick-$VERSION.dmg"
if [[ -e "$DMG" && $FORCE == 0 ]]; then
  echo "$DMG 已经存在，没有改动任何东西。" >&2
  echo "发布新版本：先改 project.yml 里的 MARKETING_VERSION；要覆盖这个安装包：加 --force" >&2
  exit 1
fi
BUILD_NUM=$(date +%Y%m%d%H%M)
mkdir -p dist
WORK=$(mktemp -d dist/.package.XXXXXX)
MOUNT=""
cleanup() {
  if [[ -n "$MOUNT" ]]; then
    hdiutil detach "$MOUNT" -quiet || return
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "==> 构建 Release（版本 $VERSION, build $BUILD_NUM）"
./scripts/build.sh Release MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUM"
APP_SRC="build/DerivedData/Build/Products/Release/SuperRightClick.app"

echo "==> 打包 DMG（带背景与图标布局）"
mkdir -p "$WORK/staging/.background"
ditto --noextattr "$APP_SRC" "$WORK/staging/SuperRightClick.app"
codesign --verify --deep --strict "$WORK/staging/SuperRightClick.app"
ln -s /Applications "$WORK/staging/Applications"
swift scripts/make_dmg_bg.swift "$VERSION" >/dev/null
cp build/dmg/bg.png "$WORK/staging/.background/bg.png"
VOLNAME="SuperRightClick-$VERSION"
TMP_DMG="$WORK/layout.dmg"

# 先做读写镜像 → 让访达设好背景和图标位置 → 转成压缩格式
hdiutil create -volname "$VOLNAME" -srcfolder "$WORK/staging" -format UDRW "$TMP_DMG" >/dev/null

# 布局要到卸载磁盘时访达才写进映像，所以每次都卸载后重新打开核对，没存上就再来一次
LAYOUT_OK=0
for attempt in 1 2 3; do
  # 必须挂在 /Volumes 下，挂到别处访达看不见，布局就设不上。-nobrowse 只是不让它出现在桌面和边栏
  MOUNT=$(hdiutil attach "$TMP_DMG" -nobrowse | sed -nE 's|^.*(/Volumes/.*)$|\1|p')
  [[ "$MOUNT" == /Volumes/* ]] || { echo "DMG 挂载失败" >&2; exit 1; }
  # 同名的磁盘已经开着时，系统会在名字后面加序号，所以用实际挂载到的名字
  DISK="${MOUNT:t}"
  SCRIPT_OK=1
  osascript <<AS || SCRIPT_OK=0
with timeout of 30 seconds
  tell application "Finder"
    -- 状态栏和路径栏是所有访达窗口共用的开关，排版时要关掉。先开一个普通窗口，记下平时的样子
    set spare to make new Finder window
    set usualBounds to bounds of spare
    set usualStatusbar to statusbar visible of spare
    set usualPathbar to pathbar visible of spare
    close spare

    set w to missing value
    set whatWentWrong to ""
    try
      -- 新开一个窗口：直接 open 可能并进已有窗口的标签页，尺寸就存错了
      set w to make new Finder window to disk "$DISK"
      -- 切换视图、收起各种栏都有动画，要等上一步做完，不然后面设的会被它冲掉
      delay 0.5
      set current view of w to icon view
      delay 0.5
      set toolbar visible of w to false
      delay 0.5
      set statusbar visible of w to false
      delay 0.5
      set pathbar visible of w to false
      delay 0.5
      -- 内容区 660x400（和背景图一样大），再加 32 的标题栏
      set bounds of w to {300, 200, 960, 632}
      delay 0.5
      set o to icon view options of w
      set arrangement of o to not arranged
      set icon size of o to 128
      set text size of o to 13
      set background picture of o to file ".background:bg.png" of disk "$DISK"
      set position of item "SuperRightClick.app" of disk "$DISK" to {160, 230}
      set position of item "Applications" of disk "$DISK" to {500, 230}
      delay 1
    on error message
      set whatWentWrong to message
    end try
    if w is not missing value then close w

    -- 新开的窗口会沿用刚才收起的样子，把它改回平时的样子再关掉，以后打开的访达窗口就和原来一样
    set spare to make new Finder window
    delay 0.5
    set statusbar visible of spare to usualStatusbar
    delay 0.5
    set pathbar visible of spare to usualPathbar
    delay 0.5
    set bounds of spare to usualBounds
    delay 0.5
    close spare
    if whatWentWrong is not "" then error whatWentWrong
  end tell
end timeout
AS
  # 访达显示过映像里的 App，系统可能把它也登记了。注销掉，免得右键菜单找错副本
  unregister_build "$MOUNT/SuperRightClick.app"
  hdiutil detach "$MOUNT" -quiet || { sleep 2; hdiutil detach "$MOUNT" -force -quiet; }

  MOUNT=""
  CHECK="$WORK/check"
  mkdir -p "$CHECK"
  hdiutil attach "$TMP_DMG" -readonly -nobrowse -mountpoint "$CHECK" -quiet
  MOUNT="$CHECK"
  (( SCRIPT_OK )) && LC_ALL=C grep -q backgroundImageAlias "$CHECK/.DS_Store" \
    && LC_ALL=C grep -q '{660, 432}' "$CHECK/.DS_Store" && LAYOUT_OK=1
  hdiutil detach "$CHECK" -quiet
  MOUNT=""
  rmdir "$CHECK"
  (( LAYOUT_OK )) && break
done
hdiutil convert "$TMP_DMG" -format UDZO -o "$WORK/final.dmg" >/dev/null
hdiutil verify "$WORK/final.dmg" >/dev/null
mv -f "$WORK/final.dmg" "$DMG"
shasum -a 256 "$DMG" | sed 's|  dist/|  |' > "$WORK/checksum"
mv -f "$WORK/checksum" "$DMG.sha256"
(( LAYOUT_OK )) || echo "注意：试了 $attempt 次，DMG 的背景和图标位置都没有设上。安装包本身可以正常使用" >&2

echo "已打包 $VERSION（build $BUILD_NUM），使用本地签名，尚未经 Apple 公证。"
echo "$DMG"
cat "$DMG.sha256"
