#!/usr/bin/env bash
# @title 重启服务
# @desc systemctl --user restart pibuddy(中断进行中的 AI 会话;手机端几秒后自动重连)
# @group 服务
# @order 15
# @confirm 重启会中断进行中的 AI 会话与运行中的按钮，确定继续？
# @timeout 60
set -euo pipefail
# 重启动作必须脱离本服务进程树：按钮脚本本身是 pibuddy 的子进程,直接 restart 会把自己
# 连同运行记录一起杀掉;systemd-run 把重启+健康检查放进 user manager,与服务同生共死才安全
systemd-run --user --unit=pibuddy-restart bash -c '
  sleep 3
  systemctl --user restart pibuddy
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 2
    if curl -fsS -m 2 http://127.0.0.1:8788/api/health >/dev/null 2>&1; then
      echo "pibuddy 已重启并通过 /api/health"
      exit 0
    fi
  done
  echo "pibuddy 重启后 20s 内未通过 /api/health,请查 journalctl --user -u pibuddy -n 50"
  exit 1
'
echo "## 重启已排定"
echo "3 秒后重启 pibuddy;服务短暂离线后手机会自动重连,健康检查结果看 journalctl --user -u pibuddy-restart"
