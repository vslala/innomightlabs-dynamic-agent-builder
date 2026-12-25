#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# mlx-swift (the speech model's runtime) ships a build plugin that command-line builds refuse to
# run until it is trusted; Xcode asks once interactively.
swift test --package-path Packages/AuraCore
xcodegen generate
xcodebuild -project InnomightLabsAura.xcodeproj -scheme Aura -configuration Debug test -destination 'platform=macOS' -skipPackagePluginValidation
