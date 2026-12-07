#!/usr/bin/env bash
# @title 检查
# @desc flutter analyze + flutter test + 服务端 node --test,约 1~2 分钟
# @group 开发
# @order 10
# @timeout 900
set -euo pipefail
cd "${PB_PROJECT}/app"
echo "## analyze"
flutter analyze --no-fatal-warnings --no-fatal-infos 2>&1 | tail -1
echo "## flutter test"
flutter test 2>&1 | tail -3
echo "## server test"
cd "${PB_PROJECT}/server"
node --test test/*.test.mjs 2>&1 | tail -8
echo "检查通过"
