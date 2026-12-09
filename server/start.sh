#!/usr/bin/env bash
# PiBuddy server launcher(手动起;常驻用 systemd 用户单元 pibuddy)。
# token 与端口沿用 systemd 单元里的配置,可用环境变量覆盖;token 为空则随机生成并打印(客户端连不上,仅本机调试用)。
cd "$(dirname "$0")"
unit_env() { systemctl --user show pibuddy -p Environment --value 2>/dev/null | tr ' ' '\n' | sed -n "s/^$1=//p"; }
export PIBUDDY_TOKEN="${PIBUDDY_TOKEN:-$(unit_env PIBUDDY_TOKEN)}"
export PIBUDDY_PORT="${PIBUDDY_PORT:-$(unit_env PIBUDDY_PORT):-8788}"
exec node index.mjs
