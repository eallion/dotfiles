#!/bin/bash
#
# 本地安装脚本入口点
# 注意：本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版
# 用法: ./install.sh [bash|fish] [模块参数...] [选项...]
#       ./install.sh --help
#       ./install.sh --rollback
#       ./install.sh --clean-backup
#

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

exec bash "$SCRIPT_DIR/setup.sh" --local "$@"
