#!/bin/zsh
# Generate the project, then build all three targets without installing them.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/install_app.zsh

configuration=${1:-Release}
case "$configuration" in
  Debug|Release) ;;
  *) echo "Usage: scripts/build.sh [Debug|Release] [xcodebuild settings...]" >&2; exit 2 ;;
esac
if (( $# )); then shift; fi
app="$PWD/build/DerivedData/Build/Products/$configuration/SuperRightClick.app"
trap 'if [[ -d "$app" ]]; then unregister_build "$app"; fi' EXIT

signing=(CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=)
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  signing=("CODE_SIGN_IDENTITY=$SIGN_IDENTITY")
fi

xcodegen generate
xcodebuild -project SuperRightClick.xcodeproj -scheme SuperRightClick \
  -configuration "$configuration" -derivedDataPath build/DerivedData \
  -destination 'generic/platform=macOS' REGISTER_WITH_LAUNCH_SERVICES=NO \
  "${signing[@]}" "$@" build

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --verify --deep --strict "$app"
fi
echo "Built $app"
