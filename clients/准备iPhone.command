#!/bin/bash
set -o pipefail
cd "$(dirname "$0")" || exit 1
mkdir -p "$HOME/Library/Logs/Jingshi"
log="$HOME/Library/Logs/Jingshi/iphone-$(date +%Y%m%d-%H%M%S).log"
/bin/bash tool/apple.sh iphone 2>&1 | tee "$log"
status=$?
echo "日志已保存在 $log"
if [ "$status" -ne 0 ]; then echo "构建未完成。可将最后的错误和设备版本发给开发者，注意先隐去个人路径。"; fi
if [ -t 0 ]; then read -r -p "按回车退出 " _; fi
exit "$status"
