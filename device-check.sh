#!/usr/bin/env bash
# 真机 UI 走查:装最新 APK → 启动 → 依次截 首页 / 键盘弹起 / 设置页 / 设置页底部,
# 并打印状态栏颜色与系统字体清单,截图落到 /tmp/shots/device/。
# 用法:手机开 USB 调试后接电脑,然后 ./device-check.sh [apk路径]
#   (无线调试:adb pair <ip>:<port> 后 adb connect <ip>:<port>,再跑本脚本)
set -euo pipefail
cd "$(dirname "$0")"
export ANDROID_HOME="${ANDROID_HOME:-/home/sean/.local/share/mise/installs/android-sdk/23.0}"
export PATH="$ANDROID_HOME/platform-tools:$PATH"

APK="${1:-$(ls -t server/dl/PiBuddy-v*.apk 2>/dev/null | head -1 || true)}"
[ -z "$APK" ] && APK=app/build/app/outputs/flutter-apk/app-release.apk
PKG=dev.sean.pibuddy_app
OUT=/tmp/shots/device
mkdir -p "$OUT"

echo "== 等待设备(最多 60s)=="
timeout 60 adb wait-for-device || { echo "没有检测到设备:请接 USB(开 USB 调试)或 adb connect 后重试"; exit 1; }
adb devices -l
echo "== 设备信息 =="
adb shell getprop ro.product.model | tr -d '\r'
adb shell getprop ro.build.version.release | tr -d '\r' | sed 's/^/Android /'
SIZE=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | head -1)
W=${SIZE%x*}; H=${SIZE#*x}
DPI=$(adb shell wm density | grep -oE '[0-9]+' | head -1)
S=$((DPI*1000/160))   # dp→px 的千分比,下面用 (dp*S/1000) 换算
echo "屏幕 ${W}x${H} @${DPI}dpi"

echo "== 系统字体(CJK/Roboto 相关)=="
adb shell ls /system/fonts | tr -d '\r' | grep -iE 'noto.*cjk|notosans-|roboto|miui|emoji' | head -12 || true

echo "== 安装 $APK =="
adb install -r "$APK" | tail -1
adb shell am force-stop $PKG
adb shell am start -n $PKG/.MainActivity >/dev/null
sleep 4
shot() { adb exec-out screencap -p > "$OUT/$1.png"; echo "  → $OUT/$1.png"; }
tap() { adb shell input tap "$1" "$2"; }
px() { echo $(($1*S/1000)); }   # px <dp>
shot 01-home

echo "== 键盘弹起态(点输入框:距底约 120dp)=="
tap $(px 195) $((H - $(px 120)))
sleep 2
shot 02-keyboard
adb shell dumpsys input_method | tr -d '\r' | grep -E 'mInputShown|isInputViewShown' | head -2 || true
adb shell input keyevent 4   # 收起键盘
sleep 1

echo "== 设置页(右上角齿轮:距顶约 52dp,距右约 24dp)=="
tap $((W - $(px 24))) $(px 52)
sleep 2
shot 03-settings
adb shell input swipe $(px 195) $((H*75/100)) $(px 195) $((H*25/100)) 400
sleep 1
shot 04-settings-bottom
adb shell input keyevent 4
sleep 1

echo "== 状态栏/导航栏颜色(窗口属性)=="
adb shell dumpsys window windows | tr -d '\r' | grep -E 'statusBarColor|navigationBarColor' | sort | uniq -c | head -6 || true

echo "== 完成:截图在 $OUT,用 read 工具逐张查看 =="
