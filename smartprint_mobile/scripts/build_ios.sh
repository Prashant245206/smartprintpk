#!/usr/bin/env bash
# Builds the SmartPrint iOS project for signing/archive on macOS with Xcode.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v flutter >/dev/null 2>&1; then
  echo "Flutter SDK not found. Install Flutter on macOS with Xcode." >&2
  exit 1
fi

flutter pub get
flutter analyze
flutter test
flutter build ios --release --no-codesign
echo "iOS project built. Open ios/Runner.xcworkspace in Xcode to configure Signing & Capabilities."
