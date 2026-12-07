#!/usr/bin/env bash
# @title 服务日志
# @desc pibuddy systemd 服务最近 80 行日志
# @group 开发
# @order 40
set -euo pipefail
journalctl --user -u pibuddy -n 80 --no-pager -o cat
