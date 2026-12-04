#!/bin/bash
#
# 自适应 Shell 环境配置脚本，支持 bash 和 fish，支持全流程及按模块参数单独执行
# 注意：本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版
#
set -e

TEMP_FILES=()
cleanup_temp() {
    for f in "${TEMP_FILES[@]}"; do
        rm -f "$f" 2>/dev/null
    done
}
trap cleanup_temp EXIT

# 服务待重启标记（保证所有配置过程中不主动重启服务，推迟至脚本末尾提示）
DOCKER_NEEDS_RESTART=false
SSH_NEEDS_RESTART=false
SSH_RESTART_PORT=""
UFW_NEEDS_RELOAD=false
FAIL2BAN_NEEDS_RESTART=false
APT_UPDATED=false
GH_PROXY_CONFIGURED=false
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
)

is_installed() {
    local pkg="$1"
    local cmd="${PKG_CMD_MAP[$pkg]:-$pkg}"

    command -v "$cmd" &>/dev/null || dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"
}

ensure_apt_updated() {
    if [[ "$APT_UPDATED" == false ]]; then
        echo "▶ 正在更新包管理器索引..."
        $SUDO apt-get update -y
        APT_UPDATED=true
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
用法: setup.sh [Shell] [模块参数...] [选项...]
      ./install.sh [Shell] [模块参数...] [选项...]

不带模块参数运行（或仅传入 bash / fish）将执行完整交互式配置流程；
传入一个或多个模块参数时，仅执行指定的配置片段（支持自由组合）。

Shell 目标:
  bash               指定目标 Shell 为 bash（单独使用时跑完整流程）
  fish               指定目标 Shell 为 fish（单独使用时跑完整流程）

通用与维护参数:
  -h, --help         显示本帮助信息并退出
  -r, --rollback     从最新备份恢复配置文件
  -c, --clean-backup 清除历史配置备份
  --all              显式运行完整配置流程
  --gh-proxy <URL>   指定 GitHub 加速前缀（传入 none 表示直连并跳过询问）
  --raw-base <URL>   指定在线安装源（支持 URL、github、cnb）
  --local, local     强制使用本地仓库模式

独立功能模块参数（可单个使用，也可组合使用）:
  --user, --sudo     仅检查/创建普通用户并配置 sudo 免密权限
  --backup           仅备份当前已有配置文件
  --basic-tools      仅安装基础工具 (curl, wget, git, jq, neovim 等)
  --cli-tools        仅安装目标 Shell 对应的现代 CLI 工具
  --tools            同时运行基础工具与现代 CLI 工具安装
  --starship         仅安装/更新 Starship 并配置主题 Preset
  --fonts            仅安装 JetBrains Maple Mono 字体
  --bash             仅运行 Bash 配置段 (Oh My Bash + CLI 工具 + Bash 配置文件)
  --fish             仅运行 Fish 配置段 (安装 Fish + CLI 工具 + Fish 配置 + Fisher)
  --bash-config      仅安装 Bash 配置文件 (.bashrc, .aliases, .login_info.sh)
  --fish-config      仅安装 Fish 配置文件 (config.fish, aliases.fish, fish_plugins, .login_info.sh)
  --shell-config     仅安装当前/指定目标 Shell 的配置文件
  --omb, --oh-my-bash 仅安装 Oh My Bash 与其 Starship 插件
  --fisher           仅安装 Fisher 与 Fish 插件
  --mise             仅安装与配置 Mise（及可选 Node.js / pnpm）
  --deb-get          仅安装与配置 deb-get（含 eallion 软件源选项）
  --apt-modernize, --apt-sources
                     仅执行 APT 软件源 DEB822 (.sources) 转换与 i386 架构修复
  --git              仅安装并交互配置 .gitconfig
  --ghostty          仅安装 Ghostty 配置文件
  --docker           仅安装 Docker、配置 docker 用户组与 /etc/docker/daemon.json
  --ssh              仅配置 SSH 服务（端口、登录安全策略与公钥）
  --ufw              仅安装与配置 UFW 防火墙
  --ufw-docker       仅安装与配置 ufw-docker 规则
  --fail2ban         仅安装与配置 Fail2ban (SSH 暴力破解防护)

示例:
  ./setup.sh --fail2ban
  ./setup.sh --ssh --ufw --fail2ban
  ./setup.sh --docker --ufw-docker
  ./setup.sh --starship --gh-proxy https://github.eallion.com/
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
        exit 1
    fi

    echo "=== 配置回滚 ==="
    echo "可用备份:"
    ls -1 "$backup_dir" 2>/dev/null | sort -r | head -10
    echo ""

    local latest_backup
    latest_backup=$(ls -1 "$backup_dir" 2>/dev/null | sort -r | head -1)
    if [[ -z "$latest_backup" ]]; then
        echo "❌ 未找到任何备份。"
        exit 1
    fi

    printf "使用最新备份 '%s' 进行回滚? (y/N) " "$latest_backup"
    local confirm_rollback="N"
    if read confirm_rollback < /dev/tty; then :; else confirm_rollback="N"; echo ""; fi

    if [[ "$confirm_rollback" =~ ^[Yy]$ ]]; then
        local backup_path="$backup_dir/$latest_backup"
        echo "▶ 正在回滚配置..."

        find "$backup_path" -type f | while read -r file; do
            local rel_path="${file#$backup_path/}"
            local dest="$HOME/$rel_path"
            mkdir -p "$(dirname "$dest")"
            cp -f "$file" "$dest"
            echo "✔ 已恢复 ~/$rel_path"
        done

        echo ""
        echo "✅ 回滚完成！请重启终端或运行 source 命令应用更改。"
    else
        echo "⏭ 回滚已取消。"
    fi
    exit 0
}

run_clean_backup() {
    local backup_dir="$HOME/.config/dotfiles"
    if [[ ! -d "$backup_dir" ]]; then
        echo "❌ 未找到备份目录: $backup_dir"
        echo "没有需要清除的备份。"
        exit 0
    fi

    local backup_count
    backup_count=$(ls -1 "$backup_dir" 2>/dev/null | wc -l)
    if [[ "$backup_count" -eq 0 ]]; then
        echo "❌ 备份目录为空，没有需要清除的备份。"
        exit 0
    fi

    echo "=== 清除备份 ==="
    echo "备份目录: $backup_dir"
    echo "备份数量: $backup_count"
    echo ""
    ls -1 "$backup_dir" 2>/dev/null | sort -r | head -10
    echo ""

    printf "确定要清除所有备份吗? (y/N) "
    local confirm_clean="N"
    if read confirm_clean < /dev/tty; then :; else confirm_clean="N"; echo ""; fi

    if [[ "$confirm_clean" =~ ^[Yy]$ ]]; then
        rm -rf "$backup_dir"
        echo "✔ 所有备份已清除。"
    else
        echo "⏭ 清除已取消。"
    fi
    exit 0
}

###
# 参数解析
###
RAW_ARGS=("$@")
ACTION_MODE=""
FORCE_LOCAL=false
RAW_BASE_ARG=""
ARG_SHELL=""
RUN_FULL=false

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
            -r|--rollback)
                ACTION_MODE="rollback"
                ;;
            -c|--clean-backup)
                ACTION_MODE="clean-backup"
                ;;
            --local|local)
                FORCE_LOCAL=true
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
            --basic-tools)
                add_module "basic-tools"
                ;;
            --cli-tools)
                add_module "cli-tools"
                ;;
            --tools)
                add_module "basic-tools"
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
    elif [[ "$ACTION_MODE" == "clean-backup" ]]; then
        run_clean_backup
    fi

    if [[ ${#MOD_SELECTED[@]} -eq 0 ]]; then
        RUN_FULL=true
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

if [[ "$FORCE_LOCAL" == true ]] || [[ -f "$SCRIPT_DIR/setup.sh" && -f "$SCRIPT_DIR/.aliases" && -d "$SCRIPT_DIR/.config" ]]; then
    INSTALL_MODE="local"
    DOTFILES_DIR="$SCRIPT_DIR"
    if [[ "$RUN_FULL" == true ]]; then
        echo "✔ 检测到本地仓库: $DOTFILES_DIR，使用本地安装模式。"
    fi
else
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
                echo "https://raw.githubusercontent.com/eallion/dotfiles/main"
                return 0
            elif [[ "$RAW_BASE_ARG" == "cnb" || "$RAW_BASE_ARG" == "cnb.cool" ]]; then
                echo "https://cnb.cool/eallion/dotfiles/-/git/raw/main"
                return 0
            fi
        fi

        # 3. 尝试从管道命令探测入口 (Linux /proc 探测兄弟进程 curl/wget)
        if [[ -n "$PPID" && -d "/proc/$PPID" ]]; then
            for pid in $(pgrep -P "$PPID" 2>/dev/null); do
                if [[ -r "/proc/$pid/cmdline" ]]; then
                    local cmdline
                    cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)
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

        # 默认使用 GitHub 源候选
        echo "https://raw.githubusercontent.com/eallion/dotfiles/main"
    }

    resolve_raw_base_url() {
        if [[ -n "$ONLINE_RAW_BASE_URL" ]]; then
            return 0
        fi
        local candidate
        candidate=$(detect_raw_candidate)

        echo "▶ 正在检测安装源连通性: $candidate" >&2
        if curl -fsSL --connect-timeout 2 -m 3 "${candidate}/.aliases" >/dev/null 2>&1; then
            echo "✔ 安装源连通性测试通过。" >&2
            ONLINE_RAW_BASE_URL="$candidate"
            return 0
        fi

        # 探活失败时，不自动切换，必须询问用户
        echo "------------------------------" >&2
        echo "⚠ 检测到当前安装源无法连通: $candidate" >&2
        echo "▶ 请选择要使用的安装源：" >&2
        echo "   1) cnb.cool (腾讯云 CNB 国内镜像，推荐)" >&2
        echo "   2) 保持原样继续尝试" >&2
        echo "   3) 自定义 Raw 基础链接" >&2
        printf "请输入序号 (1-3，默认 1): " >&2

        local choice="1"
        if read choice < /dev/tty; then :; else choice="1"; echo "" >&2; fi
        [[ -z "$choice" ]] && choice="1"

        case "$choice" in
            1)
                ONLINE_RAW_BASE_URL="https://cnb.cool/eallion/dotfiles/-/git/raw/main"
                ;;
            2)
                ONLINE_RAW_BASE_URL="$candidate"
                ;;
            3)
                printf "请输入自定义 Raw 基础链接 (例如 https://cnb.cool/eallion/dotfiles/-/git/raw/main): " >&2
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
                ONLINE_RAW_BASE_URL="https://cnb.cool/eallion/dotfiles/-/git/raw/main"
                ;;
        esac
    }
fi

ensure_online_raw_base() {
    if [[ "$INSTALL_MODE" == "online" && -z "$ONLINE_RAW_BASE_URL" ]]; then
        resolve_raw_base_url
        echo "▶ 在线安装源: $ONLINE_RAW_BASE_URL"
    fi
}

###
# GitHub 资源加速节点配置 (用于下载 Fisher、字体、Oh-My-Bash、Starship 等非 apt 托管资源)
###
GH_PROXY=""

select_github_proxy() {
    if [[ "$GH_PROXY_CONFIGURED" == true ]]; then
        return 0
    fi
    # 如果已由环境变量显式指定，直接使用
    if [[ -n "$DOTFILES_GH_PROXY" ]]; then
        local env_proxy="${DOTFILES_GH_PROXY%/}"
        if [[ ! "$env_proxy" =~ ^https?:// ]]; then
            env_proxy="https://$env_proxy"
        fi
        GH_PROXY="${env_proxy}/"
        GH_PROXY_CONFIGURED=true
        echo "✔ 使用环境变量指定的 GitHub 加速节点: $GH_PROXY"
        return 0
    fi

    echo "------------------------------"
    echo "=== GitHub 资源加速节点配置 ==="
    echo "部分工具 (Fisher、字体、Oh My Bash、ufw-docker 等) 托管于 GitHub。"
    echo "▶ 正在检测当前环境直连 GitHub 连通性..."

    if curl -fsSL --connect-timeout 1 -m 2 "https://raw.githubusercontent.com" >/dev/null 2>&1; then
        echo "ℹ 当前网络直连 GitHub 正常。"
    else
        echo "⚠ 当前网络直连 GitHub 受限或超时，建议使用加速节点。"
    fi

    local default_proxy_choice="7"

    echo "▶ 请选择 GitHub 资源加速节点："
    echo "   1) https://github.eallion.com/"
    echo "   2) https://axisnow.gh-proxy.org/ (推荐加速)"
    echo "   3) https://ghproxy.net/"
    echo "   4) https://github.akams.cn/"
    echo "   5) https://mirror.ghproxy.com/"
    echo "   6) https://gh-proxy.com/"
    echo "   7) 不使用加速 (直连 GitHub，默认)"
    echo "   8) 自定义加速链接"
    printf "请输入序号 (1-8，默认 %s 直连): " "$default_proxy_choice"

    local proxy_choice="$default_proxy_choice"
    if read proxy_choice < /dev/tty 2>/dev/null; then :; else proxy_choice="$default_proxy_choice"; echo ""; fi
    [[ -z "$proxy_choice" ]] && proxy_choice="$default_proxy_choice"

    case "$proxy_choice" in
        1)
            GH_PROXY="https://github.eallion.com/"
            ;;
        2)
            GH_PROXY="https://axisnow.gh-proxy.org/"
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
            printf "请输入自定义加速前缀 (例如 https://github.eallion.com/ 或 https://axisnow.gh-proxy.org/): "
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
                echo "⚠ 输入为空，不使用加速 (直连 GitHub)。"
                GH_PROXY=""
            fi
            ;;
        *)
            echo "⚠ 无效输入，默认不使用加速 (直连 GitHub)。"
            GH_PROXY=""
            ;;
    esac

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


###
# 辅助函数：获取配置文件
###
get_config_file() {
    local file_path="$1"
    local dest_file="$2"
    mkdir -p "$(dirname "$dest_file")"
    
    if [[ "$INSTALL_MODE" == "local" ]]; then
        # 本地模式：从本地仓库复制
        if [[ -f "$DOTFILES_DIR/$file_path" ]]; then
            cp "$DOTFILES_DIR/$file_path" "$dest_file"
            return 0
        else
            echo "⚠ 本地文件未找到: $file_path"
            return 1
        fi
    else
        # 在线模式：按需解析在线源后原子替换，防止网络中断损毁原文件
        ensure_online_raw_base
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
            gh_raw_url=$(apply_gh_proxy "https://raw.githubusercontent.com/eallion/dotfiles/main/$file_path")
            local fallback_candidates=(
                "$gh_raw_url"
                "https://cnb.cool/eallion/dotfiles/-/git/raw/main/$file_path"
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
    tput civis >&2 || true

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
    tput cnorm >&2 || true
    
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
# 辅助函数：安装 CLI 工具
###
install_cli_tools() {
    local title="$1"
    shift
    local tools=("$@")
    
    local selected_cli
    selected_cli=$(select_tools "$title" "${tools[@]}")
    
    if [[ "$selected_cli" == *"SKIP"* ]] || [[ -z "$selected_cli" ]]; then
        echo "⏭ 跳过现代 CLI 工具安装。"
        return 0
    fi
    
    local tools_to_install=()
    if [[ "$selected_cli" == *"ALL"* ]]; then
        for tool in "${tools[@]}"; do
            if [[ "$tool" != "ALL"* && "$tool" != "SKIP"* ]]; then
                tools_to_install+=("$tool")
            fi
        done
    else
        for tool in $selected_cli; do
            if [[ "$tool" != "ALL"* && "$tool" != "SKIP"* ]]; then
                tools_to_install+=("$tool")
            fi
        done
    fi
    
    if [[ ${#tools_to_install[@]} -eq 0 ]]; then
        echo "⏭ 没有选择任何工具，跳过安装。"
        return 0
    fi

    local final_tools=()
    local skipped_tools=()
    for tool in "${tools_to_install[@]}"; do
        if is_installed "$tool"; then
            skipped_tools+=("$tool")
        else
            final_tools+=("$tool")
        fi
    done

    if [[ ${#skipped_tools[@]} -gt 0 ]]; then
        echo "⏭ 已安装，跳过: ${skipped_tools[*]}"
    fi

    if [[ ${#final_tools[@]} -eq 0 ]]; then
        echo "✔ 所有选中的工具均已安装。"
        return 0
    fi

    echo "▶ 正在安装选中的 CLI 工具: ${final_tools[*]}"
    ensure_apt_updated
    $SUDO apt-get install -y "${final_tools[@]}" || echo "⚠ 部分工具安装失败，脚本将继续。"
    
    if [[ " ${final_tools[*]} " =~ " bat " ]] && command -v batcat &> /dev/null; then
        mkdir -p "$HOME/.local/bin"
        ln -sf "$(command -v batcat)" "$HOME/.local/bin/bat"
        echo "✔ 已创建 ~/.local/bin/bat -> $(command -v batcat)"
    fi
    
    if [[ " ${final_tools[*]} " =~ " fd-find " ]] && command -v fdfind &> /dev/null && ! command -v fd &> /dev/null; then
        $SUDO ln -sf "$(command -v fdfind)" /usr/local/bin/fd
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
# 第一步：用户检查与处理（Root / 普通用户 sudo 处理）
###
init_user_context() {
    CURRENT_USER=$(whoami)
    TARGET_USER="$CURRENT_USER"
    if [[ "$TARGET_USER" == "root" && -n "$SUDO_USER" ]]; then
        TARGET_USER="$SUDO_USER"
    fi
}

handle_root_and_sudo() {
    local allow_user_switch="${1:-false}"
    local needs_sudo="${2:-true}"

    init_user_context

    if [[ "$EUID" -eq 0 ]]; then
        if [[ "$allow_user_switch" == true ]]; then
            echo "------------------------------"
            echo "=== 运行身份检查 ==="
            echo "▶ 检测到当前正在以 root 用户运行脚本。"
            echo "为了系统安全和配置文件权限正确，建议为 dotfiles 创建或指定一个具备 sudo 免密权限的普通用户。"
            echo "请选择运行模式："
            echo "   1) 创建或切换到普通用户 (推荐，完整配置用户环境与 sudo 免密)"
            echo "   2) 直接以 root 用户身份继续运行"
            printf "请输入序号 (1-2，默认 1): "

            local root_mode_choice="1"
            if read root_mode_choice < /dev/tty 2>/dev/null; then :; else root_mode_choice="1"; echo ""; fi
            [[ -z "$root_mode_choice" ]] && root_mode_choice="1"

            if [[ "$root_mode_choice" == "1" ]]; then
                printf "请输入普通用户名: "
                read USERNAME < /dev/tty
                USERNAME=$(echo "$USERNAME" | tr -d '[:space:]')
                if [[ -z "$USERNAME" ]]; then
                    echo "❌ 用户名不能为空，退出脚本。"
                    exit 1
                fi
                if ! [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
                    echo "❌ 用户名格式不合法（必须以小写字母或下划线开头，仅包含小写字母、数字、下划线或破折号）。"
                    exit 1
                fi

                # 确保 sudo 命令已就绪
                if ! command -v sudo &>/dev/null; then
                    echo "▶ 系统尚未安装 sudo，正在自动安装..."
                    ensure_apt_updated && apt-get install -y sudo
                    if ! command -v sudo &>/dev/null; then
                        echo "❌ sudo 安装失败，请检查网络或包源后重试。"
                        exit 1
                    fi
                    echo "✔ sudo 安装成功。"
                fi

                # 检查用户是否存在，若不存在则创建
                local set_passwd="N"
                if id "$USERNAME" &>/dev/null 2>&1; then
                    echo "✔ 用户 $USERNAME 已存在，将切换到该用户"
                else
                    echo "▶ 用户 $USERNAME 不存在，正在创建用户及家目录..."
                    useradd -m -s /bin/bash "$USERNAME"
                    echo "✔ 用户 $USERNAME 创建成功"

                    printf "是否为用户 $USERNAME 设置登录密码? (y/N) "
                    if read set_passwd < /dev/tty 2>/dev/null; then :; else set_passwd="N"; echo ""; fi
                    if [[ "$set_passwd" =~ ^[Yy]$ ]]; then
                        passwd "$USERNAME" < /dev/tty || echo "⚠ 密码设置未完成，后续可通过 passwd $USERNAME 进行修改。"
                    else
                        echo "ℹ 未设置密码，该用户可通过 sudo 免密提权或 SSH 密钥登录。"
                    fi
                fi

                # 将用户加入 sudo 及 adm 用户组
                usermod -aG sudo "$USERNAME" 2>/dev/null || true
                if getent group adm &>/dev/null; then
                    usermod -aG adm "$USERNAME" 2>/dev/null || true
                fi

                # 配置 sudoers 免密权限
                printf "是否为用户 %s 配置 sudo 免密码权限 (NOPASSWD)? (Y/n) " "$USERNAME"
                local config_new_user_nopasswd="Y"
                if read config_new_user_nopasswd < /dev/tty 2>/dev/null; then :; else config_new_user_nopasswd="Y"; echo ""; fi
                [[ -z "$config_new_user_nopasswd" ]] && config_new_user_nopasswd="Y"
                if [[ "$config_new_user_nopasswd" =~ ^[Yy]$ ]]; then
                    echo "▶ 正在为 $USERNAME 配置 sudo 免密权限 (NOPASSWD)..."
                    mkdir -p /etc/sudoers.d
                    local safe_sudo_user="${USERNAME//./_}"
                    echo "$USERNAME ALL=(ALL:ALL) NOPASSWD:ALL" > "/etc/sudoers.d/90-$safe_sudo_user"
                    chmod 440 "/etc/sudoers.d/90-$safe_sudo_user"
                    if command -v visudo &>/dev/null && ! visudo -c -f "/etc/sudoers.d/90-$safe_sudo_user" >/dev/null 2>&1; then
                        echo "⚠ sudoers 语法校验失败，已自动回滚以避免损坏系统提权机制。"
                        rm -f "/etc/sudoers.d/90-$safe_sudo_user"
                        exit 1
                    fi
                    echo "✔ sudo 免密权限配置完成并通过语法校验"
                else
                    echo "⏭ 跳过 $USERNAME 的 sudo 免密权限配置。"
                    if [[ ! "$set_passwd" =~ ^[Yy]$ ]]; then
                        echo "⚠ 提示：用户 $USERNAME 尚未设置密码且未配置免密，后续如需管理权限请及时通过 root 执行 passwd $USERNAME 设置密码。"
                    fi
                fi

                # 如果 root 用户已有 SSH 公钥，询问是否同步至新用户，防止后续禁用 root 登录时失联
                if [[ -f "/root/.ssh/authorized_keys" && -s "/root/.ssh/authorized_keys" ]]; then
                    printf "检测到 root 用户存在 SSH 公钥配置，是否同步至 $USERNAME (强烈建议，防止后续禁用 root 导致 SSH 无法登录)? (Y/n) "
                    local sync_ssh="Y"
                    if read sync_ssh < /dev/tty 2>/dev/null; then :; else sync_ssh="Y"; echo ""; fi
                    [[ -z "$sync_ssh" ]] && sync_ssh="Y"
                    if [[ "$sync_ssh" =~ ^[Yy]$ ]]; then
                        mkdir -p "/home/$USERNAME/.ssh"
                        cp -f /root/.ssh/authorized_keys "/home/$USERNAME/.ssh/authorized_keys"
                        chmod 700 "/home/$USERNAME/.ssh"
                        chmod 600 "/home/$USERNAME/.ssh/authorized_keys"
                        echo "✔ 已成功同步 SSH 授权公钥至 /home/$USERNAME/.ssh/authorized_keys"
                    fi
                fi

                chown -R "$USERNAME:$USERNAME" "/home/$USERNAME"

                if has_module "user" && [[ "$RUN_FULL" == false && ${#MOD_SELECTED[@]} -eq 1 ]]; then
                    echo "✔ 用户 $USERNAME 及 sudo 配置已完成。"
                    exit 0
                fi

                echo "▶ 正在切换到用户 $USERNAME 继续执行安装流程..."
                local script_path="${BASH_SOURCE[0]}"
                local quoted_args=""
                if [[ ${#RAW_ARGS[@]} -gt 0 ]]; then
                    printf -v quoted_args '%q ' "${RAW_ARGS[@]}"
                fi
                if [[ -f "$script_path" ]]; then
                    local script_repo_dir
                    script_repo_dir="$( cd "$( dirname "$script_path" )" 2>/dev/null && pwd )"
                    if [[ "$script_repo_dir" == /root/* ]]; then
                        chmod a+x /root 2>/dev/null || true
                    fi
                    chown -R "$USERNAME:$USERNAME" "$script_repo_dir" 2>/dev/null || true
                    su - "$USERNAME" -c "bash '$script_path' $quoted_args"
                else
                    if [[ -n "$ONLINE_RAW_BASE_URL" ]]; then
                        su - "$USERNAME" -c "curl -fsSL '$ONLINE_RAW_BASE_URL/setup.sh' | bash -s -- $quoted_args"
                    else
                        local raw_base_fallback
                        raw_base_fallback=$(detect_raw_candidate)
                        su - "$USERNAME" -c "curl -fsSL '${raw_base_fallback%/}/setup.sh' | bash -s -- $quoted_args"
                    fi
                fi
                exit 0
            fi
            echo "▶ 已选择直接以 root 用户继续运行。"
        else
            echo "▶ 当前为 root 用户，将直接执行所需系统命令。"
        fi
        SUDO=""
        return 0
    fi

    if [[ "$needs_sudo" != true ]]; then
        SUDO=""
        return 0
    fi

    echo "▶ 检测到当前为普通用户。安装命令将使用 sudo 运行。"
    SUDO="sudo"

    if ! command -v sudo &> /dev/null; then
        echo "❌ 未检测到 sudo 命令。"
        echo "你需要安装 sudo 才能继续。"
        printf "是否尝试使用 su 切换到 root 自动安装 sudo？(y/N) "
        local install_sudo="N"
        if read install_sudo < /dev/tty; then :; else install_sudo="N"; echo ""; fi
        if [[ "$install_sudo" =~ ^[Yy]$ ]]; then
            echo "请输入 root 密码以继续："
            su -c "apt-get update && apt-get install -y sudo"
            if ! command -v sudo &> /dev/null; then
                echo "❌ sudo 安装失败。请手动解决或以 root 运行。"
                exit 1
            fi
        else
            echo "请手动安装 sudo (apt install sudo) 或以 root 运行此脚本。"
            exit 1
        fi
    fi

    if $SUDO -k && $SUDO -n true 2>/dev/null; then
        echo "✔ 当前用户 $CURRENT_USER 已具备 sudo 免密码权限，跳过免密配置。"
    else
        echo "ℹ 当前用户尚未配置永久 sudo 免密码。"
        echo "▶ 正在验证 sudo 权限（若有提示请输入用户 $CURRENT_USER 的密码）："
        if $SUDO -v; then
            echo "✔ sudo 权限验证成功。"
            local config_nopasswd="Y"
            printf "是否为当前用户 %s 配置 sudo 免密码 (NOPASSWD)? (Y/n) " "$CURRENT_USER"
            if read config_nopasswd < /dev/tty; then :; else config_nopasswd="Y"; echo ""; fi
            [[ -z "$config_nopasswd" ]] && config_nopasswd="Y"
            if [[ "$config_nopasswd" =~ ^[Yy]$ ]]; then
                echo "▶ 正在为当前用户配置 sudo 免密码 (NOPASSWD)..."
                local safe_current_user="${CURRENT_USER//./_}"
                if echo "$CURRENT_USER ALL=(ALL:ALL) NOPASSWD:ALL" | $SUDO tee /etc/sudoers.d/90-"$safe_current_user" > /dev/null; then
                    $SUDO chmod 440 /etc/sudoers.d/90-"$safe_current_user"
                    if command -v visudo &>/dev/null && ! $SUDO visudo -c -f /etc/sudoers.d/90-"$safe_current_user" > /dev/null 2>&1; then
                        echo "⚠ sudoers 语法校验失败，已自动回滚以避免 sudo 损坏。"
                        $SUDO rm -f /etc/sudoers.d/90-"$safe_current_user"
                    else
                        echo "✔ sudo 免密码配置成功！后续安装步骤将自动免密执行。"
                    fi
                else
                    echo "⚠ 写入 sudoers 失败，后续步骤可能需要手动输入密码。"
                fi
            else
                echo "⏭ 跳过 sudo 免密码配置。"
            fi
        else
            echo "❌ 当前用户 $CURRENT_USER 没有 sudo 权限。"
            printf "是否通过 su 自动配置 sudoers（需要输入 root 密码）? (y/N) "
            local auto_sudo="N"
            if read auto_sudo < /dev/tty; then :; else auto_sudo="N"; echo ""; fi

            if [[ "$auto_sudo" =~ ^[Yy]$ ]]; then
                echo "▶ 请输入 root 密码（以下操作以 root 身份执行）："
                local safe_current_user="${CURRENT_USER//./_}"
                local sudoers_cmd="mkdir -p /etc/sudoers.d && echo '$CURRENT_USER ALL=(ALL:ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-$safe_current_user && chmod 440 /etc/sudoers.d/90-$safe_current_user"
                if su root -c "$sudoers_cmd" < /dev/tty; then
                    echo "✔ sudoers 配置成功！"
                    if ! $SUDO -n true 2>/dev/null; then
                        echo "⚠ 配置已写入，但当前会话尚未生效，请重新登录后再运行本脚本。"
                        exit 0
                    fi
                    echo "✔ sudo 权限验证通过，继续执行..."
                else
                    echo "❌ 自动配置失败（root 密码错误或 su 不可用）。"
                    exit 1
                fi
            else
                echo "请手动以 root 身份执行: usermod -aG sudo $CURRENT_USER 后重试。"
                exit 1
            fi
        fi
    fi
    echo "------------------------------"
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
    if [[ -n "$INSTALL_SHELL" ]]; then
        return 0
    fi
    if [[ -n "$ARG_SHELL" ]]; then
        INSTALL_SHELL="$ARG_SHELL"
        return 0
    fi

    local default_choice="1"
    if [[ "$DETECTED_SHELL" == "fish" ]]; then
        default_choice="1"
    elif [[ "$DETECTED_SHELL" == "bash" ]]; then
        default_choice="2"
    fi

    echo "------------------------------"
    echo "▶ 请选择要配置的目标 Shell："
    case "$default_choice" in
        1)
            echo "   1) fish (默认，现代化友好交互式 Shell)"
            echo "   2) bash (通用标准 Shell)"
            ;;
        2)
            echo "   1) fish (现代化友好交互式 Shell)"
            echo "   2) bash (默认，通用标准 Shell)"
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
    echo "▶ 检查目标 Shell 安装状态..."
    if [[ "$INSTALL_SHELL" == "fish" ]]; then
        echo "▶ 检查 Fish 安装状态..."
        if ! command -v fish &> /dev/null; then
            echo "ℹ 未检测到 fish。"
            local auto_install_fish="Y"
            printf "是否自动通过 apt 安装 fish? (Y/n) "
            if read auto_install_fish < /dev/tty 2>/dev/null; then :; else auto_install_fish="Y"; echo ""; fi
            [[ -z "$auto_install_fish" ]] && auto_install_fish="Y"

            if [[ "$auto_install_fish" =~ ^[Yy]$ ]]; then
                echo "▶ 正在更新包管理器并安装 fish..."
                ensure_apt_updated && $SUDO apt-get install -y fish
                if command -v fish &> /dev/null; then
                    echo "✔ fish 安装成功: $(fish --version 2>/dev/null | head -n1)"
                else
                    echo "❌ fish 安装失败，请手动安装后重试。"
                    exit 1
                fi
            else
                echo "❌ 未安装 fish，已终止安装配置。"
                exit 1
            fi
        else
            echo "✔ fish 已安装: $(fish --version 2>/dev/null | head -n1)"
        fi
    else
        echo "▶ 目标 shell 为 bash，跳过 shell 安装检查。"
    fi
    echo "------------------------------"
}

# --- 更新包管理器与安装基础工具 ---
install_basic_tools() {
    local tools=("$@")
    local final_tools=()
    local skipped_tools=()

    for tool in "${tools[@]}"; do
        if is_installed "$tool"; then
            skipped_tools+=("$tool")
        else
            final_tools+=("$tool")
        fi
    done

    if [[ ${#skipped_tools[@]} -gt 0 ]]; then
        echo "⏭ 已安装，跳过: ${skipped_tools[*]}"
    fi

    if [[ ${#final_tools[@]} -gt 0 ]]; then
        ensure_apt_updated
        echo "▶ 正在安装基础工具: ${final_tools[*]}"
        $SUDO apt-get install -y "${final_tools[@]}"
        echo "✔ 基础工具安装完成"
    else
        echo "✔ 所有基础工具均已安装。"
    fi
}

run_basic_tools() {
    echo "▶ 选择要安装的基础工具："
    local basic_tools=("ALL" "curl" "wget" "git" "ca-certificates" "jq" "neovim" "ncurses-term" "SKIP")
    local selected_basic
    selected_basic=$(select_tools "基础工具安装" "${basic_tools[@]}")

    if [[ "$selected_basic" == *"SKIP"* ]] || [[ -z "$selected_basic" ]]; then
        echo "⏭ 跳过基础工具安装。"
    else
        local tools_to_install=()
        if [[ "$selected_basic" == *"ALL"* ]]; then
            tools_to_install=("curl" "wget" "git" "ca-certificates" "jq" "neovim" "ncurses-term")
        else
            for tool in $selected_basic; do
                if [[ "$tool" != "ALL"* && "$tool" != "SKIP"* ]]; then
                    tools_to_install+=("$tool")
                fi
            done
        fi

        if [[ ${#tools_to_install[@]} -gt 0 ]]; then
            install_basic_tools "${tools_to_install[@]}"
        else
            echo "⏭ 没有选择任何工具，跳过安装。"
        fi
    fi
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
        ensure_github_proxy
        if ! command -v curl &> /dev/null; then
            ensure_apt_updated && $SUDO apt-get install -y curl
        fi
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

# --- 安装字体 ---
run_fonts() {
    local ask_install="${1:-true}"
    local install_fonts="Y"
    if [[ "$ask_install" == true ]]; then
        install_fonts="N"
        printf "是否安装 JetBrains Maple Mono 字体? (y/N) "
        if read install_fonts < /dev/tty; then :; else install_fonts="N"; echo ""; fi
    fi

    if [[ "$install_fonts" =~ ^[Yy]$ ]]; then
        if command -v fc-list &>/dev/null && fc-list 2>/dev/null | grep -qi "JetBrainsMapleMono"; then
            echo "✔ JetBrains Maple Mono 字体已安装，跳过安装。"
        else
            ensure_github_proxy
            echo "▶ 正在安装 JetBrains Maple Mono 字体..."
            local font_deps=()
            command -v unzip &>/dev/null || font_deps+=("unzip")
            command -v fc-cache &>/dev/null || font_deps+=("fontconfig")
            command -v curl &>/dev/null || command -v wget &>/dev/null || font_deps+=("curl")
            if [[ ${#font_deps[@]} -gt 0 ]]; then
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

            local font_temp
            font_temp=$(mktemp -d)
            TEMP_FILES+=("$font_temp")
            local font_url="https://github.com/SpaceTimee/Fusion-JetBrainsMapleMono/releases/latest/download/JetBrainsMapleMono-NF-XX-XX-XX.zip"
            local download_font_url
            download_font_url=$(apply_gh_proxy "$font_url")

            if ! curl -fsSL "$download_font_url" -o "$font_temp/font.zip" 2>/dev/null && ! wget -q "$download_font_url" -O "$font_temp/font.zip" 2>/dev/null; then
                if [[ "$download_font_url" != "$font_url" ]]; then
                    echo "⚠ 从加速节点下载字体失败，尝试直连..."
                    curl -fsSL "$font_url" -o "$font_temp/font.zip" 2>/dev/null || wget -q "$font_url" -O "$font_temp/font.zip" 2>/dev/null || true
                fi
            fi

            if [[ -s "$font_temp/font.zip" ]]; then
                unzip -qo "$font_temp/font.zip" -d "$font_temp/unzipped" 2>/dev/null || true
                find "$font_temp/unzipped" -type f \( -name "*.ttf" -o -name "*.otf" \) -exec cp -f {} "$font_dir/" \; 2>/dev/null || true
                rm -rf "$font_temp"
                if command -v fc-cache &> /dev/null; then
                    fc-cache -f "$font_dir" 2>/dev/null || fc-cache -f -v 2>/dev/null || true
                fi
                echo "✔ JetBrains Maple Mono 字体安装成功！(路径: $font_dir)"
            else
                echo "⚠ 下载字体失败，跳过字体安装。"
                rm -rf "$font_temp"
            fi
        fi
    else
        echo "⏭ 跳过字体安装。"
    fi
    echo "------------------------------"
}

run_fish_cli_tools() {
    echo "▶ 选择要安装的现代 CLI 工具："
    install_cli_tools "现代 CLI 工具安装 (Fish)" "ALL" "trash-cli" "ripgrep" "fd-find" "eza" "bat" "fzf" "zoxide" "gh" "btop" "SKIP"
    echo "------------------------------"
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
            mkdir -p "$HOME/.config/fish/functions"
            get_config_file ".config/fish/functions/aliases.fish" "$HOME/.config/fish/functions/aliases.fish"
            if command -v nvim &> /dev/null; then
                if ! grep -q 'abbr --add vim nvim' "$HOME/.config/fish/functions/aliases.fish" 2>/dev/null; then
                    echo '' >> "$HOME/.config/fish/functions/aliases.fish"
                    echo 'if type -q nvim' >> "$HOME/.config/fish/functions/aliases.fish"
                    echo '    abbr --add vim nvim' >> "$HOME/.config/fish/functions/aliases.fish"
                    echo 'end' >> "$HOME/.config/fish/functions/aliases.fish"
                fi
                echo "✔ 已添加 vim -> nvim 的 fish 缩写"
            fi
            echo "✔ 已安装 ~/.config/fish/functions/aliases.fish"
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
    echo "▶ 选择要安装的现代 CLI 工具："
    install_cli_tools "现代 CLI 工具安装 (Bash)" "ALL" "trash-cli" "ripgrep" "zoxide" "btop" "SKIP"
    echo "------------------------------"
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
            get_config_file ".aliases" "$HOME/.aliases"
            if command -v nvim &> /dev/null; then
                if ! grep -q "alias vim='nvim'" "$HOME/.aliases" 2>/dev/null; then
                    echo "alias vim='nvim'" >> "$HOME/.aliases"
                fi
                echo "✔ 已添加 alias vim=nvim 到 .aliases"
            fi
            echo "✔ 已安装 ~/.aliases"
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
        if command -v mise &>/dev/null; then
            echo "✔ mise 已安装，跳过 apt 安装。"
        else
            echo "▶ 正在通过 apt 安装 mise..."
            ensure_apt_updated && $SUDO apt-get install -y gpg curl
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

    echo "------------------------------"
    echo "=== Docker Daemon 参数与镜像加速配置 ==="

    if ! command -v jq &>/dev/null && ! command -v python3 &>/dev/null; then
        echo "▶ 正在安装 jq 以安全合并 /etc/docker/daemon.json..."
        ensure_apt_updated && $SUDO apt-get install -y jq
    fi

    local config_daemon_defaults="Y"
    printf "是否配置 Docker 推荐基础参数 (日志轮转限制 20m/5个、live-restore 进程热重启)? (Y/n) "
    if read config_daemon_defaults < /dev/tty; then :; else config_daemon_defaults="Y"; echo ""; fi
    [[ -z "$config_daemon_defaults" ]] && config_daemon_defaults="Y"

    local daemon_modified=false
    local temp_daemon_json
    temp_daemon_json=$(mktemp)
    TEMP_FILES+=("$temp_daemon_json")

    if [[ -f /etc/docker/daemon.json ]]; then
        if command -v jq &>/dev/null && $SUDO jq empty /etc/docker/daemon.json 2>/dev/null; then
            $SUDO cp /etc/docker/daemon.json "$temp_daemon_json"
        elif command -v python3 &>/dev/null && $SUDO python3 -c "import json,sys; json.load(open('/etc/docker/daemon.json'))" 2>/dev/null; then
            $SUDO cp /etc/docker/daemon.json "$temp_daemon_json"
        else
            echo "{}" > "$temp_daemon_json"
        fi
    else
        echo "{}" > "$temp_daemon_json"
    fi

    if [[ "$config_daemon_defaults" =~ ^[Yy]$ ]]; then
        echo "▶ 正在应用 Docker 推荐基础参数..."
        local defaults_patch='{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "20m",
    "max-file": "5"
  },
  "live-restore": true
}'
        if command -v jq &>/dev/null; then
            local merged_tmp
            merged_tmp=$(mktemp)
            TEMP_FILES+=("$merged_tmp")
            jq -s '.[0] * .[1]' "$temp_daemon_json" <(echo "$defaults_patch") > "$merged_tmp"
            mv -f "$merged_tmp" "$temp_daemon_json"
        elif command -v python3 &>/dev/null; then
            python3 -c "
import json
with open('$temp_daemon_json', 'r') as f:
    d = json.load(f)
d.update({
    'log-driver': 'json-file',
    'log-opts': {'max-size': '20m', 'max-file': '5'},
    'live-restore': True
})
with open('$temp_daemon_json', 'w') as f:
    json.dump(d, f, indent=2)
"
        fi
        daemon_modified=true
        echo "✔ 已包含 Docker 推荐基础参数 (log-driver, log-opts, live-restore)。"
    else
        echo "⏭ 跳过 Docker 推荐基础参数配置。"
    fi

    echo "------------------------------"
    local config_docker_proxy="N"
    printf "是否配置 Docker 镜像加速节点 (registry-mirrors)? (y/N) "
    if read config_docker_proxy < /dev/tty; then :; else config_docker_proxy="N"; echo ""; fi

    if [[ "$config_docker_proxy" =~ ^[Yy]$ ]]; then
        echo "▶ 请选择 Docker 镜像加速节点："
        echo "   1) https://docker.eallion.com (推荐镜像)"
        echo "   2) https://docker.m.daocloud.io (DaoCloud 加速)"
        echo "   3) https://mirror.baidubce.com (百度云镜像)"
        echo "   4) https://dockerproxy.com"
        echo "   5) https://docker.nju.edu.cn (南京大学开源镜像站)"
        echo "   6) 自定义镜像加速链接"
        printf "请输入序号 (1-6，默认 1): "

        local mirror_choice="1"
        if read mirror_choice < /dev/tty 2>/dev/null; then :; else mirror_choice="1"; echo ""; fi
        [[ -z "$mirror_choice" ]] && mirror_choice="1"

        local selected_mirror=""
        case "$mirror_choice" in
            1) selected_mirror="https://docker.eallion.com" ;;
            2) selected_mirror="https://docker.m.daocloud.io" ;;
            3) selected_mirror="https://mirror.baidubce.com" ;;
            4) selected_mirror="https://dockerproxy.com" ;;
            5) selected_mirror="https://docker.nju.edu.cn" ;;
            6)
                printf "请输入自定义镜像加速链接 (例如 https://docker.eallion.com): "
                local custom_mirror=""
                if read custom_mirror < /dev/tty 2>/dev/null; then :; else custom_mirror=""; echo ""; fi
                custom_mirror=$(echo "$custom_mirror" | tr -d '[:space:]')
                custom_mirror="${custom_mirror%/}"
                if [[ -n "$custom_mirror" ]]; then
                    if [[ ! "$custom_mirror" =~ ^https?:// ]]; then
                        custom_mirror="https://$custom_mirror"
                    fi
                    selected_mirror="$custom_mirror"
                else
                    echo "⚠ 输入为空，使用默认镜像加速。"
                    selected_mirror="https://docker.eallion.com"
                fi
                ;;
            *)
                echo "⚠ 无效输入，默认使用推荐镜像加速。"
                selected_mirror="https://docker.eallion.com"
                ;;
        esac

        if [[ -n "$selected_mirror" ]]; then
            echo "▶ 正在配置 Docker 镜像加速: $selected_mirror"
            local mirror_patch="{\"registry-mirrors\": [\"$selected_mirror\"]}"
            if command -v jq &>/dev/null; then
                local merged_tmp
                merged_tmp=$(mktemp)
                TEMP_FILES+=("$merged_tmp")
                jq -s '.[0] * .[1]' "$temp_daemon_json" <(echo "$mirror_patch") > "$merged_tmp"
                mv -f "$merged_tmp" "$temp_daemon_json"
            elif command -v python3 &>/dev/null; then
                python3 -c "
import json
with open('$temp_daemon_json', 'r') as f:
    d = json.load(f)
d['registry-mirrors'] = ['$selected_mirror']
with open('$temp_daemon_json', 'w') as f:
    json.dump(d, f, indent=2)
"
            fi
            daemon_modified=true
            echo "✔ 镜像加速配置已就绪: $selected_mirror"
        fi
    else
        echo "⏭ 跳过 Docker 镜像加速节点配置。"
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
        echo "ℹ Docker 配置已更新（将在脚本结束时提示重启命令以使配置生效）。"
    fi
    rm -f "$temp_daemon_json" 2>/dev/null || true
}

run_docker() {
    local ask_install="${1:-true}"
    echo "=== Docker 配置 ==="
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
            if ! command -v curl &> /dev/null; then
                ensure_apt_updated && $SUDO apt-get install -y curl
            fi
            echo "▶ 正在使用官方脚本安装 Docker..."
            local temp_docker_sh
            temp_docker_sh=$(mktemp)
            TEMP_FILES+=("$temp_docker_sh")
            if curl -fsSL https://get.docker.com -o "$temp_docker_sh"; then
                $SUDO sh "$temp_docker_sh" < /dev/null || echo "⚠ Docker 安装脚本执行异常，后续配置将继续尝试。"
                rm -f "$temp_docker_sh"
                if command -v docker &> /dev/null; then
                    echo "✔ Docker 安装成功: $(docker --version 2>/dev/null | head -n1)"
                else
                    echo "❌ Docker 安装可能未完成。"
                fi
            else
                echo "❌ 下载 Docker 官方安装脚本失败。"
            fi
        else
            echo "⏭ 跳过 Docker 安装。"
        fi
    fi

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
    else
        echo "指定模块配置完成。"
    fi
}

main() {
    detect_caller_shell

    if [[ "$RUN_FULL" == true ]]; then
        handle_root_and_sudo true true
        select_target_shell

        echo "=== 正在开始配置 $INSTALL_SHELL 环境 ==="
        echo "▶ 操作系统: $DISTRO_NAME $DISTRO_VERSION"
        echo "▶ 运行环境: $ENV_DESC"
        echo "脚本将自动备份你的配置文件"
        echo "------------------------------"
        cd ~
        echo "------------------------------"

        run_backup true
        ensure_fish_installed
        select_github_proxy
        run_basic_tools
        run_starship true
        run_fonts true

        if [[ "$INSTALL_SHELL" == "fish" ]]; then
            echo "=== 开始安装 FISH 配置 ==="
            run_fish_cli_tools
            run_fish_config
            install_fisher_plugins
            echo "------------------------------"
        else
            echo "=== 开始安装 BASH 配置 ==="
            run_omb true
            run_bash_cli_tools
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
        return 0
    fi

    local needs_sudo=false
    local allow_user_switch=false
    if has_module "user" || has_module "basic-tools" || has_module "cli-tools" || has_module "starship" || \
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

    if has_module "cli-tools" || has_module "shell-config"; then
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
        ensure_fish_installed
    fi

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
        has_module "cli-tools" || run_bash_cli_tools
        run_bash_config
    elif has_module "bash-config" || { has_module "shell-config" && [[ "$INSTALL_SHELL" == "bash" ]]; }; then
        run_bash_config
    fi

    if has_module "fish-section"; then
        has_module "cli-tools" || run_fish_cli_tools
        run_fish_config
        install_fisher_plugins
        echo "------------------------------"
    else
        if has_module "fish-config" || { has_module "shell-config" && [[ "$INSTALL_SHELL" == "fish" ]]; }; then
            run_fish_config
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
