#!/bin/bash
#
# 本地安装脚本入口点
# 注意：本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版
# 用法: ./install.sh              # 打开 dot 交互式管理菜单
#       ./install.sh --install    # 安装全局命令 dot (/usr/local/bin/dot)
#       ./install.sh [bash|fish]  # 执行对应 Shell 完整初始化流程
#       ./install.sh [模块参数...] [选项...]
#       ./install.sh --help
#

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

exec bash "$SCRIPT_DIR/setup.sh" --local "$@"
