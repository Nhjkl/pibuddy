#!/usr/bin/env bash
# @title 发版
# @desc 自动 patch +1:analyze/test/build → git commit → APK 到 server/dl → 验证 /api/version
# @group 发布
# @order 30
# @timeout 1800
# @param version=[] 版本号(留空 = patch +1)
# @param note=[] 发版备注
# @confirm 会提交 git、更新版本号并替换 server/dl 里的 APK,确认发版?
# @output server/dl/PiBuddy-v*.apk
# @then 发版完成,请把版本号和备注写进 PROJECT_MEMORY.md 的「近期已交付」
set -euo pipefail
# 与内层 release.sh 同款环境:裸 shell 直跑包装器时 flutter/gradle 才找得到(review #3)
export PATH=/home/sean/.local/share/mise/installs/flutter/3.50.1/bin:$PATH
export ANDROID_HOME=/home/sean/.local/share/mise/installs/android-sdk/23.0
export JAVA_HOME=/home/sean/.local/share/mise/installs/java/21
export PATH=$JAVA_HOME/bin:$PATH
# 质量门必须在 app/ 里跑:仓库根没有 pubspec.yaml,flutter test 直接挂(review #1)
cd "${PB_PROJECT}/app"
echo "## 质量门(analyze + test)"
flutter analyze --fatal-warnings --no-fatal-infos 2>&1 | tail -5 || { echo "analyze 有 error/warning"; exit 1; }
# pipefail 让 flutter test 的非零穿透,不 grep 措辞(footer 措辞一变就误杀,review #4);tail 兜住输出不刷屏
flutter test 2>&1 | tail -20 || { echo "测试未全过"; exit 1; }
cd "${PB_PROJECT}"
echo "## 构建 + 发布"
# 质量门上面已过,让 release.sh 跳过内部重复检查(它只认这个旁路开关,其余流程不变)
PIBUDDY_SKIP_CHECKS=1 ./release.sh "$@"
