#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo/apps/client"

engine=$(flutter --version --machine | python3 -c '
import json, sys
info = json.load(sys.stdin)
if info.get("frameworkVersion") != "3.50.1":
    raise SystemExit("Use Flutter 3.50.1 to build Luna Control.")
print(info["engineRevision"])
')

sdk_dir=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}
if [[ -z "$sdk_dir" && -f android/local.properties ]]; then
  sdk_dir=$(sed -n 's/^sdk.dir=//p' android/local.properties)
fi

if [[ ${1:-} == --check-host && $# == 1 ]]; then
  gradle_dir=${GRADLE_USER_HOME:-"$HOME/.gradle"}
  printf 'Gradle user home: %s\nGradle 9.5.0 transforms: %s\n' "$gradle_dir" "$gradle_dir/caches/9.5.0/transforms"
  if [[ -d "$gradle_dir/caches/9.5.0/transforms" ]]; then
    du -sh "$gradle_dir/caches/9.5.0/transforms"
  fi
  gradle_filesystem="$gradle_dir"
  while [[ ! -d "$gradle_filesystem" ]]; do
    gradle_filesystem=$(dirname "$gradle_filesystem")
  done
  df -h "$repo" "$gradle_filesystem" "${TMPDIR:-/tmp}"
  java=${JAVA_HOME:+$JAVA_HOME/bin/}java
  "$java" -version
  ready=0
  for relative in platforms/android-{35,36}/android.jar build-tools/36.0.0/{aapt2,apksigner} \
      cmake/3.22.1/bin/cmake ndk/28.2.13676358/source.properties; do
    if [[ -z "$sdk_dir" || ! -r "$sdk_dir/$relative" ]]; then
      printf 'Android SDK component missing: %s\n' "$relative" >&2
      ready=1
    fi
  done
  repository=https://storage.googleapis.com/download.flutter.io/io/flutter
  for artifact in flutter_embedding_debug arm64_v8a_debug; do
    coordinate="$artifact/1.0.0-$engine/$artifact-1.0.0-$engine.pom"
    if curl --fail --silent --show-error --max-time 20 --output /dev/null "$repository/$coordinate"; then
      printf 'Official Flutter Maven reachable: %s\n' "$artifact"
    else
      printf 'Cannot obtain official Flutter Maven artifact: %s\n' "$artifact" >&2
      ready=1
    fi
  done
  exit "$ready"
fi

if [[ $# != 0 ]]; then
  printf 'Usage: %s [--check-host]\n' "$0" >&2
  exit 2
fi

flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64 --split-per-abi

apk="$PWD/build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk"
test -s "$apk"
if [[ -z "$sdk_dir" && -f android/local.properties ]]; then
  sdk_dir=$(sed -n 's/^sdk.dir=//p' android/local.properties)
fi
"$sdk_dir/build-tools/36.0.0/apksigner" verify --verbose "$apk"
metadata=$("$sdk_dir/build-tools/36.0.0/aapt2" dump badging "$apk")
if [[ "$metadata" != *"package: name='app.lunacontrol.luna_control'"* ||
      $(sed -n '/^native-code:/{s/[[:space:]]*$//;p;}' <<< "$metadata") != "native-code: 'arm64-v8a'" ]]; then
  printf 'The APK package identifier or ARM64 ABI did not match.\n' >&2
  exit 1
fi
python3 - "$apk" <<'PY'
import hashlib
import sys

with open(sys.argv[1], "rb") as apk:
    print(f"{hashlib.file_digest(apk, 'sha256').hexdigest()}  {sys.argv[1]}")
PY
