---
title: 发布 App+服务端
desc: 先跑 release.sh 发 App,成功后排定延时重启 pibuddy 服务,让服务端改动生效
group: 发布
order: 35
---
先发布 App,然后服务端延时发布:

1. 在仓库根目录跑 `./release.sh`(自动 patch +1,含质量门/构建/提交/APK 到 server/dl,约 3 分钟,bash 超时给 900 秒)。失败就停下报原因,不要重启服务。
2. 发版成功后排定延时重启,让服务端改动生效。不要直接 `restart`(会把我这轮回复连同会话一起杀掉),用:
   `systemd-run --user --on-active=8s --unit=pibuddy-delayed-restart systemctl --user restart pibuddy`
   排定后立刻用几句话收尾(版本号、commit、APK 路径、几秒后重启),不要再调用工具。
