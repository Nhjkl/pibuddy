#!/usr/bin/env bash
# @title 发版
# @desc 自动 patch +1:analyze/test/build → git commit → APK 到 server/dl → 验证 /api/version
# @group 发布
# @order 30
# @timeout 1800
# @param version=[] 版本号(留空 = patch +1)
# @param note=[ ] 发版备注
# @confirm 会提交 git、更新版本号并替换 server/dl 里的 APK,确认发版?
# @output server/dl/PiBuddy-v*.apk
# @then 发版完成,请把版本号和备注写进 PROJECT_MEMORY.md 的「近期已交付」
set -euo pipefail
cd "${PB_PROJECT}"
echo "## release.sh"
./release.sh "$@"
