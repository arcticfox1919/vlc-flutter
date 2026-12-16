#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter pub get
dart run tool/generate_schema.dart
(
  cd example
  flutter build apk --config-only
  cd android
  ./gradlew :vlc_flutter:compileReleaseKotlin
)
dart run pigeon --input pigeons/api.dart
dart run ffigen --config tool/ffigen/vlc_bridge.yaml
dart format lib test pigeons tool example/lib example/integration_test
