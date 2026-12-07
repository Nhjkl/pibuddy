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
# 服务里的登录 shell 不加载交互 rc,mise 管的 flutter/node 不在 PATH:用 shims 自举(没有 mise 的机器静默跳过)
command -v mise >/dev/null 2>&1 && eval "$(mise activate bash --shims)"
# gradle 要 Android SDK / JDK:跟着 mise 的版本走,不写死安装路径
cd "${PB_PROJECT}/app"
export ANDROID_HOME="$(mise where android-sdk 2>/dev/null || echo "${ANDROID_HOME:-}")"
export JAVA_HOME="$(mise where java 2>/dev/null || echo "${JAVA_HOME:-}")"
[ -n "$JAVA_HOME" ] && export PATH="$JAVA_HOME/bin:$PATH" || true
echo "## 构建 web"
flutter build web 2>&1 | tail -3
echo "## 构建 apk"
flutter build apk --release --target-platform android-arm64 2>&1 | tail -3
apk=build/app/outputs/flutter-apk/app-release.apk
echo "APK: $apk ($(du -h "$apk" | cut -f1))"
