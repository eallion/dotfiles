#!/bin/bash
#
# 自适应 Shell 环境配置脚本与 dot 管理菜单，支持 bash 和 fish，支持全流程及按模块参数单独执行
# 注意：本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版
#
set -e

if [[ ":$PATH:" != *":/usr/sbin:"* ]]; then
    export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
fi

DOT_BIN_PATH="/usr/local/bin/dot"
DOTFILES_STATE_DIR="$HOME/.config/dotfiles"
DOTFILES_REPO_FILE="$DOTFILES_STATE_DIR/repo"
DOTFILES_DEFAULT_CLONE_DIR="$HOME/.local/share/dotfiles"
GH_MAIN_RAW="https://raw.githubusercontent.com/eallion/dotfiles/main"
CNB_MAIN_RAW="https://cnb.cool/eallion/dotfiles/-/git/raw/main"
GH_REPO_URL="https://github.com/eallion/dotfiles.git"
CNB_REPO_URL="https://cnb.cool/eallion/dotfiles.git"

TEMP_FILES=()
cleanup_temp() {
    for f in "${TEMP_FILES[@]}"; do
        rm -rf "$f" 2>/dev/null || true
    done
}
trap cleanup_temp EXIT

# 服务待重启标记（保证所有配置过程中不主动重启服务，推迟至脚本末尾或退出菜单时提示）
DOCKER_NEEDS_RESTART=false
SSH_NEEDS_RESTART=false
SSH_RESTART_PORT=""
UFW_NEEDS_RELOAD=false
FAIL2BAN_NEEDS_RESTART=false
APT_UPDATED=false
GH_PROXY_CONFIGURED=false
SOURCE_PROMPTED=false
SUDO_VERIFIED=false
ADD_DOCKER_GRP="N"
SHELL_RELOAD_HINT=false
SUDO=""
CURRENT_USER=""
TARGET_USER=""

# 包名 -> 命令名映射
declare -A PKG_CMD_MAP=(
    [trash-cli]="trash"
    [ripgrep]="rg"
    [fd-find]="fd"
    [bat]="batcat"
    [gnupg]="gpg"
    [fontconfig]="fc-cache"
    [ncurses-bin]="tput"
)

is_installed() {
    local pkg="$1"
    local cmd="${PKG_CMD_MAP[$pkg]:-$pkg}"

    command -v "$cmd" &>/dev/null || dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"
}

ensure_apt_updated() {
    if [[ "$APT_UPDATED" == false ]]; then
        ensure_sudo_ready || return 1
        echo "▶ 正在更新包管理器索引..."
        $SUDO apt-get update -y
        APT_UPDATED=true
    fi
}

ensure_cmd() {
    local cmd="$1"
    local pkg="${2:-$1}"
    if command -v "$cmd" &>/dev/null; then
        return 0
    fi
    ensure_sudo_ready || return 1
    echo "▶ 检测到系统缺少 $cmd，正在通过 apt 安装 ($pkg)..."
    ensure_apt_updated
    if [[ "$pkg" == "curl" || "$pkg" == "git" ]]; then
        $SUDO apt-get install -y "$pkg" ca-certificates
    else
        $SUDO apt-get install -y "$pkg"
    fi
}

ensure_ca_certificates() {
    if [[ ! -d /etc/ssl/certs ]] || ! ls /etc/ssl/certs/*.pem /etc/ssl/certs/*.crt &>/dev/null 2>&1; then
        ensure_sudo_ready || return 1
        ensure_apt_updated
        $SUDO apt-get install -y ca-certificates
    fi
}

detect_existing_ssh_port() {
    local detected=""
    if [[ -f /etc/systemd/system/ssh.socket.d/listen.conf ]]; then
        detected=$(grep -E '^ListenStream=[0-9]+' /etc/systemd/system/ssh.socket.d/listen.conf 2>/dev/null | tail -n1 | cut -d= -f2 || true)
    fi
    if [[ -z "$detected" ]] && command -v sshd &>/dev/null; then
        detected=$($SUDO sshd -T 2>/dev/null | awk '/^port / {print $2; exit}' || true)
    fi
    if [[ -z "$detected" ]]; then
        detected=$($SUDO grep -ihE '^[[:space:]]*Port[[:space:]]+[0-9]+' /etc/ssh/sshd_config.d/*.conf /etc/ssh/sshd_config 2>/dev/null | head -n1 | awk '{print $2}' || true)
    fi
    if [[ "$detected" =~ ^[0-9]+$ ]]; then
        echo "$detected"
    fi
}

print_help() {
    cat <<'EOF'
用法: dot [Shell] [模块参数...] [选项...]
      setup.sh [Shell] [模块参数...] [选项...]
      ./install.sh [Shell] [模块参数...] [选项...]

无模块参数直接运行（如输入 dot）将进入交互式管理菜单；
传入 bash / fish / --all 将执行新机器完整初始化全流程；
传入一个或多个模块参数时，直接执行指定配置片段（支持自由组合）。

Shell 目标:
  bash               指定目标 Shell 为 bash（单独使用时跑完整流程）
  fish               指定目标 Shell 为 fish（单独使用时跑完整流程）

dot 命令自管理与维护:
  --install          安装/修复全局命令 dot 至 /usr/local/bin/dot
  --update           从最新源升级 /usr/local/bin/dot（支持 --local 本地更新）
  --remove, --uninstall
                     卸载 /usr/local/bin/dot（保留所有个人 dotfiles 配置）
  -h, --help         显示本帮助信息并退出
  -r, --rollback     从最新备份恢复配置文件
  -c, --clean-backup 清除历史配置备份
  --all              显式运行完整初始化配置流程
  --menu             强制进入交互式管理菜单
  --gh-proxy <URL>   指定 GitHub 加速前缀（传入 none 表示直连并跳过询问）
  --raw-base <URL>   指定在线安装源（支持 URL、github、cnb）
  --local, local     强制使用本地仓库模式

独立功能模块参数（可单个使用，也可组合使用）:
  --user, --sudo     仅检查/创建/切换用户及 sudo 免密权限配置
  --backup           仅备份当前已有配置文件
  --apt, --tools     统一 APT 软件包安装（基础工具 + CLI 工具 + Fish）
  --basic-tools      仅安装基础工具 (curl, wget, git, ca-certificates, jq, neovim, ncurses-term)
  --cli-tools        仅安装目标 Shell 对应的现代 CLI 工具
  --starship         仅安装/更新 Starship 并配置主题 Preset
  --fonts            安装编程字体（默认 JetBrains Maple Mono，含 JetBrains Mono/OpenMono 等，支持 Nerd 可选）
  --bash             仅运行 Bash 配置段 (Oh My Bash + CLI 工具 + Bash 配置文件)
  --fish             仅运行 Fish 配置段 (安装 Fish + CLI 工具 + Fish 配置 + Fisher)
  --bash-config      仅安装 Bash 配置文件 (.bashrc, .aliases, .login_info.sh)
  --fish-config      仅安装 Fish 配置文件 (config.fish, aliases.fish, fish_plugins, .login_info.sh)
  --shell-config     仅安装当前/指定目标 Shell 的配置文件
  --bash-aliases     仅更新 Bash Aliases (~/.aliases)
  --fish-aliases     仅更新 Fish Aliases (~/.config/fish/functions/aliases.fish)
  --aliases          仅更新目标 Shell 对应的 Aliases
  --omb, --oh-my-bash 仅安装 Oh My Bash 与其 Starship 插件
  --fisher           仅安装 Fisher 与 Fish 插件
  --mise             仅安装与配置 Mise（及可选 Node.js / pnpm）
  --deb-get          仅安装与配置 deb-get（含 eallion 软件源选项）
  --apt-modernize, --apt-sources
                     仅执行 APT 软件源 DEB822 (.sources) 转换与 i386 架构修复
  --git              仅安装并交互配置 .gitconfig
  --ghostty          仅安装 Ghostty 配置文件
  --docker           仅安装 Docker（可选官方/清华/阿里/腾讯源）、用户组与 daemon.json
  --ssh              仅配置 SSH 服务（端口、登录安全策略与公钥）
  --ufw              仅安装与配置 UFW 防火墙
  --ufw-docker       仅安装与配置 ufw-docker 规则
  --fail2ban         仅安装与配置 Fail2ban (SSH 暴力破解防护)

示例:
  dot
  dot --install
  dot --update
  dot --bash-aliases
  dot --fish-aliases
  dot --ssh --ufw --fail2ban
  dot --docker --ufw-docker
  curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --install
  curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- --fail2ban
EOF
}

###
# 回滚与清理备份功能
###
run_rollback() {
    local backup_dir="$HOME/.config/dotfiles"
    if [[ ! -d "$backup_dir" ]]; then
        echo "❌ 未找到备份目录: $backup_dir"
        echo "没有可回滚的配置。"
        return 1
    fi

    local backups_list
    backups_list=$(find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r | head -10)
    if [[ -z "$backups_list" ]]; then
        echo "❌ 未找到任何时间戳备份目录。"
        return 1
    fi

    echo "=== 配置回滚 ==="
    echo "可用备份:"
    echo "$backups_list"
    echo ""

    local latest_backup
    latest_backup=$(echo "$backups_list" | head -n1)

    printf "使用最新备份 '%s' 进行回滚? (y/N) " "$latest_backup"
    local confirm_rollback="N"
    if read confirm_rollback < /dev/tty; then :; else confirm_rollback="N"; echo ""; fi

    if [[ "$confirm_rollback" =~ ^[Yy]$ ]]; then
        local backup_path="$backup_dir/$latest_backup"
        echo "▶ 正在回滚配置..."

        while IFS= read -r file; do
            local rel_path="${file#$backup_path/}"
            local dest="$HOME/$rel_path"
            mkdir -p "$(dirname "$dest")"
            cp -f "$file" "$dest"
            echo "✔ 已恢复 ~/$rel_path"
        done < <(find "$backup_path" -type f)

        echo ""
        echo "✅ 回滚完成！请重启终端或运行 source 命令应用更改。"
    else
        echo "⏭ 回滚已取消。"
    fi
    return 0
}

run_clean_backup() {
    local backup_dir="$HOME/.config/dotfiles"
    if [[ ! -d "$backup_dir" ]]; then
        echo "❌ 未找到备份目录: $backup_dir"
        echo "没有需要清除的备份。"
        return 0
    fi

    local backups_list
    backups_list=$(find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r)
    local backup_count=0
    if [[ -n "$backups_list" ]]; then
        backup_count=$(echo "$backups_list" | wc -l)
    fi

    if [[ "$backup_count" -eq 0 ]]; then
        echo "ℹ 没有需要清除的历史配置备份。"
        return 0
    fi

    echo "=== 清除备份 ==="
    echo "备份目录: $backup_dir"
    echo "备份数量: $backup_count"
    echo ""
    echo "$backups_list" | head -10
    echo ""

    printf "确定要清除所有历史配置备份吗? (y/N) "
    local confirm_clean="N"
    if read confirm_clean < /dev/tty; then :; else confirm_clean="N"; echo ""; fi

    if [[ "$confirm_clean" =~ ^[Yy]$ ]]; then
        while IFS= read -r bdir; do
            rm -rf "$backup_dir/$bdir"
        done <<< "$backups_list"
        echo "✔ 所有历史配置备份已清除。"
    else
        echo "⏭ 清除已取消。"
    fi
    return 0
}

###
# 参数解析
###
RAW_ARGS=("$@")
ACTION_MODE=""
FORCE_LOCAL=false
FORCE_MENU=false
RAW_BASE_ARG=""
ARG_SHELL=""
RUN_FULL=false
RUN_MENU=false

declare -A MOD_SELECTED=()
add_module() {
    MOD_SELECTED["$1"]=1
}
has_module() {
    [[ -n "${MOD_SELECTED[$1]:-}" ]]
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        local arg="$1"
        shift
        case "$arg" in
            -h|--help)
                print_help
                exit 0
                ;;
            --install)
                ACTION_MODE="install-dot"
                ;;
            --update)
                ACTION_MODE="update-dot"
                ;;
            --remove|--uninstall)
                ACTION_MODE="remove-dot"
                ;;
            -r|--rollback)
                ACTION_MODE="rollback"
                ;;
            -c|--clean-backup)
                ACTION_MODE="clean-backup"
                ;;
            --local|local)
                FORCE_LOCAL=true
                ;;
            --menu)
                FORCE_MENU=true
                ;;
            --all)
                RUN_FULL=true
                ;;
            bash|fish)
                ARG_SHELL="$arg"
                ;;
            github|cnb|cnb.cool|https://*|http://*)
                RAW_BASE_ARG="$arg"
                ;;
            --raw-base)
                if [[ $# -eq 0 ]]; then
                    echo "❌ 错误: --raw-base 缺少参数值" >&2
                    exit 1
                fi
                RAW_BASE_ARG="$1"
                shift
                ;;
            --raw-base=*)
                RAW_BASE_ARG="${arg#*=}"
                ;;
            --gh-proxy)
                if [[ $# -eq 0 ]]; then
                    echo "❌ 错误: --gh-proxy 缺少参数值" >&2
                    exit 1
                fi
                if [[ "$1" == "none" || -z "$1" ]]; then
                    GH_PROXY=""
                    GH_PROXY_CONFIGURED=true
                else
                    DOTFILES_GH_PROXY="$1"
                fi
                shift
                ;;
            --gh-proxy=*)
                local proxy_val="${arg#*=}"
                if [[ "$proxy_val" == "none" || -z "$proxy_val" ]]; then
                    GH_PROXY=""
                    GH_PROXY_CONFIGURED=true
                else
                    DOTFILES_GH_PROXY="$proxy_val"
                fi
                ;;
            --user|--sudo)
                add_module "user"
                ;;
            --backup)
                add_module "backup"
                ;;
            --apt|--tools)
                add_module "apt"
                ;;
            --basic-tools)
                add_module "basic-tools"
                ;;
            --cli-tools)
                add_module "cli-tools"
                ;;
            --starship)
                add_module "starship"
                ;;
            --fonts)
                add_module "fonts"
                ;;
            --bash)
                ARG_SHELL="bash"
                add_module "bash-section"
                ;;
            --fish)
                ARG_SHELL="fish"
                add_module "fish-section"
                ;;
            --bash-config)
                ARG_SHELL="${ARG_SHELL:-bash}"
                add_module "bash-config"
                ;;
            --fish-config)
                ARG_SHELL="${ARG_SHELL:-fish}"
                add_module "fish-config"
                ;;
            --shell-config)
                add_module "shell-config"
                ;;
            --bash-aliases)
                ARG_SHELL="${ARG_SHELL:-bash}"
                add_module "bash-aliases"
                ;;
            --fish-aliases)
                ARG_SHELL="${ARG_SHELL:-fish}"
                add_module "fish-aliases"
                ;;
            --aliases)
                add_module "aliases"
                ;;
            --omb|--oh-my-bash)
                add_module "omb"
                ;;
            --fisher)
                add_module "fisher"
                ;;
            --mise)
                add_module "mise"
                ;;
            --deb-get)
                add_module "deb-get"
                ;;
            --apt-modernize|--apt-sources)
                add_module "apt-modernize"
                ;;
            --git)
                add_module "git"
                ;;
            --ghostty)
                add_module "ghostty"
                ;;
            --docker)
                add_module "docker"
                ;;
            --ssh)
                add_module "ssh"
                ;;
            --ufw)
                add_module "ufw"
                ;;
            --ufw-docker)
                add_module "ufw-docker"
                ;;
            --fail2ban)
                add_module "fail2ban"
                ;;
            "")
                ;;
            *)
                echo "❌ 错误: 未知参数 '$arg'" >&2
                echo "运行 '$0 --help' 查看支持的所有参数。" >&2
                exit 1
                ;;
        esac
    done

    if [[ "$ACTION_MODE" == "rollback" ]]; then
        run_rollback
        exit $?
    elif [[ "$ACTION_MODE" == "clean-backup" ]]; then
        run_clean_backup
        exit $?
    fi

    if [[ -n "$ACTION_MODE" ]]; then
        return 0
    fi

    if [[ "$FORCE_MENU" == true ]]; then
        RUN_MENU=true
    elif [[ "$RUN_FULL" == true ]]; then
        RUN_MENU=false
    elif [[ ${#MOD_SELECTED[@]} -eq 0 ]]; then
        if [[ -n "$ARG_SHELL" ]]; then
            RUN_FULL=true
        else
            RUN_MENU=true
        fi
    fi
}
parse_args "$@"

###
# 检测安装模式：本地或在线，并按需判定在线源基地址
###
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" 2>/dev/null && pwd )"
INSTALL_MODE="online"
DOTFILES_DIR=""
ONLINE_RAW_BASE_URL=""

is_valid_repo_dir() {
    local d="$1"
    [[ -n "$d" && -f "$d/setup.sh" && -f "$d/.aliases" && -d "$d/.config" ]]
}

if is_valid_repo_dir "$SCRIPT_DIR"; then
    INSTALL_MODE="local"
    DOTFILES_DIR="$SCRIPT_DIR"
elif [[ "$FORCE_LOCAL" == true ]] && is_valid_repo_dir "$PWD"; then
    INSTALL_MODE="local"
    DOTFILES_DIR="$PWD"
elif [[ "$FORCE_LOCAL" == true ]] && [[ -f "$DOTFILES_REPO_FILE" ]]; then
    local_saved_repo=$(cat "$DOTFILES_REPO_FILE" 2>/dev/null || true)
    if is_valid_repo_dir "$local_saved_repo"; then
        INSTALL_MODE="local"
        DOTFILES_DIR="$local_saved_repo"
    fi
fi

if [[ "$INSTALL_MODE" == "local" && "$RUN_FULL" == true ]]; then
    echo "✔ 检测到本地仓库: $DOTFILES_DIR，使用本地安装模式。"
fi

detect_raw_candidate() {
    # 1. 优先检查环境变量
    if [[ -n "$DOTFILES_RAW_BASE" ]]; then
        echo "${DOTFILES_RAW_BASE%/}"
        return 0
    fi

    # 2. 检查命令行显式传递的 URL 参数或镜像关键字
    if [[ -n "$RAW_BASE_ARG" ]]; then
        if [[ "$RAW_BASE_ARG" =~ ^https?:// ]]; then
            local stripped="${RAW_BASE_ARG%/setup.sh*}"
            echo "${stripped%/}"
            return 0
        elif [[ "$RAW_BASE_ARG" == "github" ]]; then
            echo "$GH_MAIN_RAW"
            return 0
        elif [[ "$RAW_BASE_ARG" == "cnb" || "$RAW_BASE_ARG" == "cnb.cool" ]]; then
            echo "$CNB_MAIN_RAW"
            return 0
        fi
    fi

    # 3. 尝试从管道命令探测入口 (Linux /proc 探测兄弟进程 curl/wget)
    if [[ -n "$PPID" && -d "/proc/$PPID" ]] && command -v pgrep &>/dev/null; then
        for pid in $(pgrep -P "$PPID" 2>/dev/null || true); do
            if [[ -r "/proc/$pid/cmdline" ]]; then
                local cmdline
                cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)
                if [[ "$cmdline" =~ (https?://[^ ]+setup\.sh[^ ]*) ]]; then
                    local full_url="${BASH_REMATCH[1]}"
                    local base_url="${full_url%/setup.sh*}"
                    echo "${base_url%/}"
                    return 0
                elif [[ "$cmdline" =~ (https?://[^ ]+dotfiles[^ ]*) ]]; then
                    local full_url="${BASH_REMATCH[1]}"
                    local base_url="${full_url%/setup.sh*}"
                    echo "${base_url%/}"
                    return 0
                fi
            fi
        done
    fi

    echo "$GH_MAIN_RAW"
}

resolve_raw_base_url() {
    if [[ -n "$ONLINE_RAW_BASE_URL" ]]; then
        return 0
    fi
    ensure_cmd curl || return 1
    ensure_ca_certificates || true

    local candidate
    candidate=$(detect_raw_candidate)

    echo "▶ 正在检测安装源连通性: $candidate" >&2
    if curl -fsSL --connect-timeout 2 -m 3 "${candidate}/.aliases" >/dev/null 2>&1; then
        echo "✔ 安装源连通性测试通过。" >&2
        ONLINE_RAW_BASE_URL="$candidate"
        return 0
    fi

    echo "------------------------------" >&2
    echo "⚠ 检测到当前安装源无法连通: $candidate" >&2
    echo "▶ 请选择要使用的在线安装源：" >&2
    echo "   1) cnb.cool (腾讯云 CNB 国内镜像，推荐)" >&2
    echo "   2) 保持原样继续尝试 ($candidate)" >&2
    echo "   3) 自定义 Raw 基础链接" >&2
    printf "请输入序号 (1-3，默认 1): " >&2

    local choice="1"
    if read choice < /dev/tty; then :; else choice="1"; echo "" >&2; fi
    [[ -z "$choice" ]] && choice="1"

    case "$choice" in
        1)
            ONLINE_RAW_BASE_URL="$CNB_MAIN_RAW"
            ;;
        2)
            ONLINE_RAW_BASE_URL="$candidate"
            ;;
        3)
            printf "请输入自定义 Raw 基础链接 (例如 %s): " "$CNB_MAIN_RAW" >&2
            local custom_url=""
            read custom_url < /dev/tty
            custom_url="${custom_url%/}"
            if [[ -n "$custom_url" ]]; then
                ONLINE_RAW_BASE_URL="$custom_url"
            else
                echo "⚠ 输入为空，保持原样。" >&2
                ONLINE_RAW_BASE_URL="$candidate"
            fi
            ;;
        *)
            echo "⚠ 无效输入，默认使用 CNB 国内镜像。" >&2
            ONLINE_RAW_BASE_URL="$CNB_MAIN_RAW"
            ;;
    esac
}

ensure_online_raw_base() {
    if [[ "$INSTALL_MODE" == "online" && -z "$ONLINE_RAW_BASE_URL" ]]; then
        resolve_raw_base_url
        echo "▶ 在线安装源: $ONLINE_RAW_BASE_URL"
    fi
}

select_source_mode() {
    if [[ "$SOURCE_PROMPTED" == true ]]; then
        return 0
    fi
    SOURCE_PROMPTED=true

    if [[ "$INSTALL_MODE" == "local" ]]; then
        return 0
    fi

    if [[ -f "$DOTFILES_REPO_FILE" ]]; then
        local remembered_repo
        remembered_repo=$(cat "$DOTFILES_REPO_FILE" 2>/dev/null || true)
        if is_valid_repo_dir "$remembered_repo"; then
            echo "------------------------------"
            echo "ℹ 检测到已本地 clone 的 dotfiles 仓库: $remembered_repo"
            printf "是否使用该本地仓库进行配置 (输入 n 则保持远程在线拉取)? (Y/n) "
            local use_saved="Y"
            if read use_saved < /dev/tty 2>/dev/null; then :; else use_saved="Y"; echo ""; fi
            [[ -z "$use_saved" ]] && use_saved="Y"
            if [[ "$use_saved" =~ ^[Yy]$ ]]; then
                INSTALL_MODE="local"
                DOTFILES_DIR="$remembered_repo"
                if [[ -d "$DOTFILES_DIR/.git" ]] && command -v git &>/dev/null; then
                    printf "是否先执行 git pull 同步本地仓库最新改动? (y/N) "
                    local pull_saved="N"
                    if read pull_saved < /dev/tty 2>/dev/null; then :; else pull_saved="N"; echo ""; fi
                    if [[ "$pull_saved" =~ ^[Yy]$ ]]; then
                        git -C "$DOTFILES_DIR" pull --ff-only || echo "⚠ git pull 同步失败，将继续使用当前本地文件。"
                    fi
                fi
                echo "✔ 已切换为本地仓库模式: $DOTFILES_DIR"
                return 0
            fi
        fi
    fi

    echo "------------------------------"
    echo "=== 配置源文件获取方式 ==="
    echo "▶ 当前未检测到本地仓库，请选择配置来源："
    echo "   1) 保持使用远程在线模式 (按需拉取，不保留本地仓库，默认)"
    echo "   2) 将 dotfiles 仓库 clone 到本地后使用 (方便长期维护与离线查看)"
    printf "请输入序号 (1-2，默认 1): "

    local src_choice="1"
    if read src_choice < /dev/tty 2>/dev/null; then :; else src_choice="1"; echo ""; fi
    [[ -z "$src_choice" ]] && src_choice="1"

    if [[ "$src_choice" == "2" ]]; then
        ensure_cmd git || return 0
        ensure_cmd curl || true

        echo "▶ 请选择 Git 仓库来源："
        echo "   1) GitHub (https://github.com/eallion/dotfiles.git)"
        echo "   2) CNB 国内镜像 (https://cnb.cool/eallion/dotfiles.git)"
        echo "   3) 自定义 Git 仓库地址"
        printf "请输入序号 (1-3，默认 1): "
        local repo_choice="1"
        if read repo_choice < /dev/tty 2>/dev/null; then :; else repo_choice="1"; echo ""; fi
        [[ -z "$repo_choice" ]] && repo_choice="1"

        local clone_url="$GH_REPO_URL"
        case "$repo_choice" in
            1)
                ensure_github_proxy
                clone_url=$(apply_gh_proxy "$GH_REPO_URL")
                ;;
            2)
                clone_url="$CNB_REPO_URL"
                ;;
            3)
                printf "请输入自定义 Git 仓库地址: "
                local custom_clone_url=""
                if read custom_clone_url < /dev/tty 2>/dev/null; then :; else custom_clone_url=""; echo ""; fi
                [[ -n "$custom_clone_url" ]] && clone_url="$custom_clone_url"
                ;;
            *)
                ensure_github_proxy
                clone_url=$(apply_gh_proxy "$GH_REPO_URL")
                ;;
        esac

        printf "请输入本地保存目录 (默认 %s): " "$DOTFILES_DEFAULT_CLONE_DIR"
        local clone_dir=""
        if read clone_dir < /dev/tty 2>/dev/null; then :; else clone_dir=""; echo ""; fi
        clone_dir="${clone_dir:-$DOTFILES_DEFAULT_CLONE_DIR}"
        clone_dir="${clone_dir/#\~/$HOME}"

        if is_valid_repo_dir "$clone_dir"; then
            echo "✔ 目标目录已存在有效仓库: $clone_dir"
            INSTALL_MODE="local"
            DOTFILES_DIR="$clone_dir"
            mkdir -p "$DOTFILES_STATE_DIR"
            printf '%s\n' "$clone_dir" > "$DOTFILES_REPO_FILE"
        elif [[ -e "$clone_dir" ]] && [[ -n "$(ls -A "$clone_dir" 2>/dev/null || true)" ]]; then
            echo "⚠ 目标目录非空且不是 dotfiles 仓库 ($clone_dir)，将回退为远程在线模式。"
            ensure_cmd curl || true
        else
            mkdir -p "$(dirname "$clone_dir")"
            echo "▶ 正在 clone 仓库到 $clone_dir ..."
            if GIT_TERMINAL_PROMPT=0 git clone "$clone_url" "$clone_dir"; then
                INSTALL_MODE="local"
                DOTFILES_DIR="$clone_dir"
                mkdir -p "$DOTFILES_STATE_DIR"
                printf '%s\n' "$clone_dir" > "$DOTFILES_REPO_FILE"
                echo "✔ 仓库 clone 成功，后续配置将直接使用本地文件: $DOTFILES_DIR"
            else
                if [[ "$clone_url" != "$GH_REPO_URL" && "$repo_choice" == "1" ]]; then
                    echo "⚠ 通过代理 clone 失败，尝试直连 GitHub..."
                    if GIT_TERMINAL_PROMPT=0 git clone "$GH_REPO_URL" "$clone_dir"; then
                        INSTALL_MODE="local"
                        DOTFILES_DIR="$clone_dir"
                        mkdir -p "$DOTFILES_STATE_DIR"
                        printf '%s\n' "$clone_dir" > "$DOTFILES_REPO_FILE"
                        echo "✔ 仓库 clone 成功: $DOTFILES_DIR"
                        return 0
                    fi
                fi
                echo "⚠ git clone 失败，自动回退为远程在线模式。"
                ensure_cmd curl || true
            fi
        fi
    else
        ensure_cmd curl || true
        echo "✔ 已选择保持远程在线模式。"
    fi
}

###
# GitHub 资源加速节点配置
# 说明：新机器可能尚未接入虚拟组网，绝不强制使用内网节点 https://github.eallion.com/
###
GH_PROXY=""

select_github_proxy() {
    if [[ "$GH_PROXY_CONFIGURED" == true ]]; then
        return 0
    fi
    if [[ -n "$DOTFILES_GH_PROXY" ]]; then
        local env_proxy="${DOTFILES_GH_PROXY%/}"
        if [[ ! "$env_proxy" =~ ^https?:// ]]; then
            env_proxy="https://$env_proxy"
        fi
        GH_PROXY="${env_proxy}/"
        GH_PROXY_CONFIGURED=true
        echo "✔ 使用指定的 GitHub 加速节点: $GH_PROXY"
        return 0
    fi

    ensure_cmd curl || true
    echo "------------------------------"
    echo "=== GitHub 资源加速代理配置 ==="
    echo "部分资源 (字体、Starship、Oh My Bash、Fisher、ufw-docker 等) 托管于 GitHub。"
    echo "提示: 若当前为尚未加入虚拟组网的新机器，请勿选择内网代理 github.eallion.com。"

    if command -v curl &>/dev/null; then
        echo "▶ 正在检测当前环境直连 GitHub 连通性..."
        if curl -fsSL --connect-timeout 2 -m 3 "https://raw.githubusercontent.com" >/dev/null 2>&1; then
            echo "ℹ 当前网络直连 GitHub 正常。"
        else
            echo "⚠ 当前网络直连 GitHub 受限或超时，可根据网络环境决定是否启用公网代理。"
        fi
    fi

    local use_gh_proxy="N"
    printf "是否使用 GitHub 加速代理? (y/N) "
    if read use_gh_proxy < /dev/tty 2>/dev/null; then :; else use_gh_proxy="N"; echo ""; fi

    if [[ ! "$use_gh_proxy" =~ ^[Yy]$ ]]; then
        GH_PROXY=""
        GH_PROXY_CONFIGURED=true
        echo "✔ 已选择直连 GitHub (不使用加速代理)"
        echo "------------------------------"
        return 0
    fi

    echo "▶ 请选择 GitHub 加速节点："
    echo "   1) https://axisnow.gh-proxy.org/ (公网推荐，默认)"
    echo "   2) https://github.eallion.com/     (内网代理，仅已接入虚拟组网环境可用)"
    echo "   3) https://ghproxy.net/"
    echo "   4) https://github.akams.cn/"
    echo "   5) https://mirror.ghproxy.com/"
    echo "   6) https://gh-proxy.com/"
    echo "   7) 取消 / 直连 GitHub"
    echo "   8) 自定义加速链接"
    printf "请输入序号 (1-8，默认 1): "

    local proxy_choice="1"
    if read proxy_choice < /dev/tty 2>/dev/null; then :; else proxy_choice="1"; echo ""; fi
    [[ -z "$proxy_choice" ]] && proxy_choice="1"

    case "$proxy_choice" in
        1)
            GH_PROXY="https://axisnow.gh-proxy.org/"
            ;;
        2)
            GH_PROXY="https://github.eallion.com/"
            ;;
        3)
            GH_PROXY="https://ghproxy.net/"
            ;;
        4)
            GH_PROXY="https://github.akams.cn/"
            ;;
        5)
            GH_PROXY="https://mirror.ghproxy.com/"
            ;;
        6)
            GH_PROXY="https://gh-proxy.com/"
            ;;
        7|n|N)
            GH_PROXY=""
            ;;
        8)
            printf "请输入自定义加速前缀 (例如 https://axisnow.gh-proxy.org/ 或 https://github.eallion.com/): "
            local custom_proxy=""
            if read custom_proxy < /dev/tty 2>/dev/null; then :; else custom_proxy=""; echo ""; fi
            custom_proxy=$(echo "$custom_proxy" | tr -d '[:space:]')
            custom_proxy="${custom_proxy%/}"
            if [[ -n "$custom_proxy" ]]; then
                if [[ ! "$custom_proxy" =~ ^https?:// ]]; then
                    custom_proxy="https://$custom_proxy"
                fi
                GH_PROXY="${custom_proxy}/"
            else
                echo "⚠ 输入为空，改为直连 GitHub。"
                GH_PROXY=""
            fi
            ;;
        *)
            echo "⚠ 无效输入，默认直连 GitHub。"
            GH_PROXY=""
            ;;
    esac

    if [[ -n "$GH_PROXY" ]] && command -v curl &>/dev/null; then
        if ! curl -fsSL --connect-timeout 2 -m 3 "${GH_PROXY}https://raw.githubusercontent.com/eallion/dotfiles/main/.aliases" >/dev/null 2>&1; then
            echo "⚠ 警告: 所选代理 (${GH_PROXY}) 当前无法连通（内网代理需先接入虚拟组网），已回退为直连 GitHub。"
            GH_PROXY=""
        fi
    fi

    GH_PROXY_CONFIGURED=true
    if [[ -n "$GH_PROXY" ]]; then
        echo "✔ 已配置 GitHub 加速节点: $GH_PROXY"
    else
        echo "✔ 已配置直连 GitHub (不使用加速)"
    fi
    echo "------------------------------"
}

ensure_github_proxy() {
    if [[ "$GH_PROXY_CONFIGURED" != true ]]; then
        select_github_proxy
    fi
}

apply_gh_proxy() {
    local target_url="$1"
    if [[ -z "$GH_PROXY" ]]; then
        echo "$target_url"
    else
        if [[ "$target_url" == "$GH_PROXY"* ]]; then
            echo "$target_url"
        else
            echo "${GH_PROXY}${target_url}"
        fi
    fi
}

resolve_github_release_asset() {
    local repo="$1"
    local asset_regex="$2"
    local use_proxy="${3:-true}"
    ensure_cmd curl || return 1

    local latest_url="https://github.com/${repo}/releases/latest"
    local req_latest="$latest_url"
    if [[ "$use_proxy" == true && -n "$GH_PROXY" ]]; then
        req_latest=$(apply_gh_proxy "$latest_url")
    fi

    local eff_url tag expanded_url asset_path=""
    eff_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 5 -m 10 "$req_latest" 2>/dev/null || true)
    if [[ "$eff_url" == *"/releases/tag/"* ]]; then
        tag="${eff_url##*/releases/tag/}"
        tag="${tag%%[\?#]*}"
        expanded_url="https://github.com/${repo}/releases/expanded_assets/${tag}"
        if [[ "$use_proxy" == true && -n "$GH_PROXY" ]]; then
            expanded_url=$(apply_gh_proxy "$expanded_url")
        fi
        asset_path=$(curl -fsSL --connect-timeout 5 -m 10 "$expanded_url" 2>/dev/null | \
            grep -oE "/${repo}/releases/download/[^\"]+" | \
            grep -E "$asset_regex" | head -n1 || true)
    fi

    if [[ -n "$asset_path" ]]; then
        echo "https://github.com${asset_path}"
        return 0
    fi

    # 回退使用 GitHub API 解析最新 Release 资产链接
    local api_url="https://api.github.com/repos/${repo}/releases/latest"
    local dl_url=""
    dl_url=$(curl -fsSL --connect-timeout 5 -m 10 "$api_url" 2>/dev/null | \
        grep -oE "https://github\.com/${repo}/releases/download/[^\"]+" | \
        grep -E "$asset_regex" | head -n1 || true)

    if [[ -n "$dl_url" ]]; then
        echo "$dl_url"
        return 0
    fi
    return 1
}

###
# 辅助函数：获取配置文件
###
get_config_file() {
    local file_path="$1"
    local dest_file="$2"
    mkdir -p "$(dirname "$dest_file")"

    if [[ "$INSTALL_MODE" == "local" ]]; then
        if [[ -f "$DOTFILES_DIR/$file_path" ]]; then
            cp "$DOTFILES_DIR/$file_path" "$dest_file"
            return 0
        else
            echo "⚠ 本地文件未找到: $file_path"
            return 1
        fi
    else
        ensure_online_raw_base
        ensure_cmd curl || return 1
        local temp_dest
        temp_dest=$(mktemp)
        TEMP_FILES+=("$temp_dest")

        local primary_url="${ONLINE_RAW_BASE_URL%/}/$file_path"
        if curl -fsSL "$primary_url" -o "$temp_dest" 2>/dev/null && [[ -s "$temp_dest" ]]; then
            mv -f "$temp_dest" "$dest_file"
            return 0
        else
            echo "⚠ 从主要源 ($primary_url) 下载失败，尝试备用镜像源..."
            local gh_raw_url
            gh_raw_url=$(apply_gh_proxy "${GH_MAIN_RAW}/$file_path")
            local fallback_candidates=(
                "$gh_raw_url"
                "${GH_MAIN_RAW}/$file_path"
                "${CNB_MAIN_RAW}/$file_path"
            )
            for fb_url in "${fallback_candidates[@]}"; do
                if [[ "$fb_url" != "$primary_url" ]]; then
                    if curl -fsSL "$fb_url" -o "$temp_dest" 2>/dev/null && [[ -s "$temp_dest" ]]; then
                        echo "✔ 备用镜像源下载成功: $fb_url"
                        mv -f "$temp_dest" "$dest_file"
                        return 0
                    fi
                fi
            done
            rm -f "$temp_dest" 2>/dev/null || true
            echo "❌ 所有可用镜像源均下载失败: $file_path，已保留原配置文件不变。"
            return 1
        fi
    fi
}

###
# 辅助函数：命令行多选工具
###
select_tools() {
    local title="$1"
    shift
    local options=("$@")
    
    local selected=()
    local i
    local all_idx=-1
    local skip_idx=-1
    for ((i=0; i<${#options[@]}; i++)); do
        selected[i]=0
        if [[ "${options[i]}" == "ALL"* ]]; then all_idx=$i; fi
        if [[ "${options[i]}" == "SKIP"* || "${options[i]}" == "Skip"* ]]; then skip_idx=$i; fi
    done

    # 默认选中 ALL (如果存在)
    if (( all_idx >= 0 )); then
        selected[all_idx]=1
    fi

    local current=0
    local key=""
    
    echo "------------------------------" >&2
    echo "▶ $title (↑/↓移动，空格选择/取消，回车确认):" >&2
    
    # 隐藏光标
    if command -v tput &>/dev/null; then tput civis >&2 2>/dev/null || true; fi

    # 打印空行撑开菜单区域，防止回退覆盖其他内容
    for ((i=0; i<${#options[@]}; i++)); do
        echo "" >&2
    done
    # 光标回到菜单顶部
    echo -en "\033[${#options[@]}A" >&2

    while true; do
        for ((i=0; i<${#options[@]}; i++)); do
            local prefix="   "
            if [[ $i == $current ]]; then
                prefix=" > "
            fi
            
            local check="[ ]"
            if [[ ${selected[i]} == 1 ]]; then
                check="[*]"
            fi
            
            local item_text="${options[i]}"
            if [[ "$item_text" == "ALL" ]]; then
                item_text="ALL (全部安装)"
            elif [[ "$item_text" == "SKIP" || "$item_text" == "Skip" ]]; then
                item_text="SKIP (跳过安装)"
            fi

            if [[ $i == $current ]]; then
                # \r 归位首列，\033[K 清除到行尾
                echo -e "\r\033[1;32m$prefix$check $item_text\033[0m\033[K" >&2
            else
                echo -e "\r$prefix$check $item_text\033[K" >&2
            fi
        done
        
        # 光标移回菜单顶部进行下一次重绘
        echo -en "\033[${#options[@]}A\r" >&2
        
        IFS= read -rsn1 key < /dev/tty
        if [[ $key == $'\x1b' ]]; then
            # 读取转义序列
            read -rsn2 key < /dev/tty
            if [[ $key == "[A" || $key == "OA" || $key == "A" ]]; then # 上
                ((current--))
                if ((current < 0)); then current=$((${#options[@]} - 1)); fi
            elif [[ $key == "[B" || $key == "OB" || $key == "B" ]]; then # 下
                ((current++))
                if ((current >= ${#options[@]})); then current=0; fi
            fi
        elif [[ $key == " " ]]; then # 空格
            if [[ ${selected[current]} == 1 ]]; then
                selected[current]=0
            else
                selected[current]=1
                # 互斥处理
                if [[ $current == $all_idx ]]; then
                    for ((i=0; i<${#options[@]}; i++)); do
                        if [[ $i != $all_idx ]]; then selected[i]=0; fi
                    done
                elif [[ $current == $skip_idx ]]; then
                    for ((i=0; i<${#options[@]}; i++)); do
                        if [[ $i != $skip_idx ]]; then selected[i]=0; fi
                    done
                else
                    if (( all_idx >= 0 )); then selected[all_idx]=0; fi
                    if (( skip_idx >= 0 )); then selected[skip_idx]=0; fi
                fi
            fi
        elif [[ "$key" == "" ]]; then # Enter
            break
        fi
    done

    # 循环结束，光标移动到选项下方恢复正常输出
    echo -en "\033[${#options[@]}B\r" >&2
    if command -v tput &>/dev/null; then tput cnorm >&2 2>/dev/null || true; fi
    
    local results=()
    for ((i=0; i<${#options[@]}; i++)); do
        if [[ ${selected[i]} == 1 ]]; then
            if [[ $i == $all_idx ]]; then
                results+=("ALL")
            elif [[ $i == $skip_idx ]]; then
                results+=("SKIP")
            else
                results+=("${options[i]}")
            fi
        fi
    done
    
    if [[ ${#results[@]} -eq 0 ]]; then
        if (( skip_idx >= 0 )); then
            echo "SKIP"
        else
            echo "ALL"
        fi
    else
        echo "${results[*]}"
    fi
}

###
# 辅助函数：安装 Fisher 及插件
###
install_fisher_plugins() {
    if ! command -v fish &> /dev/null; then
        echo "⚠ 未安装 fish，跳过 fisher 插件安装。"
        return 0
    fi

    local fish_plugins_file="$HOME/.config/fish/fish_plugins"
    if [[ ! -f "$fish_plugins_file" ]]; then
        get_config_file ".config/fish/fish_plugins" "$fish_plugins_file" 2>/dev/null || true
    fi

    local plugins=()
    if [[ -f "$fish_plugins_file" ]]; then
        while IFS= read -r line; do
            [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
            plugins+=("$line")
        done < "$fish_plugins_file"
    fi

    if [[ ${#plugins[@]} -eq 0 ]]; then
        plugins=(
            "NovaViper/fycu"
            "jorgebucaran/autopair.fish"
            "nickeb96/puffer-fish"
            "franciscolourenco/done"
            "patrickf1/fzf.fish"
            "decors/fish-colored-man"
        )
    fi

    local selected_plugins
    selected_plugins=$(select_tools "Fisher 插件安装" "ALL" "${plugins[@]}" "SKIP")

    if [[ "$selected_plugins" == *"SKIP"* ]] || [[ -z "$selected_plugins" ]]; then
        echo "⏭ 跳过 Fisher 插件安装。"
        return 0
    fi

    local plugins_chosen=()
    if [[ "$selected_plugins" == *"ALL"* ]]; then
        plugins_chosen=("${plugins[@]}")
    else
        for p in $selected_plugins; do
            if [[ "$p" != "ALL"* && "$p" != "SKIP"* ]]; then
                plugins_chosen+=("$p")
            fi
        done
    fi

    if [[ ${#plugins_chosen[@]} -eq 0 ]]; then
        echo "⏭ 没有选择任何插件，跳过安装。"
        return 0
    fi

    if fish -c "type -q fisher" 2>/dev/null; then
        echo "✔ Fisher 已安装，跳过安装。"
    else
        ensure_github_proxy
        echo "▶ 正在安装 Fisher 插件管理器..."
        local raw_fisher_url="https://raw.githubusercontent.com/jorgebucaran/fisher/main/functions/fisher.fish"
        local fisher_url
        fisher_url=$(apply_gh_proxy "$raw_fisher_url")
        if ! curl -fsSL --connect-timeout 3 "$fisher_url" -o /tmp/fisher.fish 2>/dev/null; then
            echo "⚠ 从加速源下载 Fisher 失败，尝试直连..."
            fisher_url="$raw_fisher_url"
        fi
        fish -c "curl -sL '$fisher_url' | source && fisher install jorgebucaran/fisher" < /dev/null 2>/dev/null || true
        echo "✔ Fisher 安装完成"
    fi

    local installed_plugins
    installed_plugins=$(fish -c "fisher list" < /dev/null 2>/dev/null)

    local plugins_to_install=()
    local skipped_plugins=()
    for plugin in "${plugins_chosen[@]}"; do
        local plugin_lower
        plugin_lower=$(echo "$plugin" | tr '[:upper:]' '[:lower:]')
        if echo "$installed_plugins" | tr '[:upper:]' '[:lower:]' | grep -q "^${plugin_lower}$"; then
            skipped_plugins+=("$plugin")
        else
            plugins_to_install+=("$plugin")
        fi
    done

    if [[ ${#skipped_plugins[@]} -gt 0 ]]; then
        echo "⏭ 已安装，跳过: ${skipped_plugins[*]}"
    fi

    if [[ ${#plugins_to_install[@]} -gt 0 ]]; then
        echo "▶ 正在安装 fisher 插件: ${plugins_to_install[*]}"
        fish -c "fisher install ${plugins_to_install[*]}" < /dev/null 2>/dev/null
        echo "✔ fisher 插件安装完成"
    else
        echo "✔ 所有选中的 fisher 插件均已安装。"
    fi

    # 兼容性修复：针对 Fish <= 3.6 (如 Debian 12 自带 3.6.0)
    # puffer-fish 的 _puffer_fish_expand_dot.fish 使用 commandline --search-field 时未屏蔽 stderr，导致按点号报错
    local puffer_dot="$HOME/.config/fish/functions/_puffer_fish_expand_dot.fish"
    if [[ -f "$puffer_dot" ]] && grep -q 'commandline --search-field >/dev/null' "$puffer_dot" 2>/dev/null && ! grep -q '2>&1' "$puffer_dot" 2>/dev/null; then
        sed -i 's/commandline --search-field >\/dev\/null/commandline --search-field >\/dev\/null 2>\&1/' "$puffer_dot" 2>/dev/null || true
    fi
}

###
# 系统与虚拟化/容器环境检测
###
VIRT_TYPE="none"
IS_PVE_LXC=false
ENV_DESC="物理机 (Bare Metal)"
DISTRO_ID="unknown"
DISTRO_NAME="Linux"
DISTRO_VERSION="unknown"
DISTRO_MAJOR=0
IS_MODERN_SYSTEM=false

detect_system_info() {
    # 1. 检测虚拟化 / 容器环境
    if command -v systemd-detect-virt &> /dev/null; then
        VIRT_TYPE=$(systemd-detect-virt 2>/dev/null || true)
        VIRT_TYPE=$(echo "$VIRT_TYPE" | head -n1 | tr -d '[:space:]')
        [[ -z "$VIRT_TYPE" ]] && VIRT_TYPE="none"
    fi

    if [[ "$VIRT_TYPE" == "lxc" ]] || [[ -f /run/systemd/container && $(cat /run/systemd/container 2>/dev/null) == "lxc" ]] || grep -qa 'container=lxc' /proc/1/environ 2>/dev/null; then
        VIRT_TYPE="lxc"
        # 进一步检测是否为 Proxmox VE (PVE) LXC:
        # PVE 宿主机内核在 uname -r 或 /proc/version 中包含 -pve
        if uname -r | grep -qi "pve" || grep -qi "pve" /proc/version 2>/dev/null; then
            IS_PVE_LXC=true
            ENV_DESC="Proxmox VE (PVE) LXC 容器"
        else
            ENV_DESC="LXC 容器"
        fi
    elif [[ "$VIRT_TYPE" == "docker" ]] || [ -f /.dockerenv ]; then
        ENV_DESC="Docker 容器"
    elif grep -qi "microsoft" /proc/version 2>/dev/null; then
        VIRT_TYPE="wsl"
        ENV_DESC="Windows WSL 环境"
    elif [[ "$VIRT_TYPE" != "none" ]]; then
        ENV_DESC="虚拟机 ($VIRT_TYPE)"
    fi

    # 2. 检测发行版与版本
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        DISTRO_ID="${ID:-unknown}"
        DISTRO_NAME="${NAME:-Linux}"
        DISTRO_VERSION="${VERSION_ID:-0}"
    elif command -v lsb_release &> /dev/null; then
        DISTRO_ID=$(lsb_release -si | tr '[:upper:]' '[:lower:]')
        DISTRO_NAME=$(lsb_release -ds)
        DISTRO_VERSION=$(lsb_release -sr)
    fi

    DISTRO_MAJOR=$(echo "$DISTRO_VERSION" | sed -E 's/^([0-9]+).*/\1/')
    if ! [[ "$DISTRO_MAJOR" =~ ^[0-9]+$ ]]; then
        DISTRO_MAJOR=0
    fi

    # 检查是否为 Debian / Ubuntu 体系
    IS_DEBIAN_LIKE=false
    if [[ "$DISTRO_ID" == "debian" || "$DISTRO_ID" == "ubuntu" || "${ID_LIKE:-}" =~ (debian|ubuntu) ]] || [ -f /etc/debian_version ]; then
        IS_DEBIAN_LIKE=true
    fi

    # 现代化系统判定：Ubuntu >= 22.04（包括 24.04, 26.04+），Debian >= 12（包括 13+）
    if [[ "$DISTRO_ID" == "ubuntu" && "$DISTRO_MAJOR" -ge 22 ]] || \
       [[ "$DISTRO_ID" == "debian" && "$DISTRO_MAJOR" -ge 12 ]]; then
        IS_MODERN_SYSTEM=true
    fi
}
detect_system_info

if [[ "$IS_DEBIAN_LIKE" == false ]]; then
    echo "❌ 错误: 本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版。"
    echo "当前系统 ($DISTRO_NAME $DISTRO_VERSION) 不受支持，已终止执行。"
    exit 1
fi

###
# 第一步：用户检查与处理（Root 新建/切换普通用户、sudo 免密与继续运行选择）
###
init_user_context() {
    CURRENT_USER=$(whoami)
    TARGET_USER="$CURRENT_USER"
    if [[ "$TARGET_USER" == "root" && -n "$SUDO_USER" ]]; then
        TARGET_USER="$SUDO_USER"
    fi
}

ensure_sudo_installed() {
    if command -v sudo &>/dev/null; then
        return 0
    fi
    if [[ "$EUID" -eq 0 ]]; then
        echo "▶ 系统尚未安装 sudo，正在自动安装..."
        ensure_apt_updated && apt-get install -y sudo
        command -v sudo &>/dev/null && { echo "✔ sudo 安装成功。"; return 0; }
        echo "❌ sudo 安装失败，请检查网络或软件源。"
        return 1
    fi
    return 1
}

ensure_sudo_ready() {
    if [[ "$EUID" -eq 0 ]]; then
        SUDO=""
        SUDO_VERIFIED=true
        return 0
    fi
    if [[ "$SUDO_VERIFIED" == true ]]; then
        return 0
    fi

    SUDO="sudo"
    if ! command -v sudo &>/dev/null; then
        echo "❌ 未检测到 sudo 命令。"
        printf "是否尝试通过 su 切换到 root 自动安装 sudo? (y/N) "
        local install_sudo="N"
        if read install_sudo < /dev/tty 2>/dev/null; then :; else install_sudo="N"; echo ""; fi
        if [[ "$install_sudo" =~ ^[Yy]$ ]]; then
            echo "▶ 请输入 root 密码以安装 sudo："
            if su - root -c "apt-get update && apt-get install -y sudo" < /dev/tty; then
                if ! command -v sudo &>/dev/null; then
                    echo "❌ sudo 安装失败。"
                    return 1
                fi
            else
                echo "❌ sudo 安装失败（root 密码错误或网络异常）。"
                return 1
            fi
        else
            echo "请先安装 sudo 或以 root 用户运行。"
            return 1
        fi
    fi

    if $SUDO -n true 2>/dev/null; then
        SUDO_VERIFIED=true
        return 0
    fi

    init_user_context
    echo "▶ 需要管理员权限（如有提示请输入用户 $CURRENT_USER 的密码）："
    if $SUDO -v; then
        SUDO_VERIFIED=true
        return 0
    fi

    echo "❌ 当前用户 $CURRENT_USER 尚无 sudo 权限。"
    printf "是否通过 su 切换到 root 自动授予 sudo 权限 (需输入 root 密码)? (y/N) "
    local auto_sudo="N"
    if read auto_sudo < /dev/tty 2>/dev/null; then :; else auto_sudo="N"; echo ""; fi

    if [[ "$auto_sudo" =~ ^[Yy]$ ]]; then
        local safe_u="${CURRENT_USER//./_}"
        local grant_nopass="N"
        printf "是否为用户 %s 同时配置 sudo 免密 (NOPASSWD)? (y/N) " "$CURRENT_USER"
        if read grant_nopass < /dev/tty 2>/dev/null; then :; else grant_nopass="N"; echo ""; fi

        local su_script="usermod -aG sudo '$CURRENT_USER' 2>/dev/null || true"
        if [[ "$grant_nopass" =~ ^[Yy]$ ]]; then
            su_script="$su_script; mkdir -p /etc/sudoers.d && echo '$CURRENT_USER ALL=(ALL:ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-$safe_u && chmod 440 /etc/sudoers.d/90-$safe_u"
        fi
        if su - root -c "$su_script" < /dev/tty; then
            if $SUDO -n true 2>/dev/null || $SUDO -v < /dev/tty 2>/dev/null; then
                SUDO_VERIFIED=true
                echo "✔ sudo 权限配置完成。"
                return 0
            fi
            echo "⚠ 用户组变更已写入，但需注销并重新登录当前会话后生效。"
            exit 0
        else
            echo "❌ 自动配置失败。"
            return 1
        fi
    fi
    return 1
}

configure_target_user_sudo_and_ssh() {
    local target_u="$1"
    local is_new_user="${2:-false}"
    local u_grp u_home
    u_grp=$(id -gn "$target_u" 2>/dev/null || echo "$target_u")
    u_home=$(getent passwd "$target_u" 2>/dev/null | awk -F: '{print $6}')
    [[ -z "$u_home" ]] && u_home="/home/$target_u"

    if [[ ! -d "$u_home" ]]; then
        mkdir -p "$u_home"
        cp -rn /etc/skel/. "$u_home/" 2>/dev/null || true
        chown -R "$target_u:$u_grp" "$u_home"
    fi

    local in_sudo_grp=false
    if id -nG "$target_u" 2>/dev/null | grep -qw "sudo"; then
        in_sudo_grp=true
        echo "✔ 用户 $target_u 已在 sudo 用户组中。"
    else
        local add_sudo_grp="Y"
        printf "是否将用户 %s 加入 sudo 用户组? (Y/n) " "$target_u"
        if read add_sudo_grp < /dev/tty 2>/dev/null; then :; else add_sudo_grp="Y"; echo ""; fi
        [[ -z "$add_sudo_grp" ]] && add_sudo_grp="Y"
        if [[ "$add_sudo_grp" =~ ^[Yy]$ ]]; then
            ensure_sudo_installed || return 1
            usermod -aG sudo "$target_u"
            if getent group adm &>/dev/null; then
                usermod -aG adm "$target_u" 2>/dev/null || true
            fi
            in_sudo_grp=true
            echo "✔ 已将用户 $target_u 加入 sudo 组。"
        else
            echo "⏭ 未将用户 $target_u 加入 sudo 组。"
        fi
    fi

    local has_nopasswd=false
    if command -v sudo &>/dev/null && su - "$target_u" -c 'sudo -n true' >/dev/null 2>&1; then
        has_nopasswd=true
        echo "✔ 用户 $target_u 已具备 sudo 免密码权限。"
    else
        local add_nopasswd="N"
        printf "是否为用户 %s 配置 sudo 免密码权限 (NOPASSWD)? (y/N) " "$target_u"
        if read add_nopasswd < /dev/tty 2>/dev/null; then :; else add_nopasswd="N"; echo ""; fi
        if [[ "$add_nopasswd" =~ ^[Yy]$ ]]; then
            ensure_sudo_installed || return 1
            mkdir -p /etc/sudoers.d
            local safe_u="${target_u//./_}"
            echo "$target_u ALL=(ALL:ALL) NOPASSWD:ALL" > "/etc/sudoers.d/90-$safe_u"
            chmod 440 "/etc/sudoers.d/90-$safe_u"
            if command -v visudo &>/dev/null && ! visudo -c -f "/etc/sudoers.d/90-$safe_u" >/dev/null 2>&1; then
                echo "⚠ sudoers 语法校验失败，已自动移除该规则以防损坏系统 sudo。"
                rm -f "/etc/sudoers.d/90-$safe_u"
            else
                has_nopasswd=true
                echo "✔ 已为用户 $target_u 配置 sudo 免密权限并通过 visudo 校验。"
            fi
        else
            echo "⏭ 跳过配置 sudo 免密权限。"
        fi
    fi

    if [[ "$is_new_user" == true && "$USER_HAS_PASSWD" != true && "$has_nopasswd" != true ]]; then
        echo "⚠ 提示: 用户 $target_u 当前既未设置登录密码，也未配置 sudo 免密，后续执行管理操作前请先为其设置密码 (passwd $target_u)。"
    fi

    if [[ -f "/root/.ssh/authorized_keys" && -s "/root/.ssh/authorized_keys" ]]; then
        printf "检测到 root 存在 SSH 授权公钥，是否追加同步至用户 %s? (Y/n) " "$target_u"
        local sync_ssh="Y"
        if read sync_ssh < /dev/tty 2>/dev/null; then :; else sync_ssh="Y"; echo ""; fi
        [[ -z "$sync_ssh" ]] && sync_ssh="Y"
        if [[ "$sync_ssh" =~ ^[Yy]$ ]]; then
            mkdir -p "$u_home/.ssh"
            touch "$u_home/.ssh/authorized_keys"
            while IFS= read -r key_line; do
                [[ -z "$key_line" ]] && continue
                if ! grep -Fxq "$key_line" "$u_home/.ssh/authorized_keys" 2>/dev/null; then
                    echo "$key_line" >> "$u_home/.ssh/authorized_keys"
                fi
            done < "/root/.ssh/authorized_keys"
            chmod 700 "$u_home/.ssh"
            chmod 600 "$u_home/.ssh/authorized_keys"
            chown -R "$target_u:$u_grp" "$u_home/.ssh"
            echo "✔ 已同步 SSH 公钥至 $u_home/.ssh/authorized_keys"
        fi
    fi
}

handoff_to_user() {
    local target_u="$1"
    local u_grp u_home
    u_grp=$(id -gn "$target_u" 2>/dev/null || echo "$target_u")
    u_home=$(getent passwd "$target_u" 2>/dev/null | awk -F: '{print $6}')
    [[ -z "$u_home" ]] && u_home="/home/$target_u"

    if has_module "user" && [[ "$RUN_FULL" == false && "$RUN_MENU" == false && ${#MOD_SELECTED[@]} -eq 1 ]]; then
        echo "✔ 用户 $target_u 及权限配置已完成。"
        exit 0
    fi

    if [[ ! -x "$DOT_BIN_PATH" ]]; then
        printf "是否先安装全局命令 dot (%s)，方便切换至 %s 后直接使用? (Y/n) " "$DOT_BIN_PATH" "$target_u"
        local install_dot_now="Y"
        if read install_dot_now < /dev/tty 2>/dev/null; then :; else install_dot_now="Y"; echo ""; fi
        [[ -z "$install_dot_now" ]] && install_dot_now="Y"
        if [[ "$install_dot_now" =~ ^[Yy]$ ]]; then
            install_dot_binary || true
        fi
    fi

    local continue_as_user="N"
    printf "是否在用户 %s 下继续拉起 dot 命令? (y/N) " "$target_u"
    if read continue_as_user < /dev/tty 2>/dev/null; then :; else continue_as_user="N"; echo ""; fi

    if [[ ! "$continue_as_user" =~ ^[Yy]$ ]]; then
        echo ""
        echo "✔ 用户准备完成。之后可执行以下命令切换并运行："
        echo "   su - $target_u"
        if [[ -x "$DOT_BIN_PATH" ]]; then
            echo "   dot"
        else
            echo "   curl -fsSL ${ONLINE_RAW_BASE_URL:-$GH_MAIN_RAW}/setup.sh | bash"
        fi
        exit 0
    fi

    echo "▶ 正在切换至用户 $target_u 并继续执行..."
    local quoted_args=""
    if [[ ${#RAW_ARGS[@]} -gt 0 ]]; then
        printf -v quoted_args '%q ' "${RAW_ARGS[@]}"
    fi

    if [[ -x "$DOT_BIN_PATH" ]]; then
        if [[ "$INSTALL_MODE" == "local" && -n "$DOTFILES_DIR" ]]; then
            if [[ "$DOTFILES_DIR" == /root || "$DOTFILES_DIR" == /root/* ]]; then
                local handoff_repo="$u_home/.local/share/dotfiles"
                if [[ ! -d "$handoff_repo" ]]; then
                    mkdir -p "$(dirname "$handoff_repo")"
                    cp -a "$DOTFILES_DIR" "$handoff_repo"
                    chown -R "$target_u:$u_grp" "$handoff_repo"
                fi
                mkdir -p "$u_home/.config/dotfiles"
                printf '%s\n' "$handoff_repo" > "$u_home/.config/dotfiles/repo"
                chown -R "$target_u:$u_grp" "$u_home/.config/dotfiles"
                su - "$target_u" -c "dot --local $quoted_args"
            else
                su - "$target_u" -c "cd '$DOTFILES_DIR' && dot --local $quoted_args"
            fi
        else
            su - "$target_u" -c "dot $quoted_args"
        fi
    elif [[ "$INSTALL_MODE" == "local" && -f "$SCRIPT_DIR/setup.sh" ]]; then
        if [[ "$SCRIPT_DIR" == /root || "$SCRIPT_DIR" == /root/* ]]; then
            local handoff_repo="$u_home/.local/share/dotfiles"
            if [[ ! -d "$handoff_repo" ]]; then
                mkdir -p "$(dirname "$handoff_repo")"
                cp -a "$SCRIPT_DIR" "$handoff_repo"
                chown -R "$target_u:$u_grp" "$handoff_repo"
            fi
            su - "$target_u" -c "bash '$handoff_repo/setup.sh' $quoted_args"
        else
            su - "$target_u" -c "bash '$SCRIPT_DIR/setup.sh' $quoted_args"
        fi
    else
        local raw_base_fallback
        raw_base_fallback="${ONLINE_RAW_BASE_URL:-$(detect_raw_candidate)}"
        ensure_cmd curl || exit 1
        su - "$target_u" -c "curl -fsSL '${raw_base_fallback%/}/setup.sh' | bash -s -- $quoted_args"
    fi
    exit 0
}

handle_root_and_sudo() {
    local allow_user_switch="${1:-false}"
    local needs_sudo="${2:-true}"

    init_user_context

    if [[ "$EUID" -eq 0 ]]; then
        if [[ "$allow_user_switch" == true ]]; then
            echo "------------------------------"
            echo "=== 运行身份检查 ==="
            echo "▶ 检测到当前正在以 root 用户运行。"
            echo "为了系统安全及配置文件归属清晰，推荐以普通用户运行（也可继续以 root 运行）："
            echo "   1) 创建新用户（可选设置密码、sudo 与免密权限）"
            echo "   2) 切换到已有普通用户（可选补全 sudo 与免密权限）"
            echo "   3) 继续以 root 用户身份运行"
            printf "请输入序号 (1-3，默认 1): "

            local root_mode_choice="1"
            if read root_mode_choice < /dev/tty 2>/dev/null; then :; else root_mode_choice="1"; echo ""; fi
            [[ -z "$root_mode_choice" ]] && root_mode_choice="1"

            case "$root_mode_choice" in
                1)
                    printf "请输入要创建的普通用户名: "
                    read USERNAME < /dev/tty
                    USERNAME=$(echo "$USERNAME" | tr -d '[:space:]')
                    if [[ -z "$USERNAME" ]]; then
                        echo "❌ 用户名不能为空，退出脚本。"
                        exit 1
                    fi
                    if ! [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || [[ "$USERNAME" == "root" ]]; then
                        echo "❌ 用户名格式不合法（须以小写字母或下划线开头，且不能为 root）。"
                        exit 1
                    fi

                    USER_HAS_PASSWD=false
                    if id "$USERNAME" &>/dev/null 2>&1; then
                        echo "ℹ 用户 $USERNAME 已存在，将改为检查并切换至该用户。"
                        configure_target_user_sudo_and_ssh "$USERNAME" false
                    else
                        echo "▶ 正在创建用户 $USERNAME 及家目录..."
                        useradd -m -s /bin/bash "$USERNAME"
                        echo "✔ 用户 $USERNAME 创建成功。"

                        local set_passwd="N"
                        printf "是否为用户 %s 设置登录密码? (y/N) " "$USERNAME"
                        if read set_passwd < /dev/tty 2>/dev/null; then :; else set_passwd="N"; echo ""; fi
                        if [[ "$set_passwd" =~ ^[Yy]$ ]]; then
                            if passwd "$USERNAME" < /dev/tty; then
                                USER_HAS_PASSWD=true
                            else
                                echo "⚠ 密码设置未完成，后续可通过 passwd $USERNAME 设置。"
                            fi
                        else
                            echo "ℹ 未设置密码，该用户可通过 SSH 密钥或 sudo 免密使用。"
                        fi
                        configure_target_user_sudo_and_ssh "$USERNAME" true
                    fi

                    handoff_to_user "$USERNAME"
                    ;;
                2)
                    local existing_users
                    existing_users=$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1}' /etc/passwd 2>/dev/null || true)
                    if [[ -n "$existing_users" ]]; then
                        echo "当前系统检测到的普通用户:"
                        echo "$existing_users" | sed 's/^/   • /'
                    else
                        echo "ℹ 当前系统未检测到现存 UID>=1000 的普通用户。"
                    fi

                    printf "请输入要切换的已有用户名: "
                    read USERNAME < /dev/tty
                    USERNAME=$(echo "$USERNAME" | tr -d '[:space:]')
                    if [[ -z "$USERNAME" || "$USERNAME" == "root" ]] || ! id "$USERNAME" &>/dev/null 2>&1; then
                        echo "❌ 用户 '$USERNAME' 不存在或不允许切换，已退出。"
                        exit 1
                    fi

                    USER_HAS_PASSWD=true
                    configure_target_user_sudo_and_ssh "$USERNAME" false
                    handoff_to_user "$USERNAME"
                    ;;
                3)
                    echo "▶ 已选择继续以 root 用户运行。"
                    ;;
                *)
                    echo "⚠ 无效输入，默认继续以 root 用户运行。"
                    ;;
            esac
        else
            echo "▶ 当前为 root 用户，将直接执行所需系统命令。"
        fi
        SUDO=""
        SUDO_VERIFIED=true
        return 0
    fi

    if [[ "$needs_sudo" == true ]]; then
        ensure_sudo_ready || exit 1
        echo "------------------------------"
    else
        SUDO=""
    fi
}

DETECTED_SHELL=""
CALLER_SHELL=""
INSTALL_SHELL=""

detect_caller_shell() {
    local curr_p=$PPID
    local p_comm=""
    while [[ -n "$curr_p" && "$curr_p" -gt 1 ]]; do
        p_comm=""
        if [[ -r "/proc/$curr_p/comm" ]]; then
            p_comm=$(cat "/proc/$curr_p/comm" 2>/dev/null)
        elif command -v ps &>/dev/null; then
            p_comm=$(ps -p "$curr_p" -o comm= 2>/dev/null)
        fi
        p_comm=$(basename "${p_comm%% *}")
        if [[ "$p_comm" == "fish" || "$p_comm" == "bash" ]]; then
            DETECTED_SHELL="$p_comm"
            break
        fi
        if [[ -r "/proc/$curr_p/stat" ]]; then
            curr_p=$(awk '{print $4}' "/proc/$curr_p/stat" 2>/dev/null)
        else
            break
        fi
    done

    if [[ -z "$DETECTED_SHELL" && -n "$SHELL" ]]; then
        local base_shell
        base_shell=$(basename "$SHELL")
        if [[ "$base_shell" == "fish" || "$base_shell" == "bash" ]]; then
            DETECTED_SHELL="$base_shell"
        fi
    fi

    CALLER_SHELL="${DETECTED_SHELL:-}"
}

select_target_shell() {
    local force_reselect="${1:-false}"
    if [[ "$force_reselect" != true && -n "$INSTALL_SHELL" ]]; then
        return 0
    fi
    if [[ "$force_reselect" != true && -n "$ARG_SHELL" ]]; then
        INSTALL_SHELL="$ARG_SHELL"
        return 0
    fi

    local default_choice="1"
    if [[ "$INSTALL_SHELL" == "bash" || ( -z "$INSTALL_SHELL" && "$DETECTED_SHELL" == "bash" ) ]]; then
        default_choice="2"
    fi

    echo "------------------------------"
    echo "▶ 请选择目标 Shell 环境："
    case "$default_choice" in
        1)
            echo "   1) fish (默认，现代化交互式 Shell)"
            echo "   2) bash (通用服务器标准 Shell)"
            ;;
        2)
            echo "   1) fish (现代化交互式 Shell)"
            echo "   2) bash (默认，通用服务器标准 Shell)"
            ;;
    esac
    printf "请输入序号 (1-2，默认 %s): " "$default_choice"

    local shell_choice="$default_choice"
    if read shell_choice < /dev/tty 2>/dev/null; then :; else shell_choice="$default_choice"; echo ""; fi
    [[ -z "$shell_choice" ]] && shell_choice="$default_choice"

    case "$shell_choice" in
        1|fish)
            INSTALL_SHELL="fish"
            ;;
        2|bash)
            INSTALL_SHELL="bash"
            ;;
        *)
            echo "⚠ 无效输入，使用默认选项。"
            case "$default_choice" in
                2) INSTALL_SHELL="bash" ;;
                *) INSTALL_SHELL="fish" ;;
            esac
            ;;
    esac
}

run_backup() {
    local ask_confirm="${1:-true}"
    local backup_dir="$HOME/.config/dotfiles"
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_path="$backup_dir/$timestamp"

    local do_backup="Y"
    if [[ "$ask_confirm" == true ]]; then
        do_backup="N"
        printf "是否备份现有的配置文件? (y/N) "
        if read do_backup < /dev/tty; then :; else do_backup="N"; echo ""; fi
    fi

    if [[ "$do_backup" =~ ^[Yy]$ ]]; then
        mkdir -p "$backup_path"
        local backup_files=()

        if [[ "$INSTALL_SHELL" == "bash" ]]; then
            backup_files+=(".bashrc" ".aliases")
        elif [[ "$INSTALL_SHELL" == "fish" ]]; then
            backup_files+=(".config/fish/config.fish" ".config/fish/functions/aliases.fish" ".config/fish/fish_plugins")
        else
            backup_files+=(".bashrc" ".aliases" ".config/fish/config.fish" ".config/fish/functions/aliases.fish" ".config/fish/fish_plugins")
        fi

        for common_cfg in ".gitconfig" ".login_info.sh" ".config/starship.toml" ".config/starship-plain.toml" ".config/ghostty/config.ghostty" ".config/ghostty/auto/theme.ghostty"; do
            if [ -f "$HOME/$common_cfg" ]; then
                backup_files+=("$common_cfg")
            fi
        done

        local backed_count=0
        for file in "${backup_files[@]}"; do
            if [ -f "$HOME/$file" ]; then
                local dest_dir="$backup_path/$(dirname "$file")"
                mkdir -p "$dest_dir"
                cp "$HOME/$file" "$backup_path/$file"
                echo "✔ 备份 ~/$file"
                ((backed_count++)) || true
            fi
        done
        if [[ $backed_count -gt 0 ]]; then
            echo "✔ 备份已保存至: $backup_path"
        else
            rmdir "$backup_path" 2>/dev/null || true
            echo "ℹ 未发现需要备份的现有配置文件。"
        fi
    else
        echo "⏭ 跳过备份。"
    fi
    echo "------------------------------"
}

ensure_fish_installed() {
    local exit_on_decline="${1:-true}"
    echo "▶ 检查目标 Shell 安装状态..."
    if [[ "$INSTALL_SHELL" == "fish" ]]; then
        echo "▶ 检查 Fish 安装状态..."
        if ! command -v fish &> /dev/null; then
            echo "ℹ 系统尚未安装 fish。"
            local auto_install_fish="Y"
            printf "是否立即通过 apt 安装 fish? (Y/n) "
            if read auto_install_fish < /dev/tty 2>/dev/null; then :; else auto_install_fish="Y"; echo ""; fi
            [[ -z "$auto_install_fish" ]] && auto_install_fish="Y"

            if [[ "$auto_install_fish" =~ ^[Yy]$ ]]; then
                ensure_sudo_ready || return 1
                echo "▶ 正在更新包管理器并安装 fish..."
                ensure_apt_updated && $SUDO apt-get install -y fish
                if command -v fish &> /dev/null; then
                    echo "✔ fish 安装成功: $(fish --version 2>/dev/null | head -n1)"
                else
                    echo "❌ fish 安装失败，请检查软件源后重试。"
                    [[ "$exit_on_decline" == true ]] && exit 1
                    return 1
                fi
            else
                echo "⚠ 未安装 fish。"
                if [[ "$exit_on_decline" == true ]]; then
                    echo "❌ 已终止当前 Fish 流程。"
                    exit 1
                fi
                return 1
            fi
        else
            echo "✔ fish 已安装: $(fish --version 2>/dev/null | head -n1)"
        fi
    else
        echo "▶ 当前目标 shell 为 bash（系统默认可用）。"
    fi
    echo "------------------------------"
    return 0
}

# --- 统一 APT 软件包安装（合并基础工具、Fish 与各 Shell 现代 CLI 工具） ---
BASIC_APT_PKGS=("curl" "wget" "git" "ca-certificates" "jq" "neovim" "ncurses-term")
BASH_CLI_APT_PKGS=("trash-cli" "ripgrep" "zoxide" "btop")
FISH_CLI_APT_PKGS=("trash-cli" "ripgrep" "fd-find" "eza" "bat" "fzf" "zoxide" "gh" "btop")

install_apt_package_selection() {
    local title="$1"
    shift
    local options=("$@")

    local selected
    selected=$(select_tools "$title" "${options[@]}")

    if [[ "$selected" == *"SKIP"* ]] || [[ -z "$selected" ]]; then
        echo "⏭ 跳过 APT 软件包安装。"
        return 0
    fi

    local pkgs_to_install=()
    if [[ "$selected" == *"ALL"* ]]; then
        for pkg in "${options[@]}"; do
            if [[ "$pkg" != "ALL"* && "$pkg" != "SKIP"* ]]; then
                pkgs_to_install+=("$pkg")
            fi
        done
    else
        for pkg in $selected; do
            if [[ "$pkg" != "ALL"* && "$pkg" != "SKIP"* ]]; then
                pkgs_to_install+=("$pkg")
            fi
        done
    fi

    if [[ ${#pkgs_to_install[@]} -eq 0 ]]; then
        echo "⏭ 未选择任何软件包，跳过安装。"
        return 0
    fi

    local final_pkgs=()
    local skipped_pkgs=()
    for pkg in "${pkgs_to_install[@]}"; do
        if is_installed "$pkg"; then
            skipped_pkgs+=("$pkg")
        else
            final_pkgs+=("$pkg")
        fi
    done

    if [[ ${#skipped_pkgs[@]} -gt 0 ]]; then
        echo "⏭ 已安装，跳过: ${skipped_pkgs[*]}"
    fi

    if [[ ${#final_pkgs[@]} -gt 0 ]]; then
        ensure_sudo_ready || return 1
        ensure_apt_updated
        echo "▶ 正在通过 apt 安装选中软件包: ${final_pkgs[*]}"
        $SUDO apt-get install -y "${final_pkgs[@]}" || echo "⚠ 部分软件包安装失败，请检查软件源或系统版本后重试。"
    else
        echo "✔ 所有选中的软件包均已安装。"
    fi

    if command -v batcat &>/dev/null && ! command -v bat &>/dev/null; then
        mkdir -p "$HOME/.local/bin"
        ln -sf "$(command -v batcat)" "$HOME/.local/bin/bat"
        echo "✔ 已创建 ~/.local/bin/bat -> $(command -v batcat)"
    fi

    if command -v fdfind &>/dev/null && ! command -v fd &>/dev/null; then
        ensure_sudo_ready 2>/dev/null && $SUDO ln -sf "$(command -v fdfind)" /usr/local/bin/fd 2>/dev/null || true
    fi
}

run_basic_tools() {
    install_apt_package_selection "基础工具安装" "ALL" "${BASIC_APT_PKGS[@]}" "SKIP"
    echo "------------------------------"
}

run_apt_packages() {
    local mode="${1:-menu}"
    local target="${INSTALL_SHELL:-bash}"

    if [[ "$mode" == "full" ]]; then
        if [[ "$target" == "fish" ]]; then
            local all_fish_rec=("${BASIC_APT_PKGS[@]}" "fish" "${FISH_CLI_APT_PKGS[@]}")
            install_apt_package_selection "APT 软件包安装 (基础工具 + Fish + 现代 CLI 工具)" "ALL" "${all_fish_rec[@]}" "SKIP"
        else
            local all_bash_rec=("${BASIC_APT_PKGS[@]}" "${BASH_CLI_APT_PKGS[@]}")
            install_apt_package_selection "APT 软件包安装 (基础工具 + Bash 精简 CLI 工具)" "ALL" "${all_bash_rec[@]}" "SKIP"
        fi
        echo "------------------------------"
        return 0
    fi

    while true; do
        echo "------------------------------"
        echo "=== APT 软件包安装 (统一分支) ==="
        echo "当前目标 Shell: $target"
        if [[ "$target" == "fish" ]]; then
            echo "   1) 安装 Fish 推荐套装 (基础工具 + fish + Fish 现代 CLI 工具)"
            echo "   2) 自定义多选全部 APT 软件包 (基础工具 + fish + 全部 CLI 工具)"
            echo "   3) 仅安装基础工具 (${BASIC_APT_PKGS[*]})"
            echo "   4) 仅安装 Fish 现代 CLI 工具 (${FISH_CLI_APT_PKGS[*]})"
        else
            echo "   1) 安装 Bash 推荐套装 (基础工具 + Bash 精简 CLI 工具)"
            echo "   2) 自定义多选全部 APT 软件包 (基础工具 + fish + 全部 CLI 工具)"
            echo "   3) 仅安装基础工具 (${BASIC_APT_PKGS[*]})"
            echo "   4) 仅安装 Bash 精简 CLI 工具 (${BASH_CLI_APT_PKGS[*]})"
        fi
        echo "   0) 返回"
        printf "请输入序号 (0-4，默认 1): "

        local apt_choice="1"
        if read apt_choice < /dev/tty 2>/dev/null; then :; else apt_choice="0"; echo ""; fi
        [[ -z "$apt_choice" ]] && apt_choice="1"

        case "$apt_choice" in
            1)
                if [[ "$target" == "fish" ]]; then
                    install_apt_package_selection "APT 推荐套装 (Fish)" "ALL" "${BASIC_APT_PKGS[@]}" "fish" "${FISH_CLI_APT_PKGS[@]}" "SKIP"
                else
                    install_apt_package_selection "APT 推荐套装 (Bash)" "ALL" "${BASIC_APT_PKGS[@]}" "${BASH_CLI_APT_PKGS[@]}" "SKIP"
                fi
                break
                ;;
            2)
                install_apt_package_selection "自定义多选 APT 软件包" "ALL" "${BASIC_APT_PKGS[@]}" "fish" "${FISH_CLI_APT_PKGS[@]}" "SKIP"
                break
                ;;
            3)
                run_basic_tools
                break
                ;;
            4)
                if [[ "$target" == "fish" ]]; then
                    run_fish_cli_tools
                else
                    run_bash_cli_tools
                fi
                break
                ;;
            0)
                return 0
                ;;
            *)
                echo "⚠ 无效输入，请重新选择。"
                ;;
        esac
    done
    echo "------------------------------"
}

# --- 安装 Starship ---
run_starship() {
    local ask_install="${1:-true}"
    SHELL_RELOAD_HINT=true

    echo "=== Starship 提示符配置 ==="
    local starship_already_installed=false
    if command -v starship &> /dev/null; then
        starship_already_installed=true
        echo "✔ 检测到 Starship 已安装: $(starship --version 2>/dev/null | head -n1)"
    fi

    local install_starship="N"
    if [[ "$starship_already_installed" == true ]]; then
        printf "是否重新安装/更新 Starship? (y/N) "
        if read install_starship < /dev/tty; then :; else install_starship="N"; echo ""; fi
    elif [[ "$ask_install" != true ]]; then
        install_starship="Y"
    else
        printf "是否安装 Starship 提示符? (y/N) "
        if read install_starship < /dev/tty; then :; else install_starship="N"; echo ""; fi
    fi

    if [[ "$install_starship" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        ensure_github_proxy
        ensure_cmd curl || return 1
        echo "▶ 正在安装 Starship..."
        local temp_starship_sh
        temp_starship_sh=$(mktemp)
        TEMP_FILES+=("$temp_starship_sh")
        local starship_sh_url="https://starship.rs/install.sh"
        local starship_gh_url
        starship_gh_url=$(apply_gh_proxy "https://raw.githubusercontent.com/starship/starship/master/install/install.sh")

        if curl -fsSL --connect-timeout 3 -m 10 "$starship_sh_url" -o "$temp_starship_sh" 2>/dev/null || \
           curl -fsSL --connect-timeout 3 -m 10 "$starship_gh_url" -o "$temp_starship_sh" 2>/dev/null; then
            local temp_starship_proxy_sh=""
            if [[ -n "$GH_PROXY" ]]; then
                temp_starship_proxy_sh=$(mktemp)
                TEMP_FILES+=("$temp_starship_proxy_sh")
                sed "s|https://github.com/|${GH_PROXY}https://github.com/|g" "$temp_starship_sh" > "$temp_starship_proxy_sh"
                if $SUDO sh "$temp_starship_proxy_sh" --yes -b /usr/local/bin; then
                    echo "✔ Starship 安装成功！"
                else
                    echo "⚠ 通过加速节点 (${GH_PROXY}) 安装 Starship 失败。"
                    if curl -fsSL --connect-timeout 3 -m 5 "https://github.com" >/dev/null 2>&1; then
                        echo "▶ 尝试直连 GitHub 重新安装 Starship..."
                        if $SUDO sh "$temp_starship_sh" --yes -b /usr/local/bin; then
                            echo "✔ Starship 安装成功！"
                        else
                            echo "⚠ Starship 安装脚本执行异常，将继续尝试后续配置。"
                        fi
                    else
                        echo "⚠ 当前直连 GitHub 不可用，请检查所选加速节点 (${GH_PROXY}) 是否正常，脚本将继续后续配置。"
                    fi
                fi
            else
                if $SUDO sh "$temp_starship_sh" --yes -b /usr/local/bin; then
                    echo "✔ Starship 安装成功！"
                else
                    echo "⚠ Starship 安装脚本执行异常，将继续尝试后续配置。"
                fi
            fi
            rm -f "$temp_starship_sh" "$temp_starship_proxy_sh"
        else
            echo "⚠ 无法下载 Starship 安装脚本，将继续尝试后续配置。"
        fi
        echo "------------------------------"
    fi

    if command -v starship &> /dev/null; then
        local configure_preset="Y"
        printf "是否配置 Starship 官方 Preset 主题? (Y/n) "
        if read configure_preset < /dev/tty; then :; else configure_preset="Y"; echo ""; fi
        [[ -z "$configure_preset" ]] && configure_preset="Y"

        if [[ "$configure_preset" =~ ^[Yy]$ ]]; then
            mkdir -p "$HOME/.config"
            echo "▶ 请选择要安装的 Starship 官方 Preset 主题："
            echo "   1) gruvbox-rainbow      (默认，Gruvbox 彩虹分段，需 Nerd Font)"
            echo "   2) catppuccin-powerline (Catppuccin 莫兰迪配色 Powerline 主题)"
            echo "   3) pastel-powerline     (柔和粉彩配色 Powerline 主题)"
            echo "   4) tokyo-night          (Tokyo Night 配色主题)"
            echo "   5) pure-preset          (仿 Pure 极简风格主题)"
            echo "   6) jetpack              (双行紧凑几何火箭极简主题)"
            echo "   7) bracketed-segments   (方括号包裹各模块分段主题)"
            echo "   8) nerd-font-symbols    (丰富 Nerd Font 图标预设)"
            echo "   9) no-runtime-versions  (隐藏各语言运行时版本号)"
            echo "  10) no-empty-icons       (无环境工具时隐藏图标)"
            echo "  11) plain-text-symbols   (纯文本 ASCII 符号，无 Nerd Font)"
            echo "  12) no-nerd-font         (无 Nerd Font 标准符号预设)"
            echo "  13) 保持现有配置 / 跳过"
            printf "请输入序号 (1-13，默认 1): "
            local preset_choice="1"
            if read preset_choice < /dev/tty; then :; else preset_choice="1"; echo ""; fi
            [[ -z "$preset_choice" ]] && preset_choice="1"

            local chosen_preset=""
            case "$preset_choice" in
                1) chosen_preset="gruvbox-rainbow" ;;
                2) chosen_preset="catppuccin-powerline" ;;
                3) chosen_preset="pastel-powerline" ;;
                4) chosen_preset="tokyo-night" ;;
                5) chosen_preset="pure-preset" ;;
                6) chosen_preset="jetpack" ;;
                7) chosen_preset="bracketed-segments" ;;
                8) chosen_preset="nerd-font-symbols" ;;
                9) chosen_preset="no-runtime-versions" ;;
                10) chosen_preset="no-empty-icons" ;;
                11) chosen_preset="plain-text-symbols" ;;
                12) chosen_preset="no-nerd-font" ;;
                13)
                    echo "⏭ 保持现有主配置 ~/.config/starship.toml"
                    ;;
                *)
                    echo "⚠ 无效输入，默认应用 gruvbox-rainbow"
                    chosen_preset="gruvbox-rainbow"
                    ;;
            esac

            if [[ -n "$chosen_preset" ]]; then
                echo "▶ 正在应用官方 Preset: $chosen_preset -> ~/.config/starship.toml"
                if starship preset "$chosen_preset" -o "$HOME/.config/starship.toml" --force 2>/dev/null; then
                    echo "✔ 主配置已成功写入: $chosen_preset"
                else
                    echo "⚠ starship preset 命令执行失败，尝试获取本地仓库/远程模板..."
                    get_config_file ".config/starship.toml" "$HOME/.config/starship.toml"
                fi
            fi
            echo "------------------------------"

            echo "▶ 是否配置无 Nerd 字体环境的兼容主题 (用于 VNC、Web 控制台、TTY 等)？"
            echo "   1) plain-text-symbols (默认，纯文本 ASCII 符号，开箱即用 0 乱码)"
            echo "   2) no-nerd-font       (使用标准 Unicode/Emoji 代替 Nerd Font)"
            echo "   3) 跳过 / 不配置"
            printf "请输入序号 (1-3，默认 1): "
            local fallback_preset_choice="1"
            if read fallback_preset_choice < /dev/tty; then :; else fallback_preset_choice="1"; echo ""; fi
            [[ -z "$fallback_preset_choice" ]] && fallback_preset_choice="1"

            case "$fallback_preset_choice" in
                1)
                    echo "▶ 正在生成无 Nerd 字体官方主题: plain-text-symbols -> ~/.config/starship-plain.toml"
                    if starship preset plain-text-symbols -o "$HOME/.config/starship-plain.toml" --force; then
                        echo "✔ 已配置无 Nerd 字体兼容主题: plain-text-symbols"
                    else
                        echo "⚠ 生成 plain-text-symbols 兼容主题失败，尝试从仓库源获取..."
                        get_config_file ".config/starship-plain.toml" "$HOME/.config/starship-plain.toml" 2>/dev/null || true
                    fi
                    ;;
                2)
                    echo "▶ 正在生成无 Nerd 字体官方主题: no-nerd-font -> ~/.config/starship-plain.toml"
                    if starship preset no-nerd-font -o "$HOME/.config/starship-plain.toml" --force; then
                        echo "✔ 已配置无 Nerd 字体兼容主题: no-nerd-font"
                    else
                        echo "⚠ 生成 no-nerd-font 兼容主题失败。"
                    fi
                    ;;
                *)
                    echo "⏭ 跳过无 Nerd 字体兼容主题配置。"
                    ;;
            esac
        fi
    else
        echo "⏭ 未安装 Starship，跳过主题配置。"
    fi
    echo "------------------------------"
}

# --- 安装编程字体（支持多款常见字体与 Nerd 版本可选） ---
install_single_font_pack() {
    local font_id="$1"
    local use_nerd="${2:-true}"
    local font_dir="$3"

    local font_label="" font_url="" repo="" asset_regex=""
    case "$font_id" in
        jetbrains-maple-mono)
            font_label="JetBrains Maple Mono"
            if [[ "$use_nerd" == true ]]; then
                font_url="https://github.com/SpaceTimee/Fusion-JetBrainsMapleMono/releases/latest/download/JetBrainsMapleMono-NF-XX-XX-XX.zip"
            else
                font_url="https://github.com/SpaceTimee/Fusion-JetBrainsMapleMono/releases/latest/download/JetBrainsMapleMono-XX-XX-XX-XX.zip"
            fi
            ;;
        jetbrains-mono)
            font_label="JetBrains Mono"
            if [[ "$use_nerd" == true ]]; then
                font_url="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.zip"
            else
                repo="JetBrains/JetBrainsMono"
                asset_regex='JetBrainsMono-[^/"]+\.zip$'
            fi
            ;;
        openmono)
            font_label="OpenMono"
            repo="anomalyco/openmono"
            if [[ "$use_nerd" == true ]]; then
                asset_regex='OpenMonoNerd-[^/"]+\.zip$'
            else
                asset_regex='OpenMono-[0-9][^/"]*\.zip$'
            fi
            ;;
        maple-mono)
            font_label="Maple Mono"
            repo="subframe7536/maple-font"
            if [[ "$use_nerd" == true ]]; then
                asset_regex='MapleMono-NF-CN(-unhinted)?\.zip$'
            else
                asset_regex='MapleMono-CN(-unhinted)?\.zip$'
            fi
            ;;
        fira-code)
            font_label="Fira Code"
            if [[ "$use_nerd" == true ]]; then
                font_url="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/FiraCode.zip"
            else
                repo="tonsky/FiraCode"
                asset_regex='Fira_Code_v[^/"]+\.zip$'
            fi
            ;;
        cascadia-code)
            font_label="Cascadia Code"
            if [[ "$use_nerd" == true ]]; then
                font_url="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/CascadiaCode.zip"
            else
                repo="microsoft/cascadia-code"
                asset_regex='CascadiaCode-[^/"]+\.zip$'
            fi
            ;;
        hack)
            font_label="Hack"
            if [[ "$use_nerd" == true ]]; then
                font_url="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Hack.zip"
            else
                repo="source-foundry/Hack"
                asset_regex='Hack-v[^/"]+-ttf\.zip$'
            fi
            ;;
        *)
            return 1
            ;;
    esac

    local variant_desc="标准版"
    [[ "$use_nerd" == true ]] && variant_desc="Nerd Font 版"
    echo "▶ 准备安装 $font_label ($variant_desc)..."

    if [[ -z "$font_url" && -n "$repo" ]]; then
        font_url=$(resolve_github_release_asset "$repo" "$asset_regex" true || true)
        if [[ -z "$font_url" && "$font_id" == "maple-mono" ]]; then
            local fallback_regex='MapleMono-TTF(-unhinted)?\.zip$'
            [[ "$use_nerd" == true ]] && fallback_regex='MapleMono-NF(-unhinted)?\.zip$'
            font_url=$(resolve_github_release_asset "$repo" "$fallback_regex" true || true)
        fi
    fi

    if [[ -z "$font_url" ]]; then
        echo "⚠ 未能解析 $font_label 的 GitHub 最新 Release 下载链接，跳过该字体。"
        return 1
    fi

    local font_temp
    font_temp=$(mktemp -d)
    TEMP_FILES+=("$font_temp")

    local download_font_url
    download_font_url=$(apply_gh_proxy "$font_url")
    echo "   下载地址: $download_font_url"

    if ! curl -fsSL --connect-timeout 5 -m 60 "$download_font_url" -o "$font_temp/font.zip" 2>/dev/null; then
        if [[ "$download_font_url" != "$font_url" ]]; then
            echo "⚠ 加速节点下载失败，尝试直连 GitHub 下载..."
            curl -fsSL --connect-timeout 5 -m 60 "$font_url" -o "$font_temp/font.zip" 2>/dev/null || true
        fi
    fi

    if [[ -s "$font_temp/font.zip" ]]; then
        unzip -qo "$font_temp/font.zip" -d "$font_temp/unzipped" 2>/dev/null || true
        local static_fonts=()
        while IFS= read -r -d '' fp; do
            static_fonts+=("$fp")
        done < <(find "$font_temp/unzipped" -type f \( -name "*.ttf" -o -name "*.otf" \) ! -path "*/variable/*" ! -path "*/web/*" ! -path "*/woff2/*" ! -iname "*Variable*" -print0 2>/dev/null)

        if [[ ${#static_fonts[@]} -eq 0 ]]; then
            while IFS= read -r -d '' fp; do
                static_fonts+=("$fp")
            done < <(find "$font_temp/unzipped" -type f \( -name "*.ttf" -o -name "*.otf" \) -print0 2>/dev/null)
        fi

        if [[ ${#static_fonts[@]} -gt 0 ]]; then
            for fp in "${static_fonts[@]}"; do
                cp -f "$fp" "$font_dir/"
            done
            echo "✔ $font_label ($variant_desc) 安装成功 (共 ${#static_fonts[@]} 个字体文件)。"
        else
            echo "⚠ $font_label 压缩包中未发现可用 .ttf/.otf 文件。"
        fi
    else
        echo "⚠ 下载 $font_label 失败，跳过。"
    fi
    rm -rf "$font_temp"
}

run_fonts() {
    local ask_install="${1:-true}"
    local install_fonts="Y"
    if [[ "$ask_install" == true ]]; then
        install_fonts="N"
        printf "是否安装编程字体 (默认 JetBrains Maple Mono，含 JetBrains Mono / OpenMono 等可选)? (y/N) "
        if read install_fonts < /dev/tty; then :; else install_fonts="N"; echo ""; fi
    fi

    if [[ ! "$install_fonts" =~ ^[Yy]$ ]]; then
        echo "⏭ 跳过字体安装。"
        echo "------------------------------"
        return 0
    fi

    echo "▶ 请选择要安装的编程字体 (支持空格或逗号多选，直接回车默认安装 1):"
    echo "   1) JetBrains Maple Mono (默认，中英融合推荐)"
    echo "   2) JetBrains Mono       (JetBrains 官方原版)"
    echo "   3) OpenMono             (Anomaly 基于 Iosevka 定制新字体)"
    echo "   4) Maple Mono           (圆角连字，含中文 CN 支持)"
    echo "   5) Fira Code            (经典编程连字字体)"
    echo "   6) Cascadia Code        (Microsoft 现代终端等宽字体)"
    echo "   7) Hack                 (经典高清晰终端字体)"
    echo "   8) 全部安装 (1-7)"
    echo "   0) 跳过"
    printf "请输入字体序号 (默认 1): "

    local font_input="1"
    if read font_input < /dev/tty 2>/dev/null; then :; else font_input="1"; echo ""; fi
    font_input=$(echo "${font_input:-1}" | tr ',' ' ')
    [[ -z "$font_input" ]] && font_input="1"

    local selected_ids=()
    for tok in $font_input; do
        case "$tok" in
            0)
                echo "⏭ 跳过字体安装。"
                echo "------------------------------"
                return 0
                ;;
            1) selected_ids+=("jetbrains-maple-mono") ;;
            2) selected_ids+=("jetbrains-mono") ;;
            3) selected_ids+=("openmono") ;;
            4) selected_ids+=("maple-mono") ;;
            5) selected_ids+=("fira-code") ;;
            6) selected_ids+=("cascadia-code") ;;
            7) selected_ids+=("hack") ;;
            8)
                selected_ids=("jetbrains-maple-mono" "jetbrains-mono" "openmono" "maple-mono" "fira-code" "cascadia-code" "hack")
                break
                ;;
            *)
                echo "⚠ 忽略无效字体编号: $tok"
                ;;
        esac
    done

    if [[ ${#selected_ids[@]} -eq 0 ]]; then
        selected_ids=("jetbrains-maple-mono")
    fi

    local unique_ids=()
    for fid in "${selected_ids[@]}"; do
        if [[ " ${unique_ids[*]} " != *" $fid "* ]]; then
            unique_ids+=("$fid")
        fi
    done

    local nerd_choice="Y"
    printf "是否安装 Nerd Font 图标版本 (推荐用于 Starship / Powerline 终端图标)? (Y/n) "
    if read nerd_choice < /dev/tty 2>/dev/null; then :; else nerd_choice="Y"; echo ""; fi
    [[ -z "$nerd_choice" ]] && nerd_choice="Y"
    local use_nerd=true
    if [[ ! "$nerd_choice" =~ ^[Yy]$ ]]; then
        use_nerd=false
    fi

    ensure_github_proxy
    local font_deps=()
    command -v unzip &>/dev/null || font_deps+=("unzip")
    command -v fc-cache &>/dev/null || font_deps+=("fontconfig")
    command -v curl &>/dev/null || font_deps+=("curl" "ca-certificates")
    if [[ ${#font_deps[@]} -gt 0 ]]; then
        ensure_sudo_ready || true
        ensure_apt_updated
        $SUDO apt-get install -y "${font_deps[@]}" 2>/dev/null || true
    fi

    local font_dir
    if [[ "$IS_MODERN_SYSTEM" == true ]] || [ -d "$HOME/.local/share" ]; then
        font_dir="$HOME/.local/share/fonts"
    else
        font_dir="$HOME/.fonts"
    fi
    mkdir -p "$font_dir"

    for fid in "${unique_ids[@]}"; do
        install_single_font_pack "$fid" "$use_nerd" "$font_dir" || true
    done

    if command -v fc-cache &>/dev/null; then
        echo "▶ 正在刷新字体缓存..."
        fc-cache -f "$font_dir" 2>/dev/null || fc-cache -f 2>/dev/null || true
    fi
    echo "✔ 字体安装流程结束！(安装目录: $font_dir)"
    echo "------------------------------"
}

run_fish_cli_tools() {
    install_apt_package_selection "现代 CLI 工具安装 (Fish)" "ALL" "${FISH_CLI_APT_PKGS[@]}" "SKIP"
    echo "------------------------------"
}

run_fish_aliases() {
    SHELL_RELOAD_HINT=true
    INSTALL_SHELL="fish"
    mkdir -p "$HOME/.config/fish/functions"
    if get_config_file ".config/fish/functions/aliases.fish" "$HOME/.config/fish/functions/aliases.fish"; then
        if command -v nvim &>/dev/null; then
            if ! grep -q 'abbr --add vim nvim' "$HOME/.config/fish/functions/aliases.fish" 2>/dev/null; then
                echo '' >> "$HOME/.config/fish/functions/aliases.fish"
                echo 'if type -q nvim' >> "$HOME/.config/fish/functions/aliases.fish"
                echo '    abbr --add vim nvim' >> "$HOME/.config/fish/functions/aliases.fish"
                echo 'end' >> "$HOME/.config/fish/functions/aliases.fish"
            fi
            echo "✔ 已添加 vim -> nvim 的 fish 缩写"
        fi
        echo "✔ 已更新 ~/.config/fish/functions/aliases.fish"
        echo "ℹ 若当前处于 Fish 会话，可执行: source ~/.config/fish/functions/aliases.fish"
    fi
}

run_fish_config() {
    SHELL_RELOAD_HINT=true
    INSTALL_SHELL="fish"
    local selected_fish_cfg
    selected_fish_cfg=$(select_tools "Fish 配置文件安装" "ALL" "~/.config/fish/config.fish" "~/.config/fish/functions/aliases.fish" "~/.config/fish/fish_plugins" "~/.login_info.sh" "SKIP")

    if [[ "$selected_fish_cfg" == *"SKIP"* ]] || [[ -z "$selected_fish_cfg" ]]; then
        echo "⏭ 跳过 Fish 配置文件安装。"
    else
        echo "▶ 正在配置选中的 Fish 文件..."
        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"config.fish"* ]]; then
            get_config_file ".config/fish/config.fish" "$HOME/.config/fish/config.fish"
            get_config_file ".config/starship-plain.toml" "$HOME/.config/starship-plain.toml" 2>/dev/null || true
            echo "✔ 已安装 ~/.config/fish/config.fish"
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"aliases.fish"* ]]; then
            run_fish_aliases
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"config.fish"* ]]; then
            if ! grep -q 'functions/aliases.fish' "$HOME/.config/fish/config.fish" 2>/dev/null; then
                echo '' >> "$HOME/.config/fish/config.fish"
                echo '    if test -f $HOME/.config/fish/functions/aliases.fish' >> "$HOME/.config/fish/config.fish"
                echo '        source $HOME/.config/fish/functions/aliases.fish' >> "$HOME/.config/fish/config.fish"
                echo '    end' >> "$HOME/.config/fish/config.fish"
                echo "✔ 已补充 fish 启动时加载 aliases.fish"
            fi
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"fish_plugins"* ]]; then
            get_config_file ".config/fish/fish_plugins" "$HOME/.config/fish/fish_plugins"
            echo "✔ 已安装 ~/.config/fish/fish_plugins"
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *".login_info.sh"* ]]; then
            get_config_file ".login_info.sh" "$HOME/.login_info.sh"
            echo "✔ 已安装 ~/.login_info.sh"
        fi

        echo "✔ Fish 选中的配置文件已全部配置完成。"
    fi
    echo "------------------------------"
}

run_omb() {
    local ask_install="${1:-true}"
    SHELL_RELOAD_HINT=true

    local install_omb="Y"
    if [[ "$ask_install" == true ]]; then
        install_omb="N"
        printf "是否安装 Oh My Bash 框架? (y/N) "
        if read install_omb < /dev/tty; then :; else install_omb="N"; echo ""; fi
    fi

    if [[ "$install_omb" =~ ^[Yy]$ ]]; then
        ensure_github_proxy
        local omb_deps=()
        command -v curl &>/dev/null || omb_deps+=("curl")
        command -v git &>/dev/null || omb_deps+=("git")
        if [[ ${#omb_deps[@]} -gt 0 ]]; then
            ensure_apt_updated && $SUDO apt-get install -y "${omb_deps[@]}"
        fi

        echo "▶ 正在安装 Oh My Bash..."
        if [ ! -f "$HOME/.oh-my-bash/oh-my-bash.sh" ]; then
            local raw_omb_url="https://raw.githubusercontent.com/ohmybash/oh-my-bash/master/tools/install.sh"
            local raw_omb_repo="https://github.com/ohmybash/oh-my-bash.git"
            local omb_url
            local omb_repo
            omb_url=$(apply_gh_proxy "$raw_omb_url")
            omb_repo=$(apply_gh_proxy "$raw_omb_repo")

            local temp_omb_sh
            temp_omb_sh=$(mktemp)
            TEMP_FILES+=("$temp_omb_sh")
            local omb_script_ok=false
            if curl -fsSL --connect-timeout 5 -m 15 "$omb_url" -o "$temp_omb_sh" 2>/dev/null && [[ -s "$temp_omb_sh" ]]; then
                omb_script_ok=true
            elif [[ "$omb_url" != "$raw_omb_url" ]] && curl -fsSL --connect-timeout 5 -m 15 "$raw_omb_url" -o "$temp_omb_sh" 2>/dev/null && [[ -s "$temp_omb_sh" ]]; then
                echo "⚠ 从加速节点下载 Oh My Bash 安装脚本失败，已回退直连下载。"
                omb_script_ok=true
            fi

            if [[ "$omb_script_ok" == true ]]; then
                if [[ -d "$HOME/.oh-my-bash" ]]; then
                    mv "$HOME/.oh-my-bash" "$HOME/.oh-my-bash.bak.$(date +%Y%m%d_%H%M%S)" 2>/dev/null || true
                fi

                local omb_exec=(bash "$temp_omb_sh" --unattended)
                if command -v timeout &>/dev/null; then
                    omb_exec=(timeout 60 bash "$temp_omb_sh" --unattended)
                fi

                if ! OSH="$HOME/.oh-my-bash" OSH_REPOSITORY="$omb_repo" GIT_TERMINAL_PROMPT=0 GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=15 "${omb_exec[@]}"; then
                    if [[ "$omb_repo" != "$raw_omb_repo" ]]; then
                        echo "⚠ 通过加速节点 (${GH_PROXY}) 克隆 Oh My Bash 失败。"
                        if curl -fsSL --connect-timeout 3 -m 5 "https://github.com" >/dev/null 2>&1; then
                            echo "▶ 尝试直连 GitHub 安装 Oh My Bash..."
                            OSH="$HOME/.oh-my-bash" OSH_REPOSITORY="$raw_omb_repo" GIT_TERMINAL_PROMPT=0 GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=15 "${omb_exec[@]}" || true
                        fi
                    fi
                fi
            else
                echo "⚠ 无法下载 Oh My Bash 安装脚本。"
            fi
            rm -f "$temp_omb_sh"

            if [ -f "$HOME/.oh-my-bash/oh-my-bash.sh" ]; then
                echo "✔ Oh My Bash 安装成功！"
            else
                echo "⚠ Oh My Bash 自动安装未能完成，脚本将继续。"
            fi
        else
            echo "✔ Oh My Bash 已经安装，跳过安装。"
        fi

        if [ -f "$HOME/.oh-my-bash/oh-my-bash.sh" ]; then
            echo "▶ 正在配置 Oh My Bash starship 插件..."
            mkdir -p ~/.oh-my-bash/custom/plugins/starship
            cat > ~/.oh-my-bash/custom/plugins/starship/starship.plugin.sh << 'EOF'
#!/bin/bash

# Starship prompt for Oh My Bash
if command -v starship &> /dev/null; then
    if [[ "$TERM" == "xterm-ghostty" ]]; then
        if ! infocmp -a xterm-ghostty &>/dev/null; then
            export TERM=xterm-256color
        fi
    fi

    is_plain_env=false
    if [[ -n "$STARSHIP_PLAIN" && "$STARSHIP_PLAIN" != "0" ]]; then
        is_plain_env=true
    elif [[ "$TERM" =~ ^(linux|dumb|vt100|vt102|vt220|ansi|console)$ ]]; then
        is_plain_env=true
    elif [[ -n "$VNCDESKTOP" || -n "$VNC_PORT" || -n "$VNC_SOCKET" || -n "$XRDP_SESSION" || -n "$XRDP_SOCKET_PATH" ]]; then
        is_plain_env=true
    elif [[ -z "$SSH_CONNECTION" && -z "$SSH_CLIENT" && -z "$SSH_TTY" ]]; then
        if [[ -z "$DISPLAY" && -z "$WAYLAND_DISPLAY" && -z "$VTE_VERSION" ]]; then
            if [[ "$TERM" != "xterm-ghostty" && "$TERM" != "xterm-kitty" && ! "$TERM_PROGRAM" =~ ^(ghostty|kitty|WezTerm|vscode|iTerm\.app)$ ]]; then
                is_plain_env=true
            fi
        fi
    fi

    if [[ "$is_plain_env" == true ]]; then
        if [[ ! -f "$HOME/.config/starship-plain.toml" ]]; then
            starship preset plain-text-symbols -o "$HOME/.config/starship-plain.toml" --force >/dev/null 2>&1 || true
        fi
        if [[ -f "$HOME/.config/starship-plain.toml" ]]; then
            export STARSHIP_CONFIG="$HOME/.config/starship-plain.toml"
        fi
    else
        unset STARSHIP_CONFIG
    fi
    eval "$(starship init bash)"
fi
EOF
            echo "✔ Oh My Bash starship 插件配置完成！"
        fi
    else
        echo "⏭ 跳过 Oh My Bash 安装。"
    fi
    echo "------------------------------"
}

run_bash_cli_tools() {
    install_apt_package_selection "现代 CLI 工具安装 (Bash)" "ALL" "${BASH_CLI_APT_PKGS[@]}" "SKIP"
    echo "------------------------------"
}

run_bash_aliases() {
    SHELL_RELOAD_HINT=true
    INSTALL_SHELL="bash"
    if get_config_file ".aliases" "$HOME/.aliases"; then
        if command -v nvim &>/dev/null; then
            if ! grep -q "alias vim='nvim'" "$HOME/.aliases" 2>/dev/null; then
                echo "alias vim='nvim'" >> "$HOME/.aliases"
            fi
            echo "✔ 已添加 alias vim='nvim' 到 ~/.aliases"
        fi
        echo "✔ 已更新 ~/.aliases"
        echo "ℹ 若当前处于 Bash 会话，可执行: source ~/.aliases"
    fi
}

run_bash_config() {
    SHELL_RELOAD_HINT=true
    INSTALL_SHELL="bash"
    local selected_bash_cfg
    selected_bash_cfg=$(select_tools "Bash 配置文件安装" "ALL" "~/.bashrc" "~/.aliases" "~/.login_info.sh" "SKIP")

    if [[ "$selected_bash_cfg" == *"SKIP"* ]] || [[ -z "$selected_bash_cfg" ]]; then
        echo "⏭ 跳过 Bash 配置文件安装。"
    else
        echo "▶ 正在配置选中的 Bash 文件..."
        if [[ "$selected_bash_cfg" == *"ALL"* || "$selected_bash_cfg" == *".bashrc"* ]]; then
            get_config_file ".bashrc" "$HOME/.bashrc"
            get_config_file ".config/starship-plain.toml" "$HOME/.config/starship-plain.toml" 2>/dev/null || true
            echo "✔ 已安装 ~/.bashrc"
        fi

        if [[ "$selected_bash_cfg" == *"ALL"* || "$selected_bash_cfg" == *".aliases"* ]]; then
            run_bash_aliases
        fi

        if [[ "$selected_bash_cfg" == *"ALL"* || "$selected_bash_cfg" == *".login_info.sh"* ]]; then
            get_config_file ".login_info.sh" "$HOME/.login_info.sh"
            echo "✔ 已安装 ~/.login_info.sh"
        fi

        echo "✔ Bash 选中的配置文件已全部配置完成。"
    fi
    echo "------------------------------"
}

# --- 安装 Mise ---
run_mise() {
    local ask_install="${1:-true}"
    SHELL_RELOAD_HINT=true

    local install_mise="Y"
    if [[ "$ask_install" == true ]]; then
        install_mise="N"
        printf "是否安装 Mise (开发环境工具版本管理器)? (y/N) "
        if read install_mise < /dev/tty; then :; else install_mise="N"; echo ""; fi
    fi

    if [[ "$install_mise" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        if command -v mise &>/dev/null; then
            echo "✔ mise 已安装，跳过 apt 安装。"
        else
            echo "▶ 正在通过 apt 安装 mise..."
            ensure_apt_updated && $SUDO apt-get install -y gpg curl ca-certificates
            $SUDO install -dm 755 /etc/apt/keyrings
            curl -fSs https://mise.jdx.dev/gpg-key.pub | gpg --dearmor | $SUDO tee /etc/apt/keyrings/mise-archive-keyring.gpg > /dev/null
            echo "deb [signed-by=/etc/apt/keyrings/mise-archive-keyring.gpg arch=amd64,arm64,armhf] https://mise.jdx.dev/deb stable main" | $SUDO tee /etc/apt/sources.list.d/mise.list > /dev/null
            $SUDO apt-get update -y
            $SUDO apt-get install -y mise
        fi

        if [[ "$INSTALL_SHELL" == "bash" ]] || [[ -f "$HOME/.bashrc" ]]; then
            if [[ -f "$HOME/.bashrc" ]] && ! grep -q 'mise activate' "$HOME/.bashrc" 2>/dev/null; then
                echo '' >> "$HOME/.bashrc"
                echo '# Mise' >> "$HOME/.bashrc"
                echo 'eval "$(mise activate bash)"' >> "$HOME/.bashrc"
                echo "✔ 已配置 Bash Mise"
            fi
        fi

        if [[ "$INSTALL_SHELL" == "fish" ]] || [[ -f "$HOME/.config/fish/config.fish" ]]; then
            local fish_config="$HOME/.config/fish/config.fish"
            if [[ -f "$fish_config" ]] && ! grep -q 'mise activate' "$fish_config" 2>/dev/null; then
                cat >> "$fish_config" << 'FISHEOF'

# Mise
if type -q mise
    mise activate fish | source
end
FISHEOF
                echo "✔ 已配置 Fish Mise"
            fi
        fi

        echo "✔ Mise 安装完成！"

        echo "▶ 选择要安装的 Node.js 版本："
        echo "  1) 最新 LTS 版本（推荐）"
        echo "  2) 指定版本号"
        echo "  3) 跳过"
        printf "请选择 (1/2/3，默认 3): "
        local node_choice="3"
        if read node_choice < /dev/tty; then :; else node_choice="3"; echo ""; fi

        local node_version=""
        case "$node_choice" in
            1)
                node_version="lts"
                ;;
            2)
                printf "请输入版本号（如 20、22.0.0）: "
                local node_version_input=""
                if read node_version_input < /dev/tty; then :; else node_version_input=""; echo ""; fi
                if [[ -z "$node_version_input" ]]; then
                    echo "⚠ 未输入版本号，跳过 Node.js 安装。"
                else
                    node_version="$node_version_input"
                fi
                ;;
            *)
                echo "⏭ 跳过 Node.js 安装。"
                ;;
        esac

        if [[ -n "$node_version" ]]; then
            eval "$(mise activate bash)" 2>/dev/null || true

            if [[ "$node_version" == "lts" ]]; then
                echo "▶ 正在使用 mise 安装 Node.js lts..."
                mise use --global node@lts
            else
                echo "▶ 正在使用 mise 安装 Node.js $node_version..."
                mise use --global "node@$node_version"
            fi

            if command -v node &>/dev/null || mise exec -- node -v &>/dev/null; then
                echo "✔ Node.js 安装完成！"
            else
                echo "⚠ Node.js 安装可能失败，跳过 pnpm 安装。"
                node_version=""
            fi
        fi

        if [[ -n "$node_version" ]]; then
            local install_pnpm="N"
            printf "是否安装 pnpm? (y/N) "
            if read install_pnpm < /dev/tty; then :; else install_pnpm="N"; echo ""; fi

            if [[ "$install_pnpm" =~ ^[Yy]$ ]]; then
                echo "▶ 正在使用 mise 安装 pnpm..."
                mise use --global pnpm@latest
                echo "✔ pnpm 安装完成！"
            else
                echo "⏭ 跳过 pnpm 安装。"
            fi
        fi
    else
        echo "⏭ 跳过 Mise 安装。"
    fi
    echo "------------------------------"
}

# --- 安装与配置 deb-get ---
run_deb_get() {
    local ask_install="${1:-true}"
    echo "=== deb-get 配置 ==="
    local install_deb_get="Y"
    if [[ "$ask_install" == true ]]; then
        install_deb_get="N"
        printf "是否安装 deb-get (Debian / Ubuntu 专属第三方软件包管理器)? (y/N) "
        if read install_deb_get < /dev/tty; then :; else install_deb_get="N"; echo ""; fi
    fi

    if [[ "$install_deb_get" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        if command -v deb-get &>/dev/null; then
            echo "✔ deb-get 已安装: $(deb-get version 2>/dev/null | head -n1)"
        else
            ensure_github_proxy
            echo "▶ 正在安装 deb-get 依赖包 (curl, lsb-release, distro-info-data)..."
            ensure_apt_updated
            $SUDO apt-get install -y curl lsb-release distro-info-data distro-info 2>/dev/null || \
            $SUDO apt-get install -y curl lsb-release distro-info-data 2>/dev/null || \
            $SUDO apt-get install -y curl lsb-release

            if [ ! -f /usr/share/distro-info/debian.csv ]; then
                $SUDO mkdir -p /usr/share/distro-info
                $SUDO tee /usr/share/distro-info/debian.csv > /dev/null << 'DEBINFOEOF'
version,codename,series,created,release,eol,eol-lts,eol-elts
11,Bullseye,bullseye,2019-07-06,2021-08-14,2024-08-14,2026-08-31,2031-06-30
12,Bookworm,bookworm,2021-08-14,2023-06-10,2026-07-11,2028-06-30,2033-06-30
13,Trixie,trixie,2023-06-10,2025-08-09,2028-08-09,2030-06-30,2035-06-30
14,Forky,forky,2025-08-09,,,,
DEBINFOEOF
            elif ! grep -q 'trixie' /usr/share/distro-info/debian.csv 2>/dev/null; then
                echo '13,Trixie,trixie,2023-06-10,2025-08-09,2028-08-09,2030-06-30,2035-06-30' | $SUDO tee -a /usr/share/distro-info/debian.csv > /dev/null
            fi

            local deb_get_raw_url="https://raw.githubusercontent.com/wimpysworld/deb-get/main/deb-get"
            local deb_get_url
            deb_get_url=$(apply_gh_proxy "$deb_get_raw_url")

            local temp_deb_get
            temp_deb_get=$(mktemp)
            TEMP_FILES+=("$temp_deb_get")

            echo "▶ 正在下载 deb-get 安装脚本..."
            if curl -fsSL --connect-timeout 5 -m 15 "$deb_get_url" -o "$temp_deb_get" 2>/dev/null || \
               curl -fsSL --connect-timeout 5 -m 15 "$deb_get_raw_url" -o "$temp_deb_get" 2>/dev/null; then
                if [[ -n "$GH_PROXY" ]]; then
                    sed -i "s|https://github.com/|${GH_PROXY}https://github.com/|g" "$temp_deb_get"
                fi
                if $SUDO -E bash "$temp_deb_get" install deb-get; then
                    echo "✔ deb-get 安装成功。"
                else
                    echo "❌ deb-get 安装执行失败。"
                fi
                rm -f "$temp_deb_get" 2>/dev/null || true
            else
                echo "❌ 无法下载 deb-get 安装脚本。"
            fi
        fi

        if command -v deb-get &>/dev/null; then
            local add_eallion_repo="Y"
            printf "是否添加 eallion 的 deb-get 软件源? (Y/n) "
            if read add_eallion_repo < /dev/tty; then :; else add_eallion_repo="Y"; echo ""; fi
            [[ -z "$add_eallion_repo" ]] && add_eallion_repo="Y"

            if [[ "$add_eallion_repo" =~ ^[Yy]$ ]]; then
                echo "▶ 正在添加 eallion 源至 /etc/deb-get/eallion.repo ..."
                $SUDO mkdir -p /etc/deb-get
                echo "https://raw.githubusercontent.com/eallion/deb/main/eallion" | $SUDO tee /etc/deb-get/eallion.repo > /dev/null
                echo "✔ eallion 源已成功添加到 /etc/deb-get/eallion.repo"
            else
                echo "⏭ 跳过添加 eallion 软件源。"
            fi
        fi
    else
        echo "⏭ 跳过 deb-get 安装。"
    fi
    echo "------------------------------"
}

# --- APT 软件源现代化 (DEB822 .sources 格式转换) ---
apply_apt_i386_fix() {
    if dpkg --print-foreign-architectures 2>/dev/null | grep -q 'i386'; then
        echo "▶ 正在优化第三方源架构配置 (指定 Architectures: amd64)..."
        for src_file in /etc/apt/sources.list.d/*.sources; do
            if [[ -f "$src_file" && "$src_file" != */ubuntu.sources* ]]; then
                if ! grep -q '^Architectures:' "$src_file"; then
                    $SUDO sed -i '/^Suites:/a Architectures: amd64' "$src_file" 2>/dev/null || true
                fi
            fi
        done

        echo "▶ 正在安装持久 APT Hook 与修复脚本..."
        if [[ -n "$DOTFILES_DIR" && -f "$DOTFILES_DIR/bin/apt-sources-fix-amd64" ]]; then
            $SUDO cp "$DOTFILES_DIR/bin/apt-sources-fix-amd64" /usr/local/bin/apt-sources-fix-amd64
        else
            $SUDO tee /usr/local/bin/apt-sources-fix-amd64 > /dev/null << 'EOF'
#!/bin/sh
if dpkg --print-foreign-architectures 2>/dev/null | grep -q 'i386'; then
    for f in /etc/apt/sources.list.d/*.sources; do
        if [ -f "$f" ] && [ "$f" != "/etc/apt/sources.list.d/ubuntu.sources" ]; then
            if ! grep -q '^Architectures:' "$f"; then
                sed -i '/^Suites:/a Architectures: amd64' "$f" 2>/dev/null || true
            fi
        fi
    done
fi
EOF
        fi
        $SUDO chmod 755 /usr/local/bin/apt-sources-fix-amd64
        if [[ -n "$DOTFILES_DIR" && -f "$DOTFILES_DIR/etc/apt/apt.conf.d/99-sources-amd64" ]]; then
            $SUDO cp "$DOTFILES_DIR/etc/apt/apt.conf.d/99-sources-amd64" /etc/apt/apt.conf.d/99-sources-amd64
        else
            $SUDO tee /etc/apt/apt.conf.d/99-sources-amd64 > /dev/null << 'EOF'
// 自动为第三方 .sources 文件补齐 amd64 架构，防止 i386 探测告警
APT::Update::Pre-Invoke {
    "/usr/local/bin/apt-sources-fix-amd64 2>/dev/null || true";
};
DPkg::Post-Invoke {
    "/usr/local/bin/apt-sources-fix-amd64 2>/dev/null || true";
};
EOF
        fi
    fi
}

run_apt_modernize() {
    local explicit_mode="${1:-false}"
    if ! command -v apt &>/dev/null; then
        [[ "$explicit_mode" == true ]] && echo "❌ 未检测到 apt 命令。"
        return 0
    fi
    ensure_sudo_ready || return 1

    if apt modernize-sources --assume-no 2>&1 | grep -q 'The following files need modernizing'; then
        echo "=== APT 软件源现代化 (deb822) ==="
        echo "检测到系统中存在旧版 .list 软件源配置 (如 docker, chrome, vscode 等)。"
        local modernize_choice="Y"
        if [[ "$explicit_mode" != true ]]; then
            printf "是否执行 apt modernize-sources 转换为现代化 deb822 (.sources) 格式? (Y/n) "
            if read modernize_choice < /dev/tty; then :; else modernize_choice="Y"; echo ""; fi
            [[ -z "$modernize_choice" ]] && modernize_choice="Y"
        fi

        if [[ "$modernize_choice" =~ ^[Yy]$ ]]; then
            echo "▶ 正在执行 apt modernize-sources 转换软件源..."
            $SUDO apt modernize-sources -y || echo "⚠ 部分软件源转换异常，保持原样。"
            apply_apt_i386_fix
            echo "✔ 软件源已成功转换为现代化 DEB822 (.sources) 格式并优化架构。"
        else
            echo "⏭ 跳过软件源现代化转换。"
        fi
        echo "------------------------------"
    elif [[ "$explicit_mode" == true ]]; then
        echo "=== APT 软件源现代化 (deb822) ==="
        echo "✔ 当前 APT 软件源已为现代化格式或无需转换。"
        apply_apt_i386_fix
        echo "------------------------------"
    fi
}

# --- Git 配置 ---
run_git_config() {
    local ask_install="${1:-true}"
    local install_git_config="Y"
    if [[ "$ask_install" == true ]]; then
        install_git_config="N"
        printf "是否安装 Git 配置 (.gitconfig)? (y/N) "
        if read install_git_config < /dev/tty; then :; else install_git_config="N"; echo ""; fi
    fi

    if [[ "$install_git_config" =~ ^[Yy]$ ]]; then
        if ! command -v git &>/dev/null; then
            echo "▶ 检测到未安装 git，正在自动安装..."
            ensure_apt_updated && $SUDO apt-get install -y git
        fi
        echo "▶ 正在配置 Git 配置..."
        get_config_file ".gitconfig" "$HOME/.gitconfig"

        local existing_git_name existing_git_email existing_git_key
        existing_git_name=$(git config --global user.name 2>/dev/null || true)
        existing_git_email=$(git config --global user.email 2>/dev/null || true)
        existing_git_key=$(git config --global user.signingkey 2>/dev/null || true)

        if [[ "$existing_git_name" =~ (github-actions|bot) ]]; then
            existing_git_name=""
        fi
        if [[ "$existing_git_email" =~ (github-actions|noreply\.github\.com) ]]; then
            existing_git_email=""
        fi

        local default_git_name="${existing_git_name:-github-actions[bot]}"
        local default_git_email="${existing_git_email:-41898282+github-actions[bot]@users.noreply.github.com}"
        local default_git_key="${existing_git_key:-}"

        echo "------------------------------"
        echo "=== Git 用户与提交信息配置 ==="
        echo "你可以自定义 Git 用户名、邮箱及 GPG 签名 Key。"
        echo "若直接回车跳过，将默认使用 GitHub Actions Bot 脱敏信息。"
        echo ""

        printf "请输入 Git 用户名 (user.name，默认: %s): " "$default_git_name"
        local git_name_input=""
        if read git_name_input < /dev/tty 2>/dev/null; then :; else git_name_input=""; echo ""; fi
        git_name_input=$(echo "$git_name_input" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [[ -z "$git_name_input" ]] && git_name_input="$default_git_name"
        git config -f "$HOME/.gitconfig" user.name "$git_name_input"
        echo "✔ Git 用户名已设置为: $git_name_input"

        printf "请输入 Git 邮箱 (user.email，默认: %s): " "$default_git_email"
        local git_email_input=""
        if read git_email_input < /dev/tty 2>/dev/null; then :; else git_email_input=""; echo ""; fi
        git_email_input=$(echo "$git_email_input" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [[ -z "$git_email_input" ]] && git_email_input="$default_git_email"
        git config -f "$HOME/.gitconfig" user.email "$git_email_input"
        echo "✔ Git 邮箱已设置为: $git_email_input"

        if [[ -n "$default_git_key" ]]; then
            printf "请输入 GPG/SSH 签名 Key (user.signingkey，默认: %s): " "$default_git_key"
        else
            printf "请输入 GPG/SSH 签名 Key (user.signingkey，留空则不启用签名): "
        fi
        local git_key_input=""
        if read git_key_input < /dev/tty 2>/dev/null; then :; else git_key_input=""; echo ""; fi
        git_key_input=$(echo "$git_key_input" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [[ -z "$git_key_input" ]] && git_key_input="$default_git_key"

        if [[ -n "$git_key_input" ]]; then
            git config -f "$HOME/.gitconfig" user.signingkey "$git_key_input"
            git config -f "$HOME/.gitconfig" commit.gpgsign true
            git config -f "$HOME/.gitconfig" tag.forcesignannotated true
            echo "✔ 已配置签名 Key 并启用提交签名 (commit.gpgsign=true)"
        else
            git config -f "$HOME/.gitconfig" --unset user.signingkey 2>/dev/null || true
            git config -f "$HOME/.gitconfig" commit.gpgsign false
            git config -f "$HOME/.gitconfig" tag.forcesignannotated false
            echo "✔ 未配置签名 Key，已关闭提交强制签名 (commit.gpgsign=false)"
        fi

        printf "是否添加其他自定义 Git 配置项 (例如 core.editor 等)? (y/N) "
        local custom_git_extra="N"
        if read custom_git_extra < /dev/tty 2>/dev/null; then :; else custom_git_extra="N"; echo ""; fi
        if [[ "$custom_git_extra" =~ ^[Yy]$ ]]; then
            while true; do
                printf "请输入配置键与值 (如 core.editor vim，直接回车结束): "
                local extra_kv=""
                if read extra_kv < /dev/tty 2>/dev/null; then :; else extra_kv=""; echo ""; fi
                extra_kv=$(echo "$extra_kv" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
                [[ -z "$extra_kv" ]] && break
                local ek ev
                read -r ek ev <<< "$extra_kv"
                if [[ -n "$ek" && -n "$ev" ]]; then
                    ev="${ev#\"}"
                    ev="${ev%\"}"
                    ev="${ev#\'}"
                    ev="${ev%\'}"
                    git config -f "$HOME/.gitconfig" "$ek" "$ev"
                    echo "✔ 已设置: $ek = $ev"
                else
                    echo "⚠ 输入格式不正确，请使用: 配置名 配置值"
                fi
            done
        fi

        echo "✔ Git 配置已安装。"
    else
        echo "⏭ 跳过 Git 配置。"
    fi
    echo "------------------------------"
}

# --- Ghostty 配置 ---
run_ghostty_config() {
    local ask_install="${1:-true}"
    local install_ghostty="Y"
    if [[ "$ask_install" == true ]]; then
        install_ghostty="N"
        printf "是否安装 Ghostty 配置? (y/N) "
        if read install_ghostty < /dev/tty; then :; else install_ghostty="N"; echo ""; fi
    fi
    if [[ "$install_ghostty" =~ ^[Yy]$ ]]; then
        echo "▶ 正在下载 Ghostty 配置..."
        mkdir -p "$HOME/.config/ghostty/auto"
        get_config_file ".config/ghostty/config.ghostty" "$HOME/.config/ghostty/config.ghostty"
        get_config_file ".config/ghostty/auto/theme.ghostty" "$HOME/.config/ghostty/auto/theme.ghostty"
        echo "✔ Ghostty 配置已安装。"
    else
        echo "⏭ 跳过 Ghostty 配置。"
    fi
    echo "------------------------------"
}

###
# Docker 与 Docker 用户组配置
###
configure_docker_daemon() {
    if ! command -v docker &> /dev/null && ! [[ "${INSTALL_DOCKER:-N}" =~ ^[Yy]$ ]]; then
        return 0
    fi
    ensure_sudo_ready || return 1

    echo "------------------------------"
    echo "=== Docker Daemon 配置 (/etc/docker/daemon.json) ==="

    if ! command -v jq &>/dev/null && ! command -v python3 &>/dev/null; then
        echo "▶ 正在安装 jq 以安全写入 /etc/docker/daemon.json..."
        ensure_apt_updated && $SUDO apt-get install -y jq
    fi

    local daemon_modified=false
    local temp_daemon_json
    temp_daemon_json=$(mktemp)
    TEMP_FILES+=("$temp_daemon_json")

    if [[ -f /etc/docker/daemon.json ]]; then
        if command -v jq &>/dev/null && $SUDO jq empty /etc/docker/daemon.json 2>/dev/null; then
            $SUDO cp /etc/docker/daemon.json "$temp_daemon_json"
        elif command -v python3 &>/dev/null && $SUDO python3 -c "import json; json.load(open('/etc/docker/daemon.json'))" 2>/dev/null; then
            $SUDO cp /etc/docker/daemon.json "$temp_daemon_json"
        else
            echo "{}" > "$temp_daemon_json"
        fi
    else
        echo "{}" > "$temp_daemon_json"
    fi

    local add_eallion_mirror="N"
    printf "是否将 https://docker.eallion.com 加入 /etc/docker/daemon.json 的 registry-mirrors? (y/N) "
    if read add_eallion_mirror < /dev/tty 2>/dev/null; then :; else add_eallion_mirror="N"; echo ""; fi

    if [[ "$add_eallion_mirror" =~ ^[Yy]$ ]]; then
        local target_mirror="https://docker.eallion.com"
        echo "▶ 正在将 $target_mirror 写入 registry-mirrors..."
        if command -v jq &>/dev/null; then
            local merged_tmp
            merged_tmp=$(mktemp)
            TEMP_FILES+=("$merged_tmp")
            jq --arg m "$target_mirror" '
                .["registry-mirrors"] = (((.["registry-mirrors"] // []) | if type == "array" then . else [] end) + [$m] | unique)
            ' "$temp_daemon_json" > "$merged_tmp"
            mv -f "$merged_tmp" "$temp_daemon_json"
        elif command -v python3 &>/dev/null; then
            python3 -c "
import json
with open('$temp_daemon_json', 'r') as f:
    d = json.load(f)
mirrors = d.get('registry-mirrors')
if not isinstance(mirrors, list):
    mirrors = []
if '$target_mirror' not in mirrors:
    mirrors.append('$target_mirror')
d['registry-mirrors'] = mirrors
with open('$temp_daemon_json', 'w') as f:
    json.dump(d, f, indent=2)
"
        fi
        daemon_modified=true
        echo "✔ 已添加镜像加速: $target_mirror"
    else
        echo "⏭ 跳过添加 docker.eallion.com 镜像加速。"
    fi

    local disable_ipv6="N"
    printf "是否禁用 Docker IPv6 (写入 \"ipv6\": false 与 \"ip6tables\": false)? (y/N) "
    if read disable_ipv6 < /dev/tty 2>/dev/null; then :; else disable_ipv6="N"; echo ""; fi

    if [[ "$disable_ipv6" =~ ^[Yy]$ ]]; then
        if command -v jq &>/dev/null; then
            local merged_tmp
            merged_tmp=$(mktemp)
            TEMP_FILES+=("$merged_tmp")
            jq '.ipv6 = false | .ip6tables = false' "$temp_daemon_json" > "$merged_tmp"
            mv -f "$merged_tmp" "$temp_daemon_json"
        elif command -v python3 &>/dev/null; then
            python3 -c "
import json
with open('$temp_daemon_json', 'r') as f:
    d = json.load(f)
d['ipv6'] = False
d['ip6tables'] = False
with open('$temp_daemon_json', 'w') as f:
    json.dump(d, f, indent=2)
"
        fi
        daemon_modified=true
        echo "✔ 已配置禁用 Docker IPv6 (ipv6=false, ip6tables=false)。"
    else
        echo "⏭ 保持 Docker 默认 IPv6 设置。"
    fi

    if [[ "$daemon_modified" == true ]]; then
        $SUDO mkdir -p /etc/docker
        if [[ -f /etc/docker/daemon.json ]]; then
            $SUDO cp /etc/docker/daemon.json /etc/docker/daemon.json.bak
            echo "✔ 原现有配置已备份至 /etc/docker/daemon.json.bak"
        fi
        $SUDO cp "$temp_daemon_json" /etc/docker/daemon.json
        $SUDO chmod 644 /etc/docker/daemon.json
        echo "✔ /etc/docker/daemon.json 写入成功："
        cat "$temp_daemon_json"

        DOCKER_NEEDS_RESTART=true
        echo "ℹ Docker 配置已更新（将在退出/结束时提示重启命令以使配置生效）。"
    else
        echo "⏭ /etc/docker/daemon.json 未做修改。"
    fi
    rm -f "$temp_daemon_json" 2>/dev/null || true
}

install_docker_via_apt_mirror() {
    local mirror_base="$1"
    local mirror_name="$2"
    local distro_repo="debian"
    [[ "$DISTRO_ID" == "ubuntu" ]] && distro_repo="ubuntu"

    local codename=""
    if [[ -r /etc/os-release ]]; then
        codename=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
    fi
    if [[ -z "$codename" ]] && command -v lsb_release &>/dev/null; then
        codename=$(lsb_release -cs 2>/dev/null || true)
    fi
    if [[ -z "$codename" ]]; then
        echo "❌ 无法识别系统代号 (VERSION_CODENAME)，请尝试使用官方脚本安装。"
        return 1
    fi

    echo "▶ 正在使用 ${mirror_name} 配置 Docker CE APT 源 (${distro_repo}/${codename})..."
    ensure_apt_updated
    $SUDO apt-get install -y ca-certificates curl gnupg
    $SUDO install -m 0755 -d /etc/apt/keyrings

    local gpg_url="${mirror_base%/}/linux/${distro_repo}/gpg"
    if ! curl -fsSL --connect-timeout 5 -m 15 "$gpg_url" | $SUDO gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg; then
        echo "❌ 从 ${mirror_name} 下载 Docker GPG 密钥失败。"
        return 1
    fi
    $SUDO chmod a+r /etc/apt/keyrings/docker.gpg

    local arch
    arch=$(dpkg --print-architecture)
    echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.gpg] ${mirror_base%/}/linux/${distro_repo} ${codename} stable" | \
        $SUDO tee /etc/apt/sources.list.d/docker.list > /dev/null

    $SUDO apt-get update -y
    APT_UPDATED=true
    $SUDO apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

run_docker() {
    local ask_install="${1:-true}"
    echo "=== Docker 安装与配置 ==="
    INSTALL_DOCKER="N"

    if command -v docker &> /dev/null; then
        echo "✔ 检测到 Docker 已安装: $(docker --version 2>/dev/null | head -n1)"
    else
        if [[ "$IS_PVE_LXC" == true ]]; then
            echo "ℹ 提示: 当前处于 PVE LXC 容器环境。"
            echo "  在 PVE LXC 中运行 Docker 需要在 PVE 宿主机开启此容器的 Nesting (嵌套) 与 keyctl。"
        fi

        if [[ "$ask_install" == true ]]; then
            printf "未检测到 Docker，是否安装 Docker? (y/N) "
            if read INSTALL_DOCKER < /dev/tty; then :; else INSTALL_DOCKER="N"; echo ""; fi
        else
            INSTALL_DOCKER="Y"
        fi

        if [[ "$INSTALL_DOCKER" =~ ^[Yy]$ ]]; then
            ensure_sudo_ready || return 1
            ensure_cmd curl || return 1
            echo "▶ 请选择 Docker 安装方式："
            echo "   1) Docker 官方安装脚本 (get.docker.com，默认)"
            echo "   2) 清华大学开源镜像站 (mirrors.tuna.tsinghua.edu.cn/docker-ce)"
            echo "   3) 阿里云镜像站 (mirrors.aliyun.com/docker-ce)"
            echo "   4) 腾讯云镜像站 (mirrors.cloud.tencent.com/docker-ce)"
            echo "   5) 跳过 Docker 安装"
            printf "请输入序号 (1-5，默认 1): "

            local docker_src_choice="1"
            if read docker_src_choice < /dev/tty 2>/dev/null; then :; else docker_src_choice="1"; echo ""; fi
            [[ -z "$docker_src_choice" ]] && docker_src_choice="1"

            case "$docker_src_choice" in
                1)
                    echo "▶ 正在使用 Docker 官方脚本安装..."
                    local temp_docker_sh
                    temp_docker_sh=$(mktemp)
                    TEMP_FILES+=("$temp_docker_sh")
                    if curl -fsSL --connect-timeout 5 -m 20 https://get.docker.com -o "$temp_docker_sh"; then
                        $SUDO sh "$temp_docker_sh" < /dev/null || echo "⚠ Docker 安装脚本执行异常。"
                        rm -f "$temp_docker_sh"
                    else
                        echo "❌ 下载 Docker 官方安装脚本失败。"
                    fi
                    ;;
                2)
                    install_docker_via_apt_mirror "https://mirrors.tuna.tsinghua.edu.cn/docker-ce" "清华大学镜像" || true
                    ;;
                3)
                    install_docker_via_apt_mirror "https://mirrors.aliyun.com/docker-ce" "阿里云镜像" || true
                    ;;
                4)
                    install_docker_via_apt_mirror "https://mirrors.cloud.tencent.com/docker-ce" "腾讯云镜像" || true
                    ;;
                5)
                    echo "⏭ 跳过 Docker 安装。"
                    ;;
                *)
                    echo "⚠ 无效输入，默认使用官方安装脚本。"
                    local temp_docker_sh
                    temp_docker_sh=$(mktemp)
                    TEMP_FILES+=("$temp_docker_sh")
                    if curl -fsSL --connect-timeout 5 -m 20 https://get.docker.com -o "$temp_docker_sh"; then
                        $SUDO sh "$temp_docker_sh" < /dev/null || true
                        rm -f "$temp_docker_sh"
                    fi
                    ;;
            esac

            if command -v docker &> /dev/null; then
                echo "✔ Docker 安装成功: $(docker --version 2>/dev/null | head -n1)"
            else
                echo "⚠ Docker 尚未安装完成。"
            fi
        else
            echo "⏭ 跳过 Docker 安装。"
        fi
    fi

    if command -v docker &> /dev/null; then
        ensure_sudo_ready || return 1
        init_user_context
        if [[ "$TARGET_USER" != "root" ]]; then
            if id -nG "$TARGET_USER" 2>/dev/null | grep -qw "docker"; then
                echo "✔ 用户 $TARGET_USER 已在 docker 用户组中。"
            else
                printf "是否添加用户 %s 到 docker 用户组 (免 sudo 运行 docker)? (y/N) " "$TARGET_USER"
                if read ADD_DOCKER_GRP < /dev/tty; then :; else ADD_DOCKER_GRP="N"; echo ""; fi

                if [[ "$ADD_DOCKER_GRP" =~ ^[Yy]$ ]]; then
                    if ! getent group docker > /dev/null 2>&1; then
                        echo "▶ 创建 docker 用户组..."
                        $SUDO groupadd docker
                    fi
                    echo "▶ 添加用户 $TARGET_USER 到 docker 组..."
                    $SUDO usermod -aG docker "$TARGET_USER"
                    echo "✔ 用户 $TARGET_USER 已成功添加到 docker 组 (注销并重新登录终端后生效)。"
                else
                    echo "⏭ 跳过添加 docker 用户组。"
                fi
            fi
        else
            echo "ℹ 当前为 root 用户，无需配置普通用户 docker 组免 sudo。"
        fi
        configure_docker_daemon
    fi
    echo "------------------------------"
}

###
# SSH 配置（仅适用于 VPS 环境）
###
run_ssh() {
    local ask_install="${1:-true}"
    local configure_ssh="Y"
    if [[ "$ask_install" == true ]]; then
        configure_ssh="N"
        printf "是否配置 SSH 服务 (仅在 VPS 环境推荐配置)? (y/N) "
        if read configure_ssh < /dev/tty; then :; else configure_ssh="N"; echo ""; fi
    fi

    if [[ "$configure_ssh" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        init_user_context
        echo "▶ 开始配置 SSH 服务..."

        $SUDO systemctl enable ssh 2>/dev/null || $SUDO systemctl enable sshd 2>/dev/null || true

        echo "▶ 系统版本: $DISTRO_NAME $DISTRO_VERSION"

        echo "请选择 SSH 端口配置方式:"
        echo "  1) 输入自定义端口"
        echo "  2) 使用 50000 以上的随机端口"
        printf "请选择 (1/2): "
        local port_choice="2"
        if read port_choice < /dev/tty; then :; else port_choice="2"; echo ""; fi

        case $port_choice in
            1)
                tput cnorm 2>/dev/null || true
                printf "请输入 SSH 端口 (22-65535): "
                read SSH_PORT < /dev/tty
                if ! [[ "$SSH_PORT" =~ ^[0-9]+$ ]] || [ "$SSH_PORT" -lt 22 ] || [ "$SSH_PORT" -gt 65535 ]; then
                    echo "❌ 无效端口，使用默认端口 22"
                    SSH_PORT=22
                fi
                ;;
            2)
                SSH_PORT=$((50000 + RANDOM % 15536))
                echo "▶ 随机生成端口: $SSH_PORT"
                ;;
            *)
                SSH_PORT=$((50000 + RANDOM % 15536))
                echo "▶ 默认使用随机端口: $SSH_PORT"
                ;;
        esac

        local disable_root_ssh="N"
        printf "是否禁用 root 用户直接 SSH 登录? (y/N) "
        if read disable_root_ssh < /dev/tty; then :; else disable_root_ssh="N"; echo ""; fi

        local disable_password_auth="N"
        printf "是否禁止密码登录 (推荐使用密钥登录)? (y/N) "
        if read disable_password_auth < /dev/tty; then :; else disable_password_auth="N"; echo ""; fi

        local ssh_key_content=""
        echo ""
        echo "请选择 SSH 公钥配置方式:"
        echo "  1) 从 GitHub 导入公钥"
        echo "  2) 本机生成公钥私钥对 (生成后需备份私钥)"
        echo "  3) 手动粘贴公钥"
        echo "  4) 跳过公钥配置"
        tput cnorm 2>/dev/null || true
        printf "请选择 (1/2/3/4，默认 4): "
        local ssh_key_choice="4"
        if read ssh_key_choice < /dev/tty; then :; else ssh_key_choice="4"; echo ""; fi

        case "$ssh_key_choice" in
            1)
                echo "▶ 方式一：从 GitHub 导入公钥"
                ensure_github_proxy
                if ! command -v curl &>/dev/null; then
                    ensure_apt_updated && $SUDO apt-get install -y curl
                fi
                tput cnorm 2>/dev/null || true
                printf "请输入 GitHub 用户名: "
                local github_username=""
                read -r github_username < /dev/tty
                if [[ -z "$github_username" ]]; then
                    echo "❌ GitHub 用户名不能为空，跳过公钥配置。"
                else
                    local gh_keys_url="https://github.com/${github_username}.keys"
                    local proxied_gh_keys_url
                    proxied_gh_keys_url=$(apply_gh_proxy "$gh_keys_url")
                    echo "▶ 正在获取 GitHub 公钥 ($proxied_gh_keys_url)..."
                    local gh_keys valid_keys key_count
                    gh_keys=$(curl -fsSL --connect-timeout 5 -m 15 "$proxied_gh_keys_url" 2>/dev/null || curl -fsSL --connect-timeout 5 -m 15 "$gh_keys_url" 2>/dev/null || true)
                    valid_keys=$(echo "$gh_keys" | grep -E '^(ssh-(rsa|ed25519)|ecdsa-|sk-)' || true)
                    if [[ -n "$valid_keys" ]]; then
                        key_count=$(echo "$valid_keys" | grep -c -E '^(ssh-(rsa|ed25519)|ecdsa-|sk-)')
                        echo "✔ 成功从 GitHub 获取到 $key_count 个有效公钥。"
                        ssh_key_content="$valid_keys"
                    else
                        echo "❌ 未能在 GitHub 上找到用户 $github_username 的有效公钥。"
                    fi
                fi
                ;;
            2)
                echo "▶ 方式二：生成公钥与私钥对"
                local temp_key_dir key_path key_comment
                temp_key_dir=$(mktemp -d)
                TEMP_FILES+=("$temp_key_dir")
                key_path="$temp_key_dir/id_ed25519"
                key_comment="${TARGET_USER}@$(hostname)-$(date +%Y%m%d)"
                if ssh-keygen -t ed25519 -C "$key_comment" -N "" -f "$key_path" > /dev/null 2>&1; then
                    ssh_key_content=$(cat "${key_path}.pub")
                    echo ""
                    echo "============================================================"
                    echo "⚠️  私钥已生成！请务必立即复制并保存以下私钥："
                    echo "   （将其保存至本地计算机，例如 ~/.ssh/id_ed25519，权限设为 600）"
                    echo "============================================================"
                    cat "$key_path"
                    echo "============================================================"
                    echo ""
                    tput cnorm 2>/dev/null || true
                    printf "请确认已备份私钥后按回车键继续...: "
                    read -r _ < /dev/tty
                    shred -u "$key_path" 2>/dev/null || rm -f "$key_path"
                    rm -rf "$temp_key_dir"
                    echo "✔ 私钥备份确认完成，公钥已就绪。"
                else
                    echo "❌ 密钥对生成失败。"
                fi
                ;;
            3)
                echo "▶ 方式三：手动粘贴公钥"
                echo "提示: 公钥以 ssh-ed25519, ssh-rsa, ecdsa-* 等开头"
                tput cnorm 2>/dev/null || true
                printf "SSH 公钥: "
                local ssh_key_input=""
                read -r ssh_key_input < /dev/tty
                if [[ -z "$ssh_key_input" ]] || ! [[ "$ssh_key_input" =~ ^(ssh-rsa|ssh-ed25519|ecdsa-|sk-) ]]; then
                    echo "❌ 无效的 SSH 公钥格式，跳过公钥配置。"
                else
                    ssh_key_content="$ssh_key_input"
                    echo "✔ 公钥录入成功。"
                fi
                ;;
            *)
                echo "⏭ 跳过公钥配置。"
                ;;
        esac

        if [[ -n "$ssh_key_content" ]]; then
            echo "▶ 写入公钥并设置目录与文件权限..."
            local target_users_list=()
            if [[ "$EUID" -eq 0 ]]; then
                target_users_list+=("root")
                if [[ -n "$USERNAME" && "$USERNAME" != "root" ]]; then
                    target_users_list+=("$USERNAME")
                fi
            else
                target_users_list+=("$CURRENT_USER")
                if [[ "$disable_root_ssh" != "Y" && "$disable_root_ssh" != "y" ]]; then
                    target_users_list+=("root")
                fi
            fi

            for u in "${target_users_list[@]}"; do
                local u_home=""
                if [[ "$u" == "root" ]]; then
                    u_home="/root"
                else
                    u_home=$(eval echo "~$u")
                fi

                if [[ -d "$u_home" ]]; then
                    $SUDO mkdir -p "$u_home/.ssh"
                    local auth_keys="$u_home/.ssh/authorized_keys"

                    if ! $SUDO test -f "$auth_keys"; then
                        $SUDO touch "$auth_keys"
                    fi

                    while IFS= read -r key_line; do
                        [[ -z "$key_line" ]] && continue
                        if ! $SUDO grep -Fxq "$key_line" "$auth_keys" 2>/dev/null; then
                            echo "$key_line" | $SUDO tee -a "$auth_keys" > /dev/null
                        fi
                    done <<< "$ssh_key_content"

                    $SUDO chmod 700 "$u_home/.ssh"
                    $SUDO chmod 600 "$auth_keys"
                    if [[ "$u" != "root" ]]; then
                        $SUDO chown -R "$u:$u" "$u_home/.ssh"
                    else
                        $SUDO chown -R root:root "$u_home/.ssh"
                    fi
                    echo "✔ 用户 $u: ~/.ssh (权限 700) 与 authorized_keys (权限 600) 设置完成"
                fi
            done
        else
            if [[ "$disable_password_auth" =~ ^[Yy]$ ]]; then
                echo "⚠️  警告: 未配置任何有效 SSH 公钥！为防止锁在服务器外，自动保持密码登录开启。"
                disable_password_auth="N"
            fi
        fi

        local use_sshd_config_d=false
        if [ -d /etc/ssh/sshd_config.d ] || [[ "$IS_MODERN_SYSTEM" == true ]] || grep -q 'Include /etc/ssh/sshd_config.d/' /etc/ssh/sshd_config 2>/dev/null; then
            use_sshd_config_d=true
        fi

        if [[ "$use_sshd_config_d" == true ]]; then
            echo "▶ 使用现代化配置方式 (/etc/ssh/sshd_config.d/)..."
            $SUDO mkdir -p /etc/ssh/sshd_config.d

            local config_file="/etc/ssh/sshd_config.d/99-custom.conf"
            cat << EOF | $SUDO tee "$config_file" > /dev/null
# Custom SSH configuration added by dotfiles setup
Port $SSH_PORT
AcceptEnv LANG LC_* TERM_PROGRAM COLORTERM
EOF

            if [[ "$disable_root_ssh" =~ ^[Yy]$ ]]; then
                echo "PermitRootLogin no" | $SUDO tee -a "$config_file" > /dev/null
            fi

            if [[ "$disable_password_auth" =~ ^[Yy]$ ]]; then
                cat << EOF | $SUDO tee -a "$config_file" > /dev/null
PasswordAuthentication no
PubkeyAuthentication yes
EOF
            fi

            $SUDO chmod 644 "$config_file"

            if [ -f /etc/ssh/sshd_config ] && ! grep -q 'Include /etc/ssh/sshd_config.d/\*.conf' /etc/ssh/sshd_config; then
                echo "Include /etc/ssh/sshd_config.d/*.conf" | $SUDO tee -a /etc/ssh/sshd_config > /dev/null
            fi
        else
            echo "▶ 使用传统配置方式 (直接修改 /etc/ssh/sshd_config)..."
            local sshd_config="/etc/ssh/sshd_config"
            $SUDO cp "$sshd_config" "${sshd_config}.bak.$(date +%Y%m%d_%H%M%S)"

            $SUDO sed -i "s/^#*Port .*/Port $SSH_PORT/" "$sshd_config"
            if ! grep -q "^Port $SSH_PORT" "$sshd_config"; then
                echo "Port $SSH_PORT" | $SUDO tee -a "$sshd_config" > /dev/null
            fi

            if [[ "$disable_root_ssh" =~ ^[Yy]$ ]]; then
                $SUDO sed -i 's/^#*PermitRootLogin .*/PermitRootLogin no/' "$sshd_config"
            fi

            if [[ "$disable_password_auth" =~ ^[Yy]$ ]]; then
                $SUDO sed -i 's/^#*PasswordAuthentication .*/PasswordAuthentication no/' "$sshd_config"
                $SUDO sed -i 's/^#*PubkeyAuthentication .*/PubkeyAuthentication yes/' "$sshd_config"
            fi
        fi

        if systemctl is-active --quiet ssh.socket 2>/dev/null || systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
            echo "▶ 检测到 systemd ssh.socket 机制，配置 socket 监听端口..."
            $SUDO mkdir -p /etc/systemd/system/ssh.socket.d
            cat << EOF | $SUDO tee /etc/systemd/system/ssh.socket.d/listen.conf > /dev/null
[Socket]
ListenStream=
ListenStream=$SSH_PORT
EOF
        fi

        SSH_NEEDS_RESTART=true
        SSH_RESTART_PORT="$SSH_PORT"

        echo "------------------------------"
        echo "✔ SSH 配置文件已写入完成！"
        echo "🔧 配置详情:"
        echo "   • SSH 端口: $SSH_PORT"
        if [[ "$disable_root_ssh" =~ ^[Yy]$ ]]; then
            echo "   • Root 登录: 已禁用"
        else
            echo "   • Root 登录: 已启用"
        fi
        if [[ "$disable_password_auth" =~ ^[Yy]$ ]]; then
            echo "   • 密码登录: 已禁用 (仅密钥登录)"
        else
            echo "   • 密码登录: 已启用"
        fi
        echo ""
        echo "ℹ 提示: 脚本在配置过程中未重启 SSH 服务以保证当前会话安全。"
        echo "   稍后脚本结束时将提供重启命令；请在重启后新开窗口验证连接。"
    else
        echo "⏭ 跳过 SSH 配置。"
    fi
    echo "------------------------------"
}

###
# 防火墙和安全工具配置
###
run_ufw() {
    local ask_install="${1:-true}"
    local install_ufw="Y"
    if [[ "$ask_install" == true ]]; then
        install_ufw="N"
        printf "是否安装并配置 UFW 防火墙? (y/N) "
        if read install_ufw < /dev/tty; then :; else install_ufw="N"; echo ""; fi
    fi

    if [[ "$install_ufw" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        if [[ "$IS_PVE_LXC" == true ]]; then
            echo "ℹ 检测到当前处于 PVE LXC 容器环境。"
            if ! $SUDO iptables -L -n &>/dev/null; then
                echo "⚠ 当前容器环境未检测到可用的内核 iptables/netfilter 模块。"
                echo "  在非特权 LXC 容器中强制启用 UFW 可能会导致启动失败或网络中断。"
                echo "  推荐直接在 PVE 宿主机或 PVE 管理界面的防火墙规则中进行防护。"
                local force_ufw="N"
                printf "是否仍要尝试在容器内配置 UFW? (y/N) "
                if read force_ufw < /dev/tty; then :; else force_ufw="N"; echo ""; fi
                if ! [[ "$force_ufw" =~ ^[Yy]$ ]]; then
                    install_ufw="N"
                    echo "⏭ 已针对 PVE LXC 环境安全跳过 UFW。"
                fi
            fi
        fi
    fi

    if [[ "$install_ufw" =~ ^[Yy]$ ]]; then
        if command -v ufw &>/dev/null; then
            echo "✔ UFW 已安装，跳过安装。"
        else
            echo "▶ 正在安装 UFW..."
            ensure_apt_updated && $SUDO apt-get install -y ufw
        fi

        echo "▶ 配置 UFW 默认入站与出站策略..."
        $SUDO ufw default deny incoming
        $SUDO ufw default allow outgoing

        local ssh_rule_port="${SSH_PORT:-$(detect_existing_ssh_port)}"
        [[ -z "$ssh_rule_port" ]] && ssh_rule_port="22"
        echo "▶ 选择要开放的常用默认入站端口："
        local common_ufw_options=("ALL" "$ssh_rule_port (SSH)" "80 (HTTP)" "443 (HTTPS)" "587 (SMTP Submission)" "465 (SMTPS)" "SKIP")
        local selected_ufw_ports
        selected_ufw_ports=$(select_tools "常用入站端口规则选择" "${common_ufw_options[@]}")

        if [[ "$selected_ufw_ports" == *"SKIP"* ]] || [[ -z "$selected_ufw_ports" ]]; then
            echo "⏭ 跳过默认常用端口规则配置。"
        else
            local ports_to_allow=()
            if [[ "$selected_ufw_ports" == *"ALL"* ]]; then
                ports_to_allow=("$ssh_rule_port" "80" "443" "587" "465")
            else
                for item in $selected_ufw_ports; do
                    if [[ "$item" != "ALL"* && "$item" != "SKIP"* ]]; then
                        local p_num
                        p_num=$(echo "$item" | grep -oE '^[0-9]+')
                        [[ -n "$p_num" ]] && ports_to_allow+=("$p_num")
                    fi
                done
            fi

            for port in "${ports_to_allow[@]}"; do
                $SUDO ufw allow "$port"/tcp >/dev/null 2>&1 || true
                echo "✔ 已放行端口: $port/tcp"
            done
        fi

        local add_custom_ports="N"
        printf "是否添加其他自定义开放端口 (例如 8080, 3000-4000/udp)? (y/N) "
        if read add_custom_ports < /dev/tty 2>/dev/null; then :; else add_custom_ports="N"; echo ""; fi
        if [[ "$add_custom_ports" =~ ^[Yy]$ ]]; then
            while true; do
                printf "请输入要放行的端口或服务 (如 8080 或 8080/tcp，直接回车结束): "
                local custom_port_input=""
                if read custom_port_input < /dev/tty 2>/dev/null; then :; else custom_port_input=""; echo ""; fi
                custom_port_input=$(echo "$custom_port_input" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
                [[ -z "$custom_port_input" ]] && break
                for cp in $custom_port_input; do
                    echo "▶ 正在放行自定义端口: $cp ..."
                    $SUDO ufw allow "$cp" || echo "⚠ 放行端口 $cp 失败，请检查端口格式。"
                done
            done
        fi

        $SUDO ufw --force enable || echo "⚠ UFW 启用出现警告，请检查内核模块支持"
        echo "✔ UFW 防火墙已配置完成并启用。"
        echo "   • 默认策略: 禁止所有入站流量，允许所有出站流量"
    else
        echo "⏭ 跳过 UFW 安装。"
    fi
    echo "------------------------------"
}

run_ufw_docker() {
    local ask_install="${1:-true}"
    local install_ufw_docker="Y"
    if [[ "$ask_install" == true ]]; then
        install_ufw_docker="N"
        printf "是否安装 UFW Docker 集成 (ufw-docker)? (y/N) "
        if read install_ufw_docker < /dev/tty; then :; else install_ufw_docker="N"; echo ""; fi
    fi

    if [[ "$install_ufw_docker" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        if ! command -v docker &> /dev/null; then
            echo "⏭ 未检测到 Docker，跳过 UFW Docker 安装。"
        else
            ensure_github_proxy
            if ! command -v curl &>/dev/null && ! command -v wget &>/dev/null; then
                ensure_apt_updated && $SUDO apt-get install -y curl
            fi
            echo "▶ 正在安装 UFW Docker..."

            local raw_ufw_docker_url="https://github.com/chaifeng/ufw-docker/raw/master/ufw-docker"
            local ufw_docker_url
            ufw_docker_url=$(apply_gh_proxy "$raw_ufw_docker_url")
            if ! $SUDO curl -fsSL --connect-timeout 5 -m 15 "$ufw_docker_url" -o /usr/local/bin/ufw-docker 2>/dev/null; then
                if ! $SUDO wget -qO /usr/local/bin/ufw-docker "$ufw_docker_url" 2>/dev/null; then
                    $SUDO curl -fsSL --connect-timeout 5 -m 15 "$raw_ufw_docker_url" -o /usr/local/bin/ufw-docker 2>/dev/null || $SUDO wget -qO /usr/local/bin/ufw-docker "$raw_ufw_docker_url" 2>/dev/null || true
                fi
            fi
            $SUDO chmod +x /usr/local/bin/ufw-docker

            if $SUDO grep -q "# ufw-docker" /etc/ufw/after.rules 2>/dev/null; then
                echo "⏭ UFW Docker 规则已存在，跳过添加。"
            else
                echo "▶ 添加 UFW Docker 规则..."
                cat << 'EOF' | $SUDO tee -a /etc/ufw/after.rules > /dev/null

# ufw-docker
*filter
:ufw-user-forward - [0:0]
:DOCKER-USER - [0:0]
-A DOCKER-USER -j UFW-USER-FORWARD
-A UFW-USER-FORWARD -j RETURN -s 10.0.0.0/8
-A UFW-USER-FORWARD -j RETURN -s 172.16.0.0/12
-A UFW-USER-FORWARD -j RETURN -s 192.168.0.0/16
-A UFW-USER-FORWARD -p tcp -d 127.0.0.1 --dport 2375 -j RETURN
-A UFW-USER-FORWARD -p tcp -d 127.0.0.1 --dport 2376 -j RETURN
COMMIT
EOF
            fi

            UFW_NEEDS_RELOAD=true

            echo "✔ UFW Docker 已安装"
            echo "   • 用法: ufw-docker allow <service_name>"
            echo "   • 示例: ufw-docker allow nginx"
        fi
    else
        echo "⏭ 跳过 UFW Docker 安装。"
    fi
    echo "------------------------------"
}

run_fail2ban() {
    local ask_install="${1:-true}"
    echo "=== Fail2ban 配置 ==="
    local install_fail2ban="Y"
    if [[ "$ask_install" == true ]]; then
        install_fail2ban="N"
        printf "是否安装 Fail2ban (SSH 暴力破解防护)? (y/N) "
        if read install_fail2ban < /dev/tty; then :; else install_fail2ban="N"; echo ""; fi
    fi

    if [[ "$install_fail2ban" =~ ^[Yy]$ ]]; then
        ensure_sudo_ready || return 1
        if [[ "$IS_PVE_LXC" == true ]]; then
            if ! $SUDO iptables -L -n &>/dev/null; then
                echo "⚠ 提示: 当前 PVE LXC 容器环境受限，Fail2ban 在无内核 netfilter 权限时将无法生效。"
            fi
        fi

        if command -v fail2ban-client &>/dev/null; then
            echo "✔ Fail2ban 已安装，跳过安装。"
        else
            echo "▶ 正在安装 Fail2ban..."
            ensure_apt_updated
            $SUDO apt-get install -y fail2ban python3-systemd 2>/dev/null || $SUDO apt-get install -y fail2ban
        fi

        echo "▶ 配置 Fail2ban..."

        local fail2ban_backend_conf=""
        if [ ! -f /var/log/auth.log ]; then
            fail2ban_backend_conf="backend = systemd"
        else
            fail2ban_backend_conf="logpath = /var/log/auth.log"
        fi

        local fail2ban_port="${SSH_PORT:-$(detect_existing_ssh_port)}"
        [[ -z "$fail2ban_port" ]] && fail2ban_port="ssh"

        cat << EOF | $SUDO tee /etc/fail2ban/fail2ban.local > /dev/null
[DEFAULT]
loglevel = INFO
EOF

        cat << EOF | $SUDO tee /etc/fail2ban/jail.local > /dev/null
[DEFAULT]
loglevel = INFO
# 禁用时间（秒）: 30 分钟
bantime = 1800
# 检查间隔（秒）
findtime = 600
# 在 findtime 内最大失败次数
maxretry = 5

[sshd]
enabled = true
port = $fail2ban_port
$fail2ban_backend_conf
maxretry = 5
bantime = 1800
findtime = 600

[sshd-ddos]
enabled = true
port = $fail2ban_port
$fail2ban_backend_conf
maxretry = 10
bantime = 600
findtime = 600
action = %(action_)s
EOF

        $SUDO systemctl enable fail2ban 2>/dev/null || true
        FAIL2BAN_NEEDS_RESTART=true

        echo "✔ Fail2ban 已配置完成 (日志等级: INFO)"
        echo "   • 监控端口: $fail2ban_port"
        echo "   • 禁用时间: 30 分钟"
        echo "   • 最大失败次数: 5 次 (30 分钟内)"
        echo "   • DDoS 防护: 最多 10 次失败后禁用 10 分钟"
        echo ""
        echo "📋 常用命令:"
        echo "   • 查看 fail2ban 状态: sudo fail2ban-client status"
        echo "   • 查看 sshd 监狱: sudo fail2ban-client status sshd"
        echo "   • 手动解封 IP: sudo fail2ban-client set sshd unbanip <IP>"
    else
        echo "⏭ 跳过 Fail2ban 安装。"
    fi
    echo "------------------------------"
}

print_completion_summary() {
    echo "=== 配置完成！==="

    if [[ -z "$CALLER_SHELL" ]]; then
        detect_caller_shell
    fi

    if [[ "$SHELL_RELOAD_HINT" == true ]]; then
        local target_hint_shell="${INSTALL_SHELL:-$CALLER_SHELL}"
        local default_login_shell=""
        if command -v getent &>/dev/null; then
            default_login_shell=$(getent passwd "${CURRENT_USER:-$(whoami)}" 2>/dev/null | awk -F: '{print $NF}')
        elif [ -f /etc/passwd ]; then
            default_login_shell=$(grep "^${CURRENT_USER:-$(whoami)}:" /etc/passwd 2>/dev/null | awk -F: '{print $NF}')
        fi
        default_login_shell=$(basename "${default_login_shell:-unknown}")

        if [[ "$target_hint_shell" == "fish" || "$target_hint_shell" == "bash" ]]; then
            echo "请重启你的终端或运行以下命令以应用所有更改："
            echo ""

            if [[ "$target_hint_shell" == "fish" ]]; then
                if [[ "$CALLER_SHELL" == "fish" ]]; then
                    echo "  source ~/.config/fish/config.fish"
                    echo ""
                    echo "（或者运行 exec fish 完全重载会话）"
                else
                    echo "  exec fish"
                fi

                if [[ "$default_login_shell" != "fish" ]]; then
                    echo ""
                    echo "提示：如果你想让 Fish 成为默认登录 Shell，请运行（免密）："
                    echo "  sudo chsh -s \$(which fish) \$USER"
                fi
            else
                if [[ "$CALLER_SHELL" == "bash" ]]; then
                    echo "  source ~/.bashrc"
                    echo ""
                    echo "（或者运行 exec bash 完全重载会话）"
                else
                    echo "  exec bash"
                fi

                if [[ "$default_login_shell" != "bash" ]]; then
                    echo ""
                    echo "提示：如果你想让 Bash 成为默认登录 Shell，请运行（免密）："
                    echo "  sudo chsh -s \$(which bash) \$USER"
                fi
            fi
        fi
    fi

    if [[ "$ADD_DOCKER_GRP" =~ ^[Yy]$ ]]; then
        echo ""
        echo "提示：你刚刚将用户添加到了 docker 用户组，若要免 sudo 运行 docker，需注销重登或运行："
        echo "  newgrp docker"
    fi

    local restart_commands=()
    if [[ "$DOCKER_NEEDS_RESTART" == true ]]; then
        restart_commands+=("sudo systemctl daemon-reload && sudo systemctl restart docker")
    fi
    if [[ "$SSH_NEEDS_RESTART" == true ]]; then
        if systemctl is-active --quiet ssh.socket 2>/dev/null || systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
            restart_commands+=("sudo systemctl daemon-reload && sudo systemctl restart ssh.socket")
        else
            restart_commands+=("sudo systemctl restart ssh 2>/dev/null || sudo systemctl restart sshd")
        fi
    fi
    if [[ "$UFW_NEEDS_RELOAD" == true ]]; then
        restart_commands+=("sudo ufw reload")
    fi
    if [[ "$FAIL2BAN_NEEDS_RESTART" == true ]]; then
        restart_commands+=("sudo systemctl restart fail2ban")
    fi

    if [[ ${#restart_commands[@]} -gt 0 ]]; then
        echo ""
        echo "============================================================"
        echo "服务生效提示 (为保证安全，脚本执行期间未重启以下服务):"
        echo "请在适当时机运行以下命令使配置生效："
        for r_cmd in "${restart_commands[@]}"; do
            echo "  $r_cmd"
        done
        if [[ "$SSH_NEEDS_RESTART" == true ]]; then
            echo ""
            echo "注意: 重启 SSH 服务后，请务必新开终端测试新端口/密钥能否连接："
            echo "  ssh -p ${SSH_RESTART_PORT:-22} $(whoami)@<服务器IP>"
        fi
        echo "============================================================"
    fi

    echo ""
    if [[ "$RUN_FULL" == true && -n "$INSTALL_SHELL" ]]; then
        echo "$INSTALL_SHELL 环境配置完成。"
    elif [[ "$RUN_MENU" == true ]]; then
        echo "已退出 dot 管理菜单。"
    else
        echo "指定模块配置完成。"
    fi
}

###
# dot 命令自身安装 / 更新 / 卸载 (/usr/local/bin/dot)
###
_atomic_install_dot_from_file() {
    local src_file="$1"
    if [[ ! -s "$src_file" ]]; then
        echo "❌ 源文件为空，取消安装 dot。"
        return 1
    fi
    if ! bash -n "$src_file" 2>/dev/null || ! grep -q 'run_dot_menu' "$src_file" 2>/dev/null; then
        echo "❌ 脚本完整性或语法校验失败，已中止安装/升级 dot。"
        return 1
    fi
    ensure_sudo_ready || return 1
    local staged="${DOT_BIN_PATH}.tmp.$$"
    if $SUDO cp -f "$src_file" "$staged" && $SUDO chmod 755 "$staged" && $SUDO mv -f "$staged" "$DOT_BIN_PATH"; then
        return 0
    fi
    $SUDO rm -f "$staged" 2>/dev/null || true
    return 1
}

_download_latest_setup_to() {
    local out_file="$1"
    ensure_cmd curl || return 1
    ensure_ca_certificates || true

    local primary=""
    if [[ -n "$ONLINE_RAW_BASE_URL" ]]; then
        primary="${ONLINE_RAW_BASE_URL%/}/setup.sh"
    elif [[ -n "$RAW_BASE_ARG" ]]; then
        local cand
        cand=$(detect_raw_candidate)
        primary="${cand%/}/setup.sh"
    fi

    local candidates=()
    [[ -n "$primary" ]] && candidates+=("$primary")
    candidates+=("$(apply_gh_proxy "${GH_MAIN_RAW}/setup.sh")" "${GH_MAIN_RAW}/setup.sh" "${CNB_MAIN_RAW}/setup.sh")

    for url in "${candidates[@]}"; do
        [[ -z "$url" ]] && continue
        echo "▶ 尝试获取最新脚本: $url"
        if curl -fsSL --connect-timeout 5 -m 20 "$url" -o "$out_file" 2>/dev/null && \
           [[ -s "$out_file" ]] && bash -n "$out_file" 2>/dev/null && grep -q 'run_dot_menu' "$out_file" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

install_dot_binary() {
    echo "=== 安装 / 修复全局命令 dot ==="
    local tmp_src=""
    tmp_src=$(mktemp)
    TEMP_FILES+=("$tmp_src")

    if [[ -n "$DOTFILES_DIR" && -f "$DOTFILES_DIR/setup.sh" ]]; then
        cp -f "$DOTFILES_DIR/setup.sh" "$tmp_src"
        echo "▶ 使用本地仓库源文件: $DOTFILES_DIR/setup.sh"
    elif [[ -f "${BASH_SOURCE[0]:-}" && "${BASH_SOURCE[0]}" != "$DOT_BIN_PATH" && "${BASH_SOURCE[0]}" != /dev/fd/* && "${BASH_SOURCE[0]}" != /proc/* && -s "${BASH_SOURCE[0]}" ]]; then
        cp -f "${BASH_SOURCE[0]}" "$tmp_src"
        echo "▶ 使用当前脚本源文件: ${BASH_SOURCE[0]}"
    else
        echo "▶ 正在从在线源下载 setup.sh 以安装 dot..."
        if ! _download_latest_setup_to "$tmp_src"; then
            echo "❌ 下载 setup.sh 失败，无法安装 dot。"
            return 1
        fi
    fi

    if _atomic_install_dot_from_file "$tmp_src"; then
        echo "✔ dot 已安装到 $DOT_BIN_PATH，现在可在任意目录直接输入 'dot' 使用。"
    else
        echo "❌ 安装 dot 到 $DOT_BIN_PATH 失败。"
        return 1
    fi
}

run_dot_update() {
    echo "=== 升级 dot 命令 ==="
    DOT_SELF_REPLACED=false
    local tmp_new
    tmp_new=$(mktemp)
    TEMP_FILES+=("$tmp_new")

    local used_local=false
    if [[ "$FORCE_LOCAL" == true && -n "$DOTFILES_DIR" && -f "$DOTFILES_DIR/setup.sh" ]]; then
        cp -f "$DOTFILES_DIR/setup.sh" "$tmp_new"
        used_local=true
    elif [[ -f "$DOTFILES_REPO_FILE" ]]; then
        local saved_repo
        saved_repo=$(cat "$DOTFILES_REPO_FILE" 2>/dev/null || true)
        if is_valid_repo_dir "$saved_repo" && [[ -d "$saved_repo/.git" ]] && command -v git &>/dev/null; then
            printf "检测到本地仓库 (%s)，是否先 git pull 并从本地仓库升级 dot? (Y/n) " "$saved_repo"
            local sync_local="Y"
            if read sync_local < /dev/tty 2>/dev/null; then :; else sync_local="Y"; echo ""; fi
            [[ -z "$sync_local" ]] && sync_local="Y"
            if [[ "$sync_local" =~ ^[Yy]$ ]]; then
                git -C "$saved_repo" pull --ff-only || echo "⚠ git pull 失败，将使用当前本地文件或远程源。"
                cp -f "$saved_repo/setup.sh" "$tmp_new"
                used_local=true
            fi
        fi
    fi

    if [[ "$used_local" != true ]]; then
        if ! _download_latest_setup_to "$tmp_new"; then
            echo "❌ 无法下载最新 dot 脚本。"
            return 1
        fi
    fi

    if [[ -f "$DOT_BIN_PATH" ]] && command -v sha256sum &>/dev/null; then
        local cur_sha new_sha
        cur_sha=$(sha256sum "$DOT_BIN_PATH" 2>/dev/null | awk '{print $1}')
        new_sha=$(sha256sum "$tmp_new" 2>/dev/null | awk '{print $1}')
        if [[ -n "$cur_sha" && "$cur_sha" == "$new_sha" ]]; then
            echo "✔ 当前 dot 已是最新版本 ($DOT_BIN_PATH)。"
            return 0
        fi
    fi

    if _atomic_install_dot_from_file "$tmp_new"; then
        DOT_SELF_REPLACED=true
        echo "✔ dot 已成功升级 ($DOT_BIN_PATH)！"
    else
        echo "❌ dot 升级失败。"
        return 1
    fi
}

run_dot_remove() {
    echo "=== 卸载 dot 命令 ==="
    if [[ ! -e "$DOT_BIN_PATH" ]]; then
        echo "ℹ 未检测到 $DOT_BIN_PATH，无需卸载。"
        return 0
    fi

    printf "确定要卸载全局命令 %s 吗 (不会删除 ~/.bashrc / ~/.config/fish 等配置)? (y/N) " "$DOT_BIN_PATH"
    local confirm_rm="N"
    if read confirm_rm < /dev/tty 2>/dev/null; then :; else confirm_rm="N"; echo ""; fi
    if [[ ! "$confirm_rm" =~ ^[Yy]$ ]]; then
        echo "⏭ 已取消卸载。"
        return 0
    fi

    ensure_sudo_ready || return 1
    if $SUDO rm -f "$DOT_BIN_PATH"; then
        echo "✔ 已卸载 $DOT_BIN_PATH（个人 dotfiles 配置文件与备份目录已保留）。"
    else
        echo "❌ 卸载失败，请检查权限。"
        return 1
    fi
}

###
# 完整新机器首次初始化流程
###
run_full_setup() {
    echo "=== 正在开始完整初始化配置 ($INSTALL_SHELL) ==="
    echo "▶ 操作系统: $DISTRO_NAME $DISTRO_VERSION"
    echo "▶ 运行环境: $ENV_DESC"
    echo "▶ 配置来源: $( [[ "$INSTALL_MODE" == "local" ]] && echo "本地仓库 ($DOTFILES_DIR)" || echo "在线远程" )"
    echo "------------------------------"
    cd ~
    echo "------------------------------"

    run_backup true

    if [[ ! -x "$DOT_BIN_PATH" ]]; then
        local install_dot_full="Y"
        printf "是否同时安装全局命令 dot (%s)，方便日后随时管理配置? (Y/n) " "$DOT_BIN_PATH"
        if read install_dot_full < /dev/tty 2>/dev/null; then :; else install_dot_full="Y"; echo ""; fi
        [[ -z "$install_dot_full" ]] && install_dot_full="Y"
        if [[ "$install_dot_full" =~ ^[Yy]$ ]]; then
            install_dot_binary || true
        fi
        echo "------------------------------"
    fi

    select_github_proxy
    run_apt_packages "full"
    run_starship true
    run_fonts true

    if [[ "$INSTALL_SHELL" == "fish" ]]; then
        echo "=== 开始安装 FISH 配置 ==="
        run_fish_config
        install_fisher_plugins
        echo "------------------------------"
    else
        echo "=== 开始安装 BASH 配置 ==="
        run_omb true
        run_bash_config
    fi

    run_mise true
    run_deb_get true
    run_apt_modernize false
    echo "▶ 正在配置其他配置文件..."
    run_git_config true
    run_ghostty_config true
    run_docker true
    run_ssh true
    echo "▶ 安全工具配置..."
    run_ufw true
    run_ufw_docker true
    run_fail2ban true
    print_completion_summary
}

###
# dot 聚合子菜单
###
_menu_pause() {
    echo ""
    printf "按回车键返回上一级菜单..."
    read -r _ < /dev/tty 2>/dev/null || true
}

menu_package_extensions() {
    while true; do
        echo "------------------------------"
        echo "=== 包管理与运行时扩展 ==="
        echo "   1) 执行 APT 软件源 DEB822 (.sources) 转换与 i386 修复"
        echo "   2) 安装与配置 deb-get (含 eallion 软件源选项)"
        echo "   3) 安装与配置 Mise (及可选 Node.js / pnpm)"
        echo "   4) 一键顺序执行以上全部"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-4): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_apt_modernize true; _menu_pause ;;
            2) run_deb_get false; _menu_pause ;;
            3) run_mise false; _menu_pause ;;
            4) run_apt_modernize true; run_deb_get false; run_mise false; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_shell_and_aliases() {
    while true; do
        echo "------------------------------"
        echo "=== Shell 配置、Aliases 与插件 (当前目标: $INSTALL_SHELL) ==="
        echo "   1) 仅更新 Bash Aliases (~/.aliases)"
        echo "   2) 仅更新 Fish Aliases (~/.config/fish/functions/aliases.fish)"
        echo "   3) 安装当前目标 Shell ($INSTALL_SHELL) 完整配置段"
        echo "   4) 安装 Bash 配置文件 (.bashrc, .aliases, .login_info.sh)"
        echo "   5) 安装 Fish 配置文件 (config.fish, aliases.fish, fish_plugins, .login_info.sh)"
        echo "   6) 安装 Oh My Bash 与 Starship 插件"
        echo "   7) 安装 Fisher 与 Fish 插件"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-7): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_bash_aliases; _menu_pause ;;
            2) run_fish_aliases; _menu_pause ;;
            3)
                if [[ "$INSTALL_SHELL" == "fish" ]]; then
                    ensure_fish_installed false && { run_fish_config; install_fisher_plugins; }
                else
                    run_omb true
                    run_bash_config
                fi
                _menu_pause
                ;;
            4) run_bash_config; _menu_pause ;;
            5) ensure_fish_installed false && run_fish_config; _menu_pause ;;
            6) run_omb false; _menu_pause ;;
            7) ensure_fish_installed false && install_fisher_plugins; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_desktop_and_git() {
    while true; do
        echo "------------------------------"
        echo "=== 终端美化与个人配置 ==="
        echo "   1) Starship 提示符安装与 Preset 主题配置"
        echo "   2) 安装编程字体 (JetBrains Maple Mono / JetBrains Mono / OpenMono 等)"
        echo "   3) 安装 Ghostty 终端配置文件"
        echo "   4) 安装与交互配置 Git (.gitconfig)"
        echo "   5) 一键顺序执行以上全部"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-5): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_starship false; _menu_pause ;;
            2) run_fonts false; _menu_pause ;;
            3) run_ghostty_config false; _menu_pause ;;
            4) run_git_config false; _menu_pause ;;
            5) run_starship false; run_fonts false; run_ghostty_config false; run_git_config false; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_security() {
    while true; do
        echo "------------------------------"
        echo "=== 服务器安全与防火墙 ==="
        echo "   1) 一键顺序安全加固 (SSH -> UFW -> Fail2ban，自动传递新端口)"
        echo "   2) 仅配置 SSH 服务 (端口、密钥与登录策略)"
        echo "   3) 仅安装与配置 UFW 防火墙"
        echo "   4) 仅安装与配置 ufw-docker 规则"
        echo "   5) 仅安装与配置 Fail2ban (SSH 防爆破)"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-5): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_ssh false; run_ufw false; run_fail2ban false; _menu_pause ;;
            2) run_ssh false; _menu_pause ;;
            3) run_ufw false; _menu_pause ;;
            4) run_ufw_docker false; _menu_pause ;;
            5) run_fail2ban false; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_backup() {
    while true; do
        echo "------------------------------"
        echo "=== 配置文件备份与回滚 ==="
        echo "   1) 立即备份当前配置文件"
        echo "   2) 从最新备份回滚恢复"
        echo "   3) 清除历史备份"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-3): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_backup false; _menu_pause ;;
            2) run_rollback || true; _menu_pause ;;
            3) run_clean_backup || true; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_source_and_proxy() {
    while true; do
        echo "------------------------------"
        echo "=== 来源模式与网络加速设置 ==="
        echo "   当前来源: $( [[ "$INSTALL_MODE" == "local" ]] && echo "本地仓库 ($DOTFILES_DIR)" || echo "在线远程 (${ONLINE_RAW_BASE_URL:-自动探测})" )"
        echo "   当前 GitHub 代理: ${GH_PROXY:-直连 GitHub}"
        echo "   1) 重新选择是否 clone 本地仓库 / 切换远程模式"
        echo "   2) 重新配置 GitHub 加速代理 (可选，绝不强制内网节点)"
        echo "   3) 手动指定在线 Raw 基础源 (GitHub / CNB / 自定义)"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-3): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) INSTALL_MODE="online"; DOTFILES_DIR=""; SOURCE_PROMPTED=false; select_source_mode; _menu_pause ;;
            2) GH_PROXY_CONFIGURED=false; DOTFILES_GH_PROXY=""; select_github_proxy; _menu_pause ;;
            3) ONLINE_RAW_BASE_URL=""; ensure_online_raw_base; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

run_dot_menu() {
    handle_root_and_sudo true false
    select_source_mode
    select_target_shell
    if [[ "$INSTALL_SHELL" == "fish" ]]; then
        ensure_fish_installed false || true
    fi

    cd ~

    while true; do
        local dot_state="未安装"
        [[ -x "$DOT_BIN_PATH" ]] && dot_state="已安装 ($DOT_BIN_PATH)"
        local src_state="在线远程"
        [[ "$INSTALL_MODE" == "local" ]] && src_state="本地 ($DOTFILES_DIR)"

        echo ""
        echo "========================================================================"
        echo "                         Dotfiles 管理菜单 (dot)"
        echo "========================================================================"
        echo "  系统: $DISTRO_NAME $DISTRO_VERSION | 环境: $ENV_DESC"
        echo "  用户: $(whoami) | 目标 Shell: $INSTALL_SHELL | 来源: $src_state"
        echo "  dot 状态: $dot_state"
        echo "------------------------------------------------------------------------"
        echo "  [1]  完整首次全流程配置 (新机器推荐)"
        echo "  [2]  切换当前目标 Shell (当前: $INSTALL_SHELL)"
        echo ""
        echo "  -- 软件与环境安装 --"
        echo "  [3]  APT 软件包安装 (基础工具 / CLI 工具 / Fish)"
        echo "  [4]  包管理与运行时扩展 (APT 源 DEB822 / deb-get / Mise)"
        echo ""
        echo "  -- Shell 与桌面美化 --"
        echo "  [5]  Shell 配置、Aliases 与插件 (更新 Aliases / 主配置 / OMB / Fisher)"
        echo "  [6]  终端美化与个人配置 (Starship / 多款编程字体 / Ghostty / Git)"
        echo ""
        echo "  -- 容器与服务器安全 --"
        echo "  [7]  Docker 安装与 daemon.json 配置 (多安装源 / docker.eallion.com / 禁 IPv6)"
        echo "  [8]  服务器安全加固 (一键 SSH+UFW+Fail2ban / 单项 / ufw-docker)"
        echo ""
        echo "  -- 备份、源与 dot 自管理 --"
        echo "  [9]  配置文件备份与回滚 (备份 / 恢复 / 清除)"
        echo "  [10] 用户与 sudo 权限配置 (--user)"
        echo "  [11] 升级 dot 命令 (--update)"
        echo "  [12] 安装 / 修复 dot 命令到 $DOT_BIN_PATH (--install)"
        echo "  [13] 卸载 dot 命令 (--remove / --uninstall)"
        echo "  [14] 来源模式与 GitHub 加速代理设置"
        echo ""
        echo "  [0]  退出菜单"
        echo "========================================================================"
        printf "请输入操作编号 (0-14): "

        local choice=""
        if read choice < /dev/tty 2>/dev/null; then :; else choice="0"; echo ""; fi

        case "$choice" in
            1)
                RUN_FULL=true
                run_full_setup
                RUN_FULL=false
                _menu_pause
                ;;
            2)
                select_target_shell true
                if [[ "$INSTALL_SHELL" == "fish" ]]; then
                    ensure_fish_installed false || true
                fi
                ;;
            3)
                run_apt_packages "menu"
                _menu_pause
                ;;
            4) menu_package_extensions ;;
            5) menu_shell_and_aliases ;;
            6) menu_desktop_and_git ;;
            7)
                run_docker false
                _menu_pause
                ;;
            8) menu_security ;;
            9) menu_backup ;;
            10)
                handle_root_and_sudo true true
                _menu_pause
                ;;
            11)
                run_dot_update || true
                if [[ "$DOT_SELF_REPLACED" == true && "${BASH_SOURCE[0]}" == "$DOT_BIN_PATH" ]]; then
                    echo "ℹ 已更新 $DOT_BIN_PATH，请重新执行 'dot' 加载最新版本。"
                    return 0
                fi
                _menu_pause
                ;;
            12)
                install_dot_binary || true
                _menu_pause
                ;;
            13)
                run_dot_remove || true
                _menu_pause
                ;;
            14) menu_source_and_proxy ;;
            0|q|Q)
                print_completion_summary
                return 0
                ;;
            *)
                echo "⚠ 无效输入 '$choice'，请输入 0-14。"
                ;;
        esac
    done
}

main() {
    detect_caller_shell

    if [[ "$ACTION_MODE" == "install-dot" ]]; then
        install_dot_binary
        return $?
    elif [[ "$ACTION_MODE" == "update-dot" ]]; then
        run_dot_update
        return $?
    elif [[ "$ACTION_MODE" == "remove-dot" ]]; then
        run_dot_remove
        return $?
    fi

    if [[ "$RUN_MENU" == true ]]; then
        run_dot_menu
        return 0
    fi

    if [[ "$RUN_FULL" == true ]]; then
        handle_root_and_sudo true true
        select_source_mode
        select_target_shell
        ensure_fish_installed true
        run_full_setup
        return 0
    fi

    local needs_sudo=false
    local allow_user_switch=false
    if has_module "user" || has_module "apt" || has_module "basic-tools" || has_module "cli-tools" || has_module "starship" || \
       has_module "fonts" || has_module "fish-section" || has_module "bash-section" || has_module "mise" || \
       has_module "deb-get" || has_module "apt-modernize" || has_module "docker" || has_module "ssh" || \
       has_module "ufw" || has_module "ufw-docker" || has_module "fail2ban"; then
        needs_sudo=true
    fi
    if has_module "omb" && { ! command -v curl &>/dev/null || ! command -v git &>/dev/null; }; then
        needs_sudo=true
    fi
    if has_module "git" && ! command -v git &>/dev/null; then
        needs_sudo=true
    fi
    if has_module "user"; then
        allow_user_switch=true
    fi

    handle_root_and_sudo "$allow_user_switch" "$needs_sudo"

    if has_module "apt" || has_module "cli-tools" || has_module "shell-config" || has_module "aliases"; then
        select_target_shell
    elif [[ -n "$ARG_SHELL" ]]; then
        INSTALL_SHELL="$ARG_SHELL"
    fi

    cd ~

    if has_module "user" && [[ ${#MOD_SELECTED[@]} -eq 1 ]]; then
        echo "✔ 用户与 sudo 检查处理完成。"
        return 0
    fi

    if has_module "backup"; then
        run_backup false
    fi

    if has_module "fish-section"; then
        INSTALL_SHELL="fish"
        ensure_fish_installed true
    fi

    if has_module "apt"; then
        run_apt_packages "menu"
    else
        if has_module "basic-tools"; then
            run_basic_tools
        fi

        if has_module "cli-tools"; then
            if [[ "$INSTALL_SHELL" == "fish" ]]; then
                run_fish_cli_tools
            else
                run_bash_cli_tools
            fi
        fi
    fi

    if has_module "starship"; then
        run_starship false
    fi

    if has_module "fonts"; then
        run_fonts false
    fi

    if has_module "omb"; then
        run_omb false
    elif has_module "bash-section"; then
        run_omb true
    fi

    if has_module "bash-section"; then
        if ! has_module "apt" && ! has_module "cli-tools"; then
            run_bash_cli_tools
        fi
        run_bash_config
    elif has_module "bash-config" || { has_module "shell-config" && [[ "$INSTALL_SHELL" == "bash" ]]; }; then
        run_bash_config
    elif has_module "bash-aliases" || { has_module "aliases" && [[ "$INSTALL_SHELL" == "bash" ]]; }; then
        run_bash_aliases
    fi

    if has_module "fish-section"; then
        if ! has_module "apt" && ! has_module "cli-tools"; then
            run_fish_cli_tools
        fi
        run_fish_config
        install_fisher_plugins
        echo "------------------------------"
    else
        if has_module "fish-config" || { has_module "shell-config" && [[ "$INSTALL_SHELL" == "fish" ]]; }; then
            run_fish_config
        elif has_module "fish-aliases" || { has_module "aliases" && [[ "$INSTALL_SHELL" == "fish" ]]; }; then
            run_fish_aliases
        fi

        if has_module "fisher"; then
            install_fisher_plugins
            echo "------------------------------"
        fi
    fi

    if has_module "mise"; then
        run_mise false
    fi

    if has_module "deb-get"; then
        run_deb_get false
    fi

    if has_module "apt-modernize"; then
        run_apt_modernize true
    fi

    if has_module "git"; then
        run_git_config false
    fi

    if has_module "ghostty"; then
        run_ghostty_config false
    fi

    if has_module "docker"; then
        run_docker false
    fi

    if has_module "ssh"; then
        run_ssh false
    fi

    if has_module "ufw"; then
        run_ufw false
    fi

    if has_module "ufw-docker"; then
        run_ufw_docker false
    fi

    if has_module "fail2ban"; then
        run_fail2ban false
    fi

    print_completion_summary
}

main
