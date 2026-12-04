#!/bin/bash
#
# 在线安装脚本入口点
# 用法: curl -sSL https://s.e5n.cc/dotfiles | bash
#       curl -sSL https://s.e5n.cc/dotfiles | bash -s -- bash
#       curl -sSL https://s.e5n.cc/dotfiles | bash -s -- fish
#       curl -sSL https://s.e5n.cc/dotfiles | bash -s -- --fail2ban
#       curl -sSL https://s.e5n.cc/dotfiles | bash -s -- --ssh --ufw --fail2ban
#
# 此脚本从网络下载 setup.sh 并透传所有参数执行，安装模式自动为在线模式
#

TEMP_SETUP=$(mktemp)
trap "rm -f $TEMP_SETUP" EXIT

echo "▶ 正在下载配置脚本..."
if ! curl -fsSL --connect-timeout 5 -m 15 "https://raw.githubusercontent.com/eallion/dotfiles/refs/heads/main/setup.sh" -o "$TEMP_SETUP" 2>/dev/null; then
    curl -fsSL --connect-timeout 5 -m 15 "https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh" -o "$TEMP_SETUP" 2>/dev/null || true
fi

if [[ ! -s "$TEMP_SETUP" ]]; then
    echo "❌ 错误: 无法下载 setup.sh"
    exit 1
fi

bash "$TEMP_SETUP" "$@"
