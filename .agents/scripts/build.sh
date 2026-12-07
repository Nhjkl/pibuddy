#!/usr/bin/env bash
# @title 构建
# @desc flutter build web + apk(仅 arm64,约 20MB),不提交不改版本
# @group 开发
# @order 20
# @timeout 1200
# @output app/build/app/outputs/flutter-apk/app-release.apk
# @output app/build/web/index.html
# @then 构建完成,请检查产物大小并总结这次改动
set -euo pipefail
cd "${PB_PROJECT}/app"
echo "## 构建 web"
flutter build web 2>&1 | tail -3
echo "## 构建 apk"
flutter build apk --release --target-platform android-arm64 2>&1 | tail -3
apk=build/app/outputs/flutter-apk/app-release.apk
echo "APK: $apk ($(du -h "$apk" | cut -f1))"
