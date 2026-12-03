#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo/apps/client"

flutter --version --machine | python3 -c '
import json, sys
info = json.load(sys.stdin)
if info.get("frameworkVersion") != "3.50.1":
    raise SystemExit("Use Flutter 3.50.1 to build Luna Control.")
'
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64 --split-per-abi

apk="$PWD/build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk"
test -s "$apk"
sdk_dir=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}
if [[ -z "$sdk_dir" ]]; then
  sdk_dir=$(sed -n 's/^sdk.dir=//p' android/local.properties)
fi
"$sdk_dir/build-tools/36.0.0/apksigner" verify --verbose "$apk"
sha256sum "$apk"
