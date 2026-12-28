#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# > 1 )) || [[ -n "${1:-}" && "$1" != --include-system-trash ]]; then
  echo "Usage: scripts/test.sh [--include-system-trash]" >&2
  exit 2
fi
mkdir -p build
test_dir=$(mktemp -d build/core-tests.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT

swiftc -parse-as-library -swift-version 5 -D CORE_TESTS -o "$test_dir/test_core" \
  Shared/L10n.swift Shared/ActionInfo.swift Shared/AppConfig.swift Shared/AppLog.swift \
  Shared/BatchRenamePlan.swift Shared/BridgeNotifications.swift Shared/FileIdentity.swift Shared/ConfigStore.swift \
  Shared/AccessibilityPermission.swift Shared/MediaFileClassifier.swift \
  Shared/MenuCatalog.swift Shared/MenuIconFactory.swift Shared/TemplateContent.swift \
  FinderExtension/MenuActionStore.swift \
  SuperRightClick/CoreContracts.swift SuperRightClick/ActionState.swift SuperRightClick/Archive.swift SuperRightClick/UpdateRelease.swift \
  SuperRightClick/FileOps.swift SuperRightClick/TransferPlan.swift SuperRightClick/FinderBridge.swift SuperRightClick/FinderContextReader.swift \
  SuperRightClick/Problem.swift SuperRightClick/Notice.swift SuperRightClick/Shell.swift \
  SuperRightClick/UndoCenter.swift SuperRightClick/MediaOps.swift \
  SuperRightClick/DeliveryTypes.swift SuperRightClick/DeliveryInspector.swift \
  SuperRightClick/DeliveryPlan.swift SuperRightClick/DeliveryExporter.swift \
  SuperRightClick/SplitDeliveryTypes.swift SuperRightClick/SplitPrivacy.swift \
  SuperRightClick/SplitReview.swift SuperRightClick/SplitExporter.swift \
  scripts/test_core.swift scripts/test_safety.swift scripts/test_action_state.swift scripts/test_transfer_plan.swift \
  scripts/test_media_fixes.swift scripts/test_panel_fixes.swift \
  scripts/test_delivery_review.swift scripts/test_delivery_export.swift scripts/test_delivery_flow.swift \
  scripts/test_split_privacy.swift scripts/test_split_export.swift scripts/test_split_review.swift
cp -R Shared/en.lproj "$test_dir/"
"$test_dir/test_core" -AppleLanguages '(zh-Hans)' "$@"
"$test_dir/test_core" -AppleLanguages '(en)' --test-english
