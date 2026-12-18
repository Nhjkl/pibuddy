#!/usr/bin/env bash
# PiBuddy 发版脚本:版本号→检查→测试→构建→发布 APK→提交→验证
# 用法: ./release.sh <X.Y.Z> ["备注"]   (无参数时自动 patch +1)
set -euo pipefail
cd "$(dirname "$0")"
ROOT=$PWD
export PATH=/home/sean/.local/share/mise/installs/flutter/3.50.1/bin:$PATH
# Android SDK/JDK 不在默认 PATH 里(裸 shell 跑脚本时 gradle 找不到),显式指到 mise 安装位
export ANDROID_HOME=/home/sean/.local/share/mise/installs/android-sdk/23.0
export JAVA_HOME=/home/sean/.local/share/mise/installs/java/21
export PATH=$JAVA_HOME/bin:$PATH
# 服务 token 的唯一运行时来源是 systemd 用户单元 pibuddy 的环境;这里取同一份(也可用 PIBUDDY_TOKEN 覆盖),不在脚本里存副本
TOKEN="${PIBUDDY_TOKEN:-$(systemctl --user show pibuddy -p Environment --value 2>/dev/null | tr ' ' '\n' | sed -n 's/^PIBUDDY_TOKEN=//p')}"
[ -n "$TOKEN" ] || { echo "拿不到服务 token:设 PIBUDDY_TOKEN,或确认 systemd 用户单元 pibuddy 在" >&2; exit 1; }

# ---- 版本号 ----
CUR=$(grep -m1 '^version:' app/pubspec.yaml | awk '{print $2}' | cut -d+ -f1)
N=$(( $(grep -m1 '^version:' app/pubspec.yaml | awk '{print $2}' | cut -d+ -f2) + 1 ))
NEW="${1:-}"
[ -z "$NEW" ] && NEW="$(echo "$CUR" | awk -F. '{$3++; printf "%d.%d.%d", $1,$2,$3}')"
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "版本号格式错: $NEW"; exit 1; }
NEWER=$(python3 -c "from packaging.version import Version; print(1 if Version('$NEW')>Version('$CUR') else 0)" 2>/dev/null \
  || awk -v a="$NEW" -v b="$CUR" 'BEGIN{split(a,x,".");split(b,y,".");for(i=1;i<=3;i++){if(x[i]+0>y[i]+0){print 1;exit};if(x[i]+0<y[i]+0){print 0;exit}}print 0}')
[ "$NEWER" = "1" ] || { echo "$NEW 不比当前 $CUR 新"; exit 1; }
echo "== 发版 $CUR -> $NEW (+$N) =="

# ---- 第一阶段:质量门(不动版本号,失败即停,不污染工作树) ----
# PIBUDDY_SKIP_CHECKS=1 供 .agents/scripts/release.sh 包装器复用:质量门它自己跑过一遍
if [ "${PIBUDDY_SKIP_CHECKS:-0}" != "1" ]; then
cd app
dart format --output=none --set-exit-if-changed lib test || { echo "格式未过:先跑 dart format lib test"; exit 1; }
flutter analyze --no-fatal-infos --fatal-warnings || { echo "analyze 有 error/warning(info 只剩 material_ui 弃用提示)"; exit 1; }
flutter test 2>&1 | tail -60 || { echo "测试未全过"; exit 1; } # pipefail 保非零穿透,不 grep 措辞
cd ..
fi

# 先改版本号再构建:PackageInfo 在运行时读构建产物元数据,后改会打进旧版本。
# 改之前留一份副本,失败时从副本还原。不能用 git checkout——发版前还没提交的 pubspec 改动(依赖/资源)会被一并冲掉
PUBSPEC_BAK=$(mktemp)
cp app/pubspec.yaml "$PUBSPEC_BAK"
sed -i "s/^version: .*/version: $NEW+$N/" app/pubspec.yaml
# 改完版本号后任何一步失败(构建挂/测试机没 SDK)都把 pubspec 还回去:否则工作树留着半截发版,
# 下次 release 会算出「不比当前新」或 bump 后无变更可提交;路径全用绝对值,trap 触发时 cwd 可能已在 app/
trap 'rc=$?; if [ $rc -ne 0 ]; then cp "$PUBSPEC_BAK" "$ROOT/app/pubspec.yaml"; fi; rm -f "$PUBSPEC_BAK"; exit $rc' EXIT

# ---- 第二阶段:构建(只打 arm64:现代手机全是 64 位,三架构 fat 包 52MB → 单 arm64 20MB → so 压缩后约 9.5MB,
#      开关在 app/android/app/build.gradle.kts;需要跑 x86_64 模拟器或装到 32 位老机器时,临时改成
#      --target-platform android-arm64,android-arm,android-x64,并同步放宽同文件里的 abiFilters) ----
cd app
flutter build web 2>&1 | tail -1
flutter build apk --release --target-platform android-arm64 2>&1 | tail -1
cd ..

# ---- 发布 + 提交 ----
git add -A
if [ -n "$(git status --porcelain)" ]; then
  git commit -q -m "release: v$NEW${2:+ — $2}" || { echo "git commit 失败,不发布"; exit 1; }
else
  echo "版本号 $NEW 已在仓库里(上次发版提交过),直接发布"
fi
trap 'rm -f "$PUBSPEC_BAK"' EXIT # 已提交,之后验证失败也不回滚版本号,只清副本
cp app/build/app/outputs/flutter-apk/app-release.apk "server/dl/PiBuddy-v$NEW.apk"

# ---- 验证 ----
sleep 1
V=$(curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8788/api/version)
echo "$V" | grep -q "\"latest\":\"$NEW\"" || { echo "版本接口异常: $V"; exit 1; }
echo "== 完成 =="; git log --oneline -1; echo "$V"
echo "APK: server/dl/PiBuddy-v$NEW.apk ($(du -h "server/dl/PiBuddy-v$NEW.apk" | cut -f1))"
