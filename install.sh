#!/bin/bash
#
# 本地安装脚本入口点
# 注意：本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版
# 用法: ./install.sh              # 打开 dot 交互式管理菜单
#       ./install.sh --install    # 安装全局命令 dot (/usr/local/bin/dot)
#       ./install.sh --update     # 升级 dot 命令
#       ./install.sh --remove     # 卸载 dot 命令 (与 --uninstall 等效)
#       ./install.sh --purge      # 彻底卸载并清理 (也可配合 --remove/--uninstall)
#       ./install.sh --help
#

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

exec bash "$SCRIPT_DIR/setup.sh" "$@"
