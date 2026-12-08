#!/bin/bash
#
# 自适应 Shell 环境配置脚本与 dot 管理菜单，支持 bash 和 fish，通过交互式管理菜单完成全流程或单项配置
# 注意：本脚本专为 Debian / Ubuntu (Deb 系) 系统设计，仅支持 Deb 系 Linux 发行版
#
set -e

if [[ ":$PATH:" != *":/usr/sbin:"* ]]; then
    export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
fi

DOT_BIN_PATH="/usr/local/bin/dot"
DOTFILES_STATE_DIR="$HOME/.config/dotfiles"
DOTFILES_CONFIG_FILE="$DOTFILES_STATE_DIR/config"
DOTFILES_REPO_FILE="$DOTFILES_STATE_DIR/repo"
DOTFILES_DEFAULT_CLONE_DIR="$HOME/.local/share/dotfiles"
GH_MAIN_RAW="https://raw.githubusercontent.com/eallion/dotfiles/main"
CNB_MAIN_RAW="https://cnb.cool/eallion/dotfiles/-/git/raw/main"
GH_REPO_URL="https://github.com/eallion/dotfiles.git"
CNB_REPO_URL="https://cnb.cool/eallion/dotfiles.git"
RIME_REPO_URL="https://github.com/eallion/rime.git"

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
用法: dot [选项]
      setup.sh [选项]
      ./install.sh [选项]

不带参数直接运行将按顺序引导用户与权限检查、配置来源（本地 Clone / 远程在线）
与目标 Shell 选择（Bash / Fish），随后进入交互式管理菜单完成全部或单项配置。

选项:
  --install              安装/修复全局命令 dot 至 /usr/local/bin/dot
  --update               升级全局命令 dot 至最新版本
  --remove, --uninstall  卸载 /usr/local/bin/dot（保留个人 dotfiles 与备份）
  --purge                彻底卸载并清理（清理 dot、状态备份、克隆仓库及可选个人配置；
                         可独立执行，也可配合 --remove / --uninstall 使用）
  -h, --help             显示本帮助信息并退出

示例:
  dot
  ./install.sh
  dot --update
  dot --remove
  dot --uninstall --purge
  dot --purge
  curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash
  curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --install
  curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- --install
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
    backups_list=$(find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -rn | head -10 | cut -d' ' -f2-)
    if [[ -z "$backups_list" ]]; then
        echo "❌ 未找到任何时间戳备份目录。"
        return 1
    fi

    echo "=== 配置回滚 ==="
    echo "可用备份 (按修改时间从新到旧):"
    echo "$backups_list"
    echo ""

    local latest_backup
    latest_backup=$(echo "$backups_list" | head -n1)

    if [[ "$latest_backup" == rime_* ]]; then
        echo "ℹ 最新备份是 Rime/Fcitx5 专用备份，将只恢复其中包含的文件。"
    fi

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
# 参数解析（仅保留 dot 命令安装、升级、卸载与清理选项）
###
ACTION_MODE="menu"
PURGE_MODE=false
EXPLICIT_ACTION=""

set_explicit_action() {
    local next_action="$1"
    if [[ -n "$EXPLICIT_ACTION" && "$EXPLICIT_ACTION" != "$next_action" ]]; then
        echo "❌ 错误: 参数冲突，无法同时执行多个自管理动作。" >&2
        exit 1
    fi
    EXPLICIT_ACTION="$next_action"
    ACTION_MODE="$next_action"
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
                set_explicit_action "install-dot"
                ;;
            --update)
                set_explicit_action "update-dot"
                ;;
            --remove|--uninstall)
                set_explicit_action "remove-dot"
                ;;
            --purge)
                PURGE_MODE=true
                ;;
            "")
                ;;
            *)
                echo "❌ 错误: 未知参数 '$arg'" >&2
                echo "所有配置与维护操作已整合至交互菜单，请直接运行 'dot'，或执行 'dot --help' 查看支持选项。" >&2
                exit 1
                ;;
        esac
    done

    if [[ "$PURGE_MODE" == true ]]; then
        if [[ "$ACTION_MODE" == "menu" ]]; then
            ACTION_MODE="remove-dot"
        elif [[ "$ACTION_MODE" != "remove-dot" ]]; then
            echo "❌ 错误: --purge 仅可单独使用，或与 --remove / --uninstall 组合使用。" >&2
            exit 1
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

SAVED_SOURCE_MODE=""
SAVED_LOCAL_REPO=""
SAVED_TARGET_SHELL=""
PREFS_LOADED=false

load_dot_preferences() {
    [[ "$PREFS_LOADED" == true ]] && return 0
    PREFS_LOADED=true
    [[ -f "$DOTFILES_CONFIG_FILE" ]] || return 0
    local line k v
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* || "$line" != *=* ]] && continue
        k="${line%%=*}"
        v="${line#*=}"
        v="${v%\"}"
        v="${v#\"}"
        case "$k" in
            SOURCE_MODE) SAVED_SOURCE_MODE="$v" ;;
            LOCAL_REPO) SAVED_LOCAL_REPO="$v" ;;
            TARGET_SHELL) SAVED_TARGET_SHELL="$v" ;;
        esac
    done < "$DOTFILES_CONFIG_FILE"
}

save_dot_preferences() {
    local mode_to_save="${1:-${SAVED_SOURCE_MODE:-$INSTALL_MODE}}"
    local repo_to_save="${2:-${SAVED_LOCAL_REPO:-}}"
    local shell_to_save="${3:-${INSTALL_SHELL:-$SAVED_TARGET_SHELL}}"

    if [[ "$mode_to_save" == "local" ]]; then
        [[ -z "$repo_to_save" && -n "$DOTFILES_DIR" ]] && repo_to_save="$DOTFILES_DIR"
    else
        repo_to_save=""
    fi

    SAVED_SOURCE_MODE="$mode_to_save"
    SAVED_LOCAL_REPO="$repo_to_save"
    SAVED_TARGET_SHELL="$shell_to_save"
    PREFS_LOADED=true

    mkdir -p "$DOTFILES_STATE_DIR"
    {
        echo "# dot 默认交互配置（可在管理菜单 [2] 与 [14] 中修改）"
        printf 'SOURCE_MODE="%s"\n' "$SAVED_SOURCE_MODE"
        printf 'LOCAL_REPO="%s"\n' "$SAVED_LOCAL_REPO"
        printf 'TARGET_SHELL="%s"\n' "$SAVED_TARGET_SHELL"
    } > "$DOTFILES_CONFIG_FILE"
}

if is_valid_repo_dir "$SCRIPT_DIR"; then
    INSTALL_MODE="local"
    DOTFILES_DIR="$SCRIPT_DIR"
fi

detect_raw_candidate() {
    # 从管道命令探测入口 (Linux /proc 探测兄弟进程 curl/wget)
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
    local force_reselect="${1:-false}"
    load_dot_preferences

    if [[ "$force_reselect" != true ]]; then
        if [[ "$SOURCE_PROMPTED" == true ]]; then
            return 0
        fi
        SOURCE_PROMPTED=true

        if [[ "$INSTALL_MODE" == "local" ]]; then
            echo "✔ 使用当前本地仓库: $DOTFILES_DIR"
            return 0
        fi

        if [[ "$SAVED_SOURCE_MODE" == "local" ]]; then
            local saved_repo_path="${SAVED_LOCAL_REPO:-$(cat "$DOTFILES_REPO_FILE" 2>/dev/null || true)}"
            if is_valid_repo_dir "$saved_repo_path"; then
                INSTALL_MODE="local"
                DOTFILES_DIR="$saved_repo_path"
                echo "✔ 已加载配置来源: 本地仓库 ($DOTFILES_DIR，可在 [14] 修改)"
                return 0
            else
                echo "⚠ 已保存的本地仓库目录无效或已不存在 ($saved_repo_path)，请重新选择配置来源。"
            fi
        elif [[ "$SAVED_SOURCE_MODE" == "online" ]]; then
            INSTALL_MODE="online"
            DOTFILES_DIR=""
            echo "✔ 已加载配置来源: 远程在线模式 (可在 [14] 修改)"
            return 0
        fi
    fi

    echo "------------------------------"
    echo "=== 配置源文件获取方式 ==="
    if [[ "$force_reselect" == true ]]; then
        echo "当前来源: $( [[ "$INSTALL_MODE" == "local" ]] && echo "本地仓库 ($DOTFILES_DIR)" || echo "远程在线模式" )"
    else
        echo "▶ 初次使用未检测到已保存配置，请选择默认配置来源："
    fi
    echo "   1) 保持使用远程在线模式 (按需拉取，不保留本地仓库，默认)"
    echo "   2) 将 dotfiles 仓库 clone 到本地后使用 (或指定已存在本地仓库)"
    printf "请输入序号 (1-2，默认 1): "

    local src_choice="1"
    if read src_choice < /dev/tty 2>/dev/null; then :; else src_choice="1"; echo ""; fi
    [[ -z "$src_choice" ]] && src_choice="1"

    if [[ "$src_choice" == "2" ]]; then
        local existing_repo=""
        local cand_repo
        for cand_repo in "${SAVED_LOCAL_REPO:-}" "$(cat "$DOTFILES_REPO_FILE" 2>/dev/null || true)" "$DOTFILES_DEFAULT_CLONE_DIR"; do
            if is_valid_repo_dir "$cand_repo"; then
                existing_repo="$cand_repo"
                break
            fi
        done

        if [[ -n "$existing_repo" ]]; then
            printf "检测到已有本地 dotfiles 仓库 (%s)，是否直接使用? (Y/n) " "$existing_repo"
            local use_existing="Y"
            if read use_existing < /dev/tty 2>/dev/null; then :; else use_existing="Y"; echo ""; fi
            [[ -z "$use_existing" ]] && use_existing="Y"
            if [[ "$use_existing" =~ ^[Yy]$ ]]; then
                INSTALL_MODE="local"
                DOTFILES_DIR="$existing_repo"
                if [[ -d "$DOTFILES_DIR/.git" ]] && command -v git &>/dev/null; then
                    printf "是否先执行 git pull 同步最新改动? (y/N) "
                    local pull_existing="N"
                    if read pull_existing < /dev/tty 2>/dev/null; then :; else pull_existing="N"; echo ""; fi
                    if [[ "$pull_existing" =~ ^[Yy]$ ]]; then
                        git -C "$DOTFILES_DIR" pull --ff-only || echo "⚠ git pull 同步失败，将继续使用当前本地文件。"
                    fi
                fi
                save_dot_preferences "local" "$DOTFILES_DIR" "$INSTALL_SHELL"
                echo "✔ 已保存配置来源: 本地仓库 ($DOTFILES_DIR)"
                return 0
            fi
        fi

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
            save_dot_preferences "local" "$DOTFILES_DIR" "$INSTALL_SHELL"
        elif [[ -e "$clone_dir" ]] && [[ -n "$(ls -A "$clone_dir" 2>/dev/null || true)" ]]; then
            echo "⚠ 目标目录非空且不是 dotfiles 仓库 ($clone_dir)，将使用远程在线模式。"
            INSTALL_MODE="online"
            DOTFILES_DIR=""
            ensure_cmd curl || true
        else
            mkdir -p "$(dirname "$clone_dir")"
            echo "▶ 正在 clone 仓库到 $clone_dir ..."
            local clone_ok=false
            if GIT_TERMINAL_PROMPT=0 git clone "$clone_url" "$clone_dir"; then
                clone_ok=true
            elif [[ "$clone_url" != "$GH_REPO_URL" && "$repo_choice" == "1" ]]; then
                echo "⚠ 通过代理 clone 失败，尝试直连 GitHub..."
                if GIT_TERMINAL_PROMPT=0 git clone "$GH_REPO_URL" "$clone_dir"; then
                    clone_ok=true
                fi
            fi

            if [[ "$clone_ok" == true ]]; then
                INSTALL_MODE="local"
                DOTFILES_DIR="$clone_dir"
                mkdir -p "$DOTFILES_STATE_DIR"
                printf '%s\n' "$clone_dir" > "$DOTFILES_REPO_FILE"
                save_dot_preferences "local" "$DOTFILES_DIR" "$INSTALL_SHELL"
                echo "✔ 仓库 clone 成功并已保存为默认本地来源: $DOTFILES_DIR"
            else
                echo "⚠ git clone 失败，本次将使用远程在线模式。"
                INSTALL_MODE="online"
                DOTFILES_DIR=""
                ensure_cmd curl || true
            fi
        fi
    else
        INSTALL_MODE="online"
        DOTFILES_DIR=""
        ONLINE_RAW_BASE_URL=""
        ensure_cmd curl || true
        save_dot_preferences "online" "" "$INSTALL_SHELL"
        echo "✔ 已选择并保存默认配置来源: 远程在线模式"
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
    local explicit_default=0
    for ((i=0; i<${#options[@]}; i++)); do
        selected[i]=0
        # 选项前缀 "*" 表示默认选中（返回结果中会自动去掉前缀）
        if [[ "${options[i]}" == "*"* ]]; then
            options[i]="${options[i]#\*}"
            selected[i]=1
            explicit_default=1
        fi
        if [[ "${options[i]}" == "ALL"* ]]; then all_idx=$i; fi
        if [[ "${options[i]}" == "SKIP"* || "${options[i]}" == "Skip"* ]]; then skip_idx=$i; fi
    done

    # 默认选中 ALL (如果存在，且没有显式指定默认项)
    if (( all_idx >= 0 )) && (( explicit_default == 0 )); then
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
            else
                mkdir -p "$u_home/.config/dotfiles"
                printf '%s\n' "$DOTFILES_DIR" > "$u_home/.config/dotfiles/repo"
                chown -R "$target_u:$u_grp" "$u_home/.config/dotfiles"
            fi
        fi
        su - "$target_u" -c "dot"
    elif [[ "$INSTALL_MODE" == "local" && -f "$SCRIPT_DIR/setup.sh" ]]; then
        if [[ "$SCRIPT_DIR" == /root || "$SCRIPT_DIR" == /root/* ]]; then
            local handoff_repo="$u_home/.local/share/dotfiles"
            if [[ ! -d "$handoff_repo" ]]; then
                mkdir -p "$(dirname "$handoff_repo")"
                cp -a "$SCRIPT_DIR" "$handoff_repo"
                chown -R "$target_u:$u_grp" "$handoff_repo"
            fi
            su - "$target_u" -c "bash '$handoff_repo/setup.sh'"
        else
            su - "$target_u" -c "bash '$SCRIPT_DIR/setup.sh'"
        fi
    else
        local raw_base_fallback
        raw_base_fallback="${ONLINE_RAW_BASE_URL:-$(detect_raw_candidate)}"
        ensure_cmd curl || exit 1
        su - "$target_u" -c "curl -fsSL '${raw_base_fallback%/}/setup.sh' | bash"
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
    load_dot_preferences

    if [[ "$force_reselect" != true ]]; then
        if [[ "$SAVED_TARGET_SHELL" == "fish" || "$SAVED_TARGET_SHELL" == "bash" ]]; then
            INSTALL_SHELL="$SAVED_TARGET_SHELL"
            echo "✔ 已加载目标 Shell: $INSTALL_SHELL (可在 [2] 切换)"
            return 0
        elif [[ -n "$INSTALL_SHELL" ]]; then
            return 0
        fi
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

    save_dot_preferences "${SAVED_SOURCE_MODE:-$INSTALL_MODE}" "${SAVED_LOCAL_REPO:-$DOTFILES_DIR}" "$INSTALL_SHELL"
    echo "✔ 已保存目标 Shell: $INSTALL_SHELL"

    if [[ "$force_reselect" != true ]]; then
        echo ""
        echo "ℹ 可将 $INSTALL_SHELL 设置为默认登录 Shell；如不需要，请在下一步选择 N，稍后可在 [5] -> [9] 设置。"
        configure_default_shell "$INSTALL_SHELL" || true
    else
        echo "ℹ 如需设置默认登录 Shell，请使用主菜单 [5] -> [9]。"
    fi
}

###
# 设置默认登录 Shell（chsh）
###
configure_default_shell() {
    local target_shell="${1:-${INSTALL_SHELL:-bash}}"
    local target_user="${2:-${TARGET_USER:-${CURRENT_USER:-$(whoami)}}}"
    local shell_path=""

    echo "------------------------------"
    echo "=== 设置默认登录 Shell ==="

    case "$target_shell" in
        bash) shell_path=$(command -v bash 2>/dev/null || echo "/bin/bash") ;;
        fish) shell_path=$(command -v fish 2>/dev/null || echo "/usr/bin/fish") ;;
        /*) shell_path="$target_shell" ;;
        *)
            echo "❌ 不支持的 Shell: $target_shell"
            return 1
            ;;
    esac

    if ! id "$target_user" &>/dev/null; then
        echo "❌ 用户 $target_user 不存在。"
        return 1
    fi
    if [[ ! -x "$shell_path" ]]; then
        echo "❌ 未找到可执行的 $target_shell ($shell_path)。"
        if [[ "$target_shell" == "fish" ]]; then
            echo "   请先安装 fish: sudo apt install fish"
        fi
        return 1
    fi

    local current_shell
    current_shell=$(getent passwd "$target_user" 2>/dev/null | awk -F: '{print $NF}')
    local current_real shell_real
    current_real=$(readlink -f "$current_shell" 2>/dev/null || echo "$current_shell")
    shell_real=$(readlink -f "$shell_path" 2>/dev/null || echo "$shell_path")

    echo "用户: $target_user"
    echo "当前默认 Shell: ${current_shell:-未知}"
    echo "目标 Shell: $shell_path"

    if [[ "$current_shell" == "$shell_path" || ( -n "$current_real" && "$current_real" == "$shell_real" ) ]]; then
        echo "✔ $target_user 的默认 Shell 已经是 $target_shell。"
        return 0
    fi

    if ! _confirm_action "是否将 $target_user 的默认 Shell 设置为 $shell_path? (y/N)" "N"; then
        echo "⏭ 已取消。"
        return 0
    fi

    if ! grep -qx "$shell_path" /etc/shells 2>/dev/null; then
        echo "⚠ $shell_path 不在 /etc/shells 中，chsh 可能会拒绝。"
        if _confirm_action "是否将 $shell_path 追加到 /etc/shells? (Y/n)" "Y"; then
            ensure_sudo_ready || return 1
            if ! echo "$shell_path" | $SUDO tee -a /etc/shells >/dev/null; then
                echo "❌ 写入 /etc/shells 失败。"
                return 1
            fi
            echo "✔ 已添加 $shell_path 到 /etc/shells"
        else
            echo "⏭ 已取消。"
            return 0
        fi
    fi

    local chsh_ok=false
    if [[ "$EUID" -eq 0 ]]; then
        chsh -s "$shell_path" "$target_user" && chsh_ok=true
    elif [[ "$target_user" == "$(whoami)" ]]; then
        chsh -s "$shell_path" && chsh_ok=true
    else
        ensure_sudo_ready || return 1
        $SUDO chsh -s "$shell_path" "$target_user" && chsh_ok=true
    fi

    if [[ "$chsh_ok" != true ]]; then
        echo "❌ 设置默认 Shell 失败。"
        return 1
    fi

    local new_shell
    new_shell=$(getent passwd "$target_user" 2>/dev/null | awk -F: '{print $NF}')
    if [[ "$new_shell" == "$shell_path" ]]; then
        echo "✔ 已将 $target_user 的默认 Shell 设置为 $shell_path"
        echo "ℹ 重新登录后生效（当前会话仍使用 ${current_shell:-原 Shell}）。"
        return 0
    fi

    echo "❌ 设置后校验失败，当前仍为: ${new_shell:-未知}"
    return 1
}

run_backup() {
    local ask_confirm="${1:-true}"
    local backup_dir="$HOME/.config/dotfiles"
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_path="$backup_dir/$timestamp"

    local do_backup="Y"
    if [[ "$ask_confirm" == true ]]; then
        printf "是否备份现有的配置文件? (Y/n) "
        if read do_backup < /dev/tty; then :; else do_backup="Y"; echo ""; fi
        [[ -z "$do_backup" ]] && do_backup="Y"
    fi

    if [[ "$do_backup" =~ ^[Yy]$ ]]; then
        mkdir -p "$backup_path"
        local backup_files=()

        # 无论当前目标 Shell 是哪一种，都把两套配置纳入备份，
        # 避免在菜单中交叉安装 Bash / Fish 配置时丢失未选中的那一套。
        backup_files+=(".bashrc" ".aliases")
        backup_files+=(".config/fish/config.fish" ".config/fish/functions/aliases.fish" ".config/fish/fish_plugins")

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
        echo "   5) 卸载已安装的扩展 CLI / Fish 软件包 (多选移除)"
        echo "   0) 返回"
        printf "请输入序号 (0-5，默认 1): "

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
            5)
                uninstall_apt_packages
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
                    get_config_file ".config/starship.toml" "$HOME/.config/starship.toml" || true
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
    [[ -z "$INSTALL_SHELL" ]] && INSTALL_SHELL="fish"
    mkdir -p "$HOME/.config/fish/functions"
    if get_config_file ".config/fish/functions/aliases.fish" "$HOME/.config/fish/functions/aliases.fish"; then
        if command -v nvim &>/dev/null; then
            if ! grep -q 'abbr --add vim nvim' "$HOME/.config/fish/functions/aliases.fish" 2>/dev/null; then
                echo '' >> "$HOME/.config/fish/functions/aliases.fish"
                echo 'if type -q nvim' >> "$HOME/.config/fish/functions/aliases.fish"
                echo '    abbr --add vim nvim' >> "$HOME/.config/fish/functions/aliases.fish"
                echo 'end' >> "$HOME/.config/fish/functions/aliases.fish"
                echo "✔ 已添加 vim -> nvim 的 fish 缩写"
            else
                echo "ℹ aliases.fish 已包含 vim -> nvim 缩写"
            fi
        fi
        echo "✔ 已更新 ~/.config/fish/functions/aliases.fish"
        echo "ℹ 若当前处于 Fish 会话，可执行: source ~/.config/fish/functions/aliases.fish"
    else
        echo "⚠ 无法获取 aliases.fish，已保留原文件。"
        return 1
    fi
}

run_fish_config() {
    SHELL_RELOAD_HINT=true
    [[ -z "$INSTALL_SHELL" ]] && INSTALL_SHELL="fish"
    local selected_fish_cfg
    selected_fish_cfg=$(select_tools "Fish 配置文件安装" "ALL" "~/.config/fish/config.fish" "~/.config/fish/functions/aliases.fish" "~/.config/fish/fish_plugins" "~/.login_info.sh" "SKIP")

    if [[ "$selected_fish_cfg" == *"SKIP"* ]] || [[ -z "$selected_fish_cfg" ]]; then
        echo "⏭ 跳过 Fish 配置文件安装。"
    else
        echo "▶ 正在配置选中的 Fish 文件..."
        local fish_failed=false
        local fish_config_ok=false

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"config.fish"* ]]; then
            if get_config_file ".config/fish/config.fish" "$HOME/.config/fish/config.fish"; then
                fish_config_ok=true
                get_config_file ".config/starship-plain.toml" "$HOME/.config/starship-plain.toml" 2>/dev/null || true
                echo "✔ 已安装 ~/.config/fish/config.fish"
            else
                fish_failed=true
                echo "⚠ ~/.config/fish/config.fish 未安装，已保留原文件。"
            fi
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"aliases.fish"* ]]; then
            run_fish_aliases || fish_failed=true
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"config.fish"* ]]; then
            if [[ "$fish_config_ok" == true ]] && ! grep -q 'functions/aliases.fish' "$HOME/.config/fish/config.fish" 2>/dev/null; then
                echo '' >> "$HOME/.config/fish/config.fish"
                echo '    if test -f $HOME/.config/fish/functions/aliases.fish' >> "$HOME/.config/fish/config.fish"
                echo '        source $HOME/.config/fish/functions/aliases.fish' >> "$HOME/.config/fish/config.fish"
                echo '    end' >> "$HOME/.config/fish/config.fish"
                echo "✔ 已补充 fish 启动时加载 aliases.fish"
            fi
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *"fish_plugins"* ]]; then
            if get_config_file ".config/fish/fish_plugins" "$HOME/.config/fish/fish_plugins"; then
                echo "✔ 已安装 ~/.config/fish/fish_plugins"
            else
                fish_failed=true
                echo "⚠ ~/.config/fish/fish_plugins 未安装，已保留原文件。"
            fi
        fi

        if [[ "$selected_fish_cfg" == *"ALL"* || "$selected_fish_cfg" == *".login_info.sh"* ]]; then
            if get_config_file ".login_info.sh" "$HOME/.login_info.sh"; then
                echo "✔ 已安装 ~/.login_info.sh"
            else
                fish_failed=true
                echo "⚠ ~/.login_info.sh 未安装，已保留原文件。"
            fi
        fi

        if [[ "$fish_failed" == true ]]; then
            echo "⚠ Fish 配置安装存在失败项，失败的文件已保留原内容。"
        else
            echo "✔ Fish 选中的配置文件已全部配置完成。"
        fi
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
                local pre_omb_bashrc=""
                if [[ -f "$HOME/.bashrc" ]]; then
                    pre_omb_bashrc=$(mktemp)
                    TEMP_FILES+=("$pre_omb_bashrc")
                    cp -f "$HOME/.bashrc" "$pre_omb_bashrc"
                fi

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

                if [[ -n "$pre_omb_bashrc" && -s "$pre_omb_bashrc" ]]; then
                    if grep -q 'oh-my-bash\.sh' "$pre_omb_bashrc" 2>/dev/null; then
                        cp -f "$pre_omb_bashrc" "$HOME/.bashrc"
                        echo "✔ 已自动恢复原 ~/.bashrc（保留 dotfiles 配置，未被 OMB 默认模板覆盖）"
                    else
                        echo "ℹ 原 ~/.bashrc 已被 Oh My Bash 备份（~/.bashrc.omb-backup-*）；若需使用本仓库配置，请在菜单执行「安装 Bash 配置文件」。"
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
    [[ -z "$INSTALL_SHELL" ]] && INSTALL_SHELL="bash"
    if get_config_file ".aliases" "$HOME/.aliases"; then
        if command -v nvim &>/dev/null; then
            if ! grep -q "alias vim='nvim'" "$HOME/.aliases" 2>/dev/null; then
                echo "alias vim='nvim'" >> "$HOME/.aliases"
                echo "✔ 已添加 alias vim='nvim' 到 ~/.aliases"
            else
                echo "ℹ .aliases 已包含 vim -> nvim 别名"
            fi
        fi
        echo "✔ 已更新 ~/.aliases"
        echo "ℹ 若当前处于 Bash 会话，可执行: source ~/.aliases"
    else
        echo "⚠ 无法获取 .aliases，已保留原文件。"
        return 1
    fi
}

run_bash_config() {
    SHELL_RELOAD_HINT=true
    [[ -z "$INSTALL_SHELL" ]] && INSTALL_SHELL="bash"
    local selected_bash_cfg
    selected_bash_cfg=$(select_tools "Bash 配置文件安装" "ALL" "~/.bashrc" "~/.aliases" "~/.login_info.sh" "SKIP")

    if [[ "$selected_bash_cfg" == *"SKIP"* ]] || [[ -z "$selected_bash_cfg" ]]; then
        echo "⏭ 跳过 Bash 配置文件安装。"
    else
        echo "▶ 正在配置选中的 Bash 文件..."
        local bash_failed=false

        if [[ "$selected_bash_cfg" == *"ALL"* || "$selected_bash_cfg" == *".bashrc"* ]]; then
            if get_config_file ".bashrc" "$HOME/.bashrc"; then
                get_config_file ".config/starship-plain.toml" "$HOME/.config/starship-plain.toml" 2>/dev/null || true
                echo "✔ 已安装 ~/.bashrc"
            else
                bash_failed=true
                echo "⚠ ~/.bashrc 未安装，已保留原文件。"
            fi
        fi

        if [[ "$selected_bash_cfg" == *"ALL"* || "$selected_bash_cfg" == *".aliases"* ]]; then
            run_bash_aliases || bash_failed=true
        fi

        if [[ "$selected_bash_cfg" == *"ALL"* || "$selected_bash_cfg" == *".login_info.sh"* ]]; then
            if get_config_file ".login_info.sh" "$HOME/.login_info.sh"; then
                echo "✔ 已安装 ~/.login_info.sh"
            else
                bash_failed=true
                echo "⚠ ~/.login_info.sh 未安装，已保留原文件。"
            fi
        fi

        if [[ "$bash_failed" == true ]]; then
            echo "⚠ Bash 配置安装存在失败项，失败的文件已保留原内容。"
        else
            echo "✔ Bash 选中的配置文件已全部配置完成。"
        fi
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
        local existing_git_name existing_git_email existing_git_key
        # 必须在写入模板前读取，否则会被仓库自带的 bot 身份覆盖
        existing_git_name=$(git config --global user.name 2>/dev/null || true)
        existing_git_email=$(git config --global user.email 2>/dev/null || true)
        existing_git_key=$(git config --global user.signingkey 2>/dev/null || true)

        echo "▶ 正在配置 Git 配置..."
        local git_cfg_ok=true
        get_config_file ".gitconfig" "$HOME/.gitconfig" || git_cfg_ok=false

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

        if [[ "$git_cfg_ok" == true ]]; then
            echo "✔ Git 配置已安装。"
        else
            echo "⚠ Git 配置文件获取失败，已保留现有配置并写入用户信息。"
        fi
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
        local ghostty_ok=true
        get_config_file ".config/ghostty/config.ghostty" "$HOME/.config/ghostty/config.ghostty" || ghostty_ok=false
        get_config_file ".config/ghostty/auto/theme.ghostty" "$HOME/.config/ghostty/auto/theme.ghostty" || ghostty_ok=false
        if [[ "$ghostty_ok" == true ]]; then
            echo "✔ Ghostty 配置已安装。"
        else
            echo "⚠ Ghostty 配置存在下载失败项，失败的文件已保留原内容。"
        fi
    else
        echo "⏭ 跳过 Ghostty 配置。"
    fi
    echo "------------------------------"
}

###
# Rime / Fcitx5-Rime / IBus-Rime 输入法安装与配置
# 支持五笔 86 (wubi86)、五笔·拼音 (wubi_pinyin) 等常见码表，支持从 eallion/rime 在线安装或内置通用模板
###
_backup_rime_target_files() {
    local backup_tag="rime_$(date +%Y%m%d_%H%M%S)"
    local backup_root="$DOTFILES_STATE_DIR/$backup_tag"
    local backed=0
    local file_path
    for file_path in "$@"; do
        if [[ -f "$file_path" ]]; then
            local rel_path="${file_path#$HOME/}"
            [[ "$rel_path" == "$file_path" ]] && rel_path="abs${file_path}"
            mkdir -p "$backup_root/$(dirname "$rel_path")"
            cp -f "$file_path" "$backup_root/$rel_path"
            ((backed++)) || true
        fi
    done
    if [[ $backed -gt 0 ]]; then
        echo "✔ 已备份 $backed 个原有 Rime/Fcitx5 文件至: $backup_root"
    fi
}

_is_valid_rime_repo_dir() {
    local d="$1"
    [[ -n "$d" && -d "$d/rime" ]] && { [[ -f "$d/rime/default.custom.yaml" ]] || [[ -f "$d/rime/wubi_pinyin.custom.yaml" ]]; }
}

_write_rime_default_custom_yaml() {
    local target_rime_dir="$1"
    shift
    local schemas=("$@")
    mkdir -p "$target_rime_dir"
    {
        echo "patch:"
        echo "  schema_list:"
        local s
        for s in "${schemas[@]}"; do
            echo "    - {schema: $s}"
        done
    } > "$target_rime_dir/default.custom.yaml"
    echo "✔ 已生成 $target_rime_dir/default.custom.yaml (启用方案: ${schemas[*]})"
}

_write_rime_fcitx5_app_options() {
    local target_rime_dir="$1"
    mkdir -p "$target_rime_dir"
    cat > "$target_rime_dir/fcitx5.custom.yaml" <<'EOF'
# Fcitx5-Rime 前端配置：终端、编辑器与 CLI/AI 工具默认英文状态
# encoding: utf-8

patch:
  "app_options/com.mitchellh.ghostty":
    ascii_mode: true
  "app_options/ghostty":
    ascii_mode: true
  "app_options/org.gnome.Ptyxis":
    ascii_mode: true
  "app_options/ptyxis":
    ascii_mode: true
  "app_options/kitty":
    ascii_mode: true
  "app_options/org.wezfurlong.wezterm":
    ascii_mode: true
  "app_options/Alacritty":
    ascii_mode: true
  "app_options/tabby":
    ascii_mode: true
  "app_options/Tabby":
    ascii_mode: true
  "app_options/code":
    ascii_mode: true
  "app_options/Code":
    ascii_mode: true
  "app_options/com.visualstudio.code":
    ascii_mode: true
  "app_options/code-oss":
    ascii_mode: true
  "app_options/antigravity":
    ascii_mode: true
  "app_options/Antigravity":
    ascii_mode: true
  "app_options/antigravity-ide":
    ascii_mode: true
  "app_options/Antigravity-IDE":
    ascii_mode: true
  "app_options/com.google.antigravity":
    ascii_mode: true
  "app_options/claude-desktop":
    ascii_mode: true
  "app_options/Claude":
    ascii_mode: true
  "app_options/claude":
    ascii_mode: true
  "app_options/chatgpt":
    ascii_mode: true
  "app_options/ChatGPT":
    ascii_mode: true
  "app_options/codex":
    ascii_mode: true
  "app_options/Codex":
    ascii_mode: true
  "app_options/opencode":
    ascii_mode: true
  "app_options/OpenCode":
    ascii_mode: true
EOF
    echo "✔ 已写入终端/编辑器默认英文补丁: $target_rime_dir/fcitx5.custom.yaml"
}

_write_rime_wubi_schema_custom() {
    local target_rime_dir="$1"
    local schema_id="$2"
    local symbols_preset="symbols"
    [[ -f "$target_rime_dir/mysymbols.yaml" ]] && symbols_preset="mysymbols"

    {
        printf '# Rime %s 调优配置\n' "$schema_id"
        printf '# encoding: utf-8\n\n'
        printf 'patch:\n'
        printf '  punctuator/import_preset: %s\n' "$symbols_preset"
        cat <<'EOF'
  recognizer/patterns/punct: "^/([0-9]0?|[A-Za-z]*)$"

  punctuator/half_shape:
    "!": {commit: "！"}
    "\"": {pair: ["“", "”"]}
    "#": "#"
    "$": ["￥", "$", "€", "£", "¥", "¢", "¤"]
    "%": "%"
    "&": "&"
    "'": {pair: ["‘", "’"]}
    "(": "（"
    ")": "）"
    "*": "*"
    "+": "+"
    ",": {commit: "，"}
    "-": "-"
    ".": {commit: "。"}
    "/": ["/", "／", "÷"]
    ":": {commit: "："}
    ";": {commit: "；"}
    "<": ["《", "<", "〈", "«", "‹"]
    "=": "="
    ">": ["》", ">", "〉", "»", "›"]
    "?": {commit: "？"}
    "@": "@"
    "[": ["「", "【", "〔", "［"]
    "\\": ["、", "\\", "·", "＼"]
    "]": ["」", "】", "〕", "］"]
    "^": {commit: "……"}
    "_": "——"
    "`": "`"
    "{": ["『", "〖", "｛"]
    "|": "|"
    "}": ["』", "〗", "｝"]
    "~": ["~", "～"]
EOF
        if [[ "$schema_id" == "wubi_pinyin" ]]; then
            cat <<'EOF'

  # 关闭反引号反查并启用增广字符集
  recognizer/patterns/reverse_lookup: ""
  "switches/@2/reset": 1
EOF
        fi
        cat <<'EOF'

  translator/enable_user_dict: false
  translator/enable_completion: false
  translator/enable_sentence: false
  menu/page_size: 5
  speller/auto_select: false

  "key_binder/bindings":
    - { when: has_menu, accept: semicolon, send: 2 }
    - { when: has_menu, accept: apostrophe, send: 3 }
EOF
    } > "$target_rime_dir/${schema_id}.custom.yaml"
    echo "✔ 已写入五笔调优配置: $target_rime_dir/${schema_id}.custom.yaml"
}

_write_builtin_fcitx5_base_config() {
    local fcitx5_cfg_dir="$1"
    mkdir -p "$fcitx5_cfg_dir"

    cat > "$fcitx5_cfg_dir/config" <<'EOF'
[Hotkey]
EnumerateWithTriggerKeys=True
EnumerateSkipFirst=True
ModifierOnlyKeyTimeout=250

[Hotkey/TriggerKeys]
0=Shift+Shift_L

[Hotkey/ActivateKeys]
0=Shift+Shift_L

[Hotkey/PrevPage]
0=Up

[Hotkey/NextPage]
0=Down

[Hotkey/PrevCandidate]
0=Shift+Tab

[Hotkey/NextCandidate]
0=Tab

[Hotkey/TogglePreedit]
0=Control+Alt+P

[Behavior]
ActiveByDefault=True
resetStateWhenFocusIn=Program
ShareInputState=Program
PreeditEnabledByDefault=True
ShowInputMethodInformation=True
showInputMethodInformationWhenFocusIn=False
CompactInputMethodInformation=True
ShowFirstInputMethodInformation=True
DefaultPageSize=5
OverrideXkbOption=False
PreloadInputMethod=True
AllowInputMethodForPassword=False
ShowPreeditForPassword=False
AutoSavePeriod=30
EOF

    cat > "$fcitx5_cfg_dir/profile" <<'EOF'
[Groups/0]
Name=默认
Default Layout=cn
DefaultIM=rime

[Groups/0/Items/0]
Name=keyboard-cn
Layout=

[Groups/0/Items/1]
Name=rime
Layout=

[GroupOrder]
0=默认
EOF
    echo "✔ 已写入 Fcitx5 行为与输入法配置 ($fcitx5_cfg_dir/config, profile)"
}

_install_rime_ice_via_plum() {
    local target_rime_dir="$1"
    ensure_cmd git || return 1
    ensure_cmd curl || return 1
    ensure_github_proxy

    local plum_tmp
    plum_tmp=$(mktemp -d)
    TEMP_FILES+=("$plum_tmp")

    local plum_repo="https://github.com/rime/plum.git"
    local plum_url
    plum_url=$(apply_gh_proxy "$plum_repo")

    echo "▶ 正在获取东风破 (plum) 以安装雾凇拼音 (iDvel/rime-ice)..."
    if ! GIT_TERMINAL_PROMPT=0 git clone --depth 1 "$plum_url" "$plum_tmp/plum" 2>/dev/null; then
        if [[ "$plum_url" != "$plum_repo" ]]; then
            echo "⚠ 加速节点克隆 plum 失败，尝试直连 GitHub..."
            GIT_TERMINAL_PROMPT=0 git clone --depth 1 "$plum_repo" "$plum_tmp/plum" || { echo "❌ 获取 plum 失败，跳过雾凇拼音。"; return 1; }
        else
            echo "❌ 获取 plum 失败，跳过雾凇拼音。"
            return 1
        fi
    fi

    if [[ -n "$GH_PROXY" && -f "$plum_tmp/plum/rime-install" ]]; then
        sed -i "s|https://github.com/|${GH_PROXY}https://github.com/|g" "$plum_tmp/plum/rime-install" 2>/dev/null || true
    fi

    mkdir -p "$target_rime_dir"
    if (cd "$plum_tmp/plum" && rime_dir="$target_rime_dir" bash rime-install iDvel/rime-ice); then
        echo "✔ 雾凇拼音 (rime_ice) 已安装至 $target_rime_dir"
    else
        echo "⚠ 雾凇拼音 (rime_ice) 通过 Plum 安装未成功，请检查 GitHub 连通性。"
    fi
}

_sync_from_eallion_rime_repo() {
    local repo_root="$1"
    local target_rime_dir="$2"
    local fcitx5_cfg_dir="$3"
    local frontend="$4"

    mkdir -p "$target_rime_dir"
    local f
    for f in "$repo_root/rime/"*.custom.yaml "$repo_root/rime/mysymbols.yaml" "$repo_root/rime/custom_phrase.txt"; do
        [[ -f "$f" ]] || continue
        local base_name
        base_name=$(basename "$f")
        if [[ "$base_name" == "squirrel.custom.yaml" || "$base_name" == "weasel.custom.yaml" ]]; then
            continue
        fi
        if [[ "$frontend" == "ibus" && "$base_name" == "fcitx5.custom.yaml" ]]; then
            continue
        fi
        cp -f "$f" "$target_rime_dir/$base_name"
        echo "✔ 已同步 Rime 文件: $target_rime_dir/$base_name"
    done

    if [[ "$frontend" == "fcitx5" && -d "$repo_root/fcitx5" ]]; then
        mkdir -p "$fcitx5_cfg_dir"
        if [[ -f "$repo_root/fcitx5/config" ]]; then
            cp -f "$repo_root/fcitx5/config" "$fcitx5_cfg_dir/config"
            echo "✔ 已同步 Fcitx5 配置: $fcitx5_cfg_dir/config"
        fi
        if [[ -f "$repo_root/fcitx5/profile" ]]; then
            cp -f "$repo_root/fcitx5/profile" "$fcitx5_cfg_dir/profile"
            echo "✔ 已同步 Fcitx5 列表: $fcitx5_cfg_dir/profile"
        fi
    fi
}

run_rime_config() {
    local ask_install="${1:-true}"
    local desktop_hint="当前环境未检测到图形界面 DISPLAY/WAYLAND_DISPLAY"
    if [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]]; then
        desktop_hint="检测到桌面会话 (${XDG_CURRENT_DESKTOP:-Linux Desktop})"
    fi

    if [[ "$ask_install" == true ]]; then
        local install_rime="N"
        printf "是否安装并配置 Rime 输入法 (Fcitx5-Rime / IBus-Rime，%s)? (y/N) " "$desktop_hint"
        if read install_rime < /dev/tty 2>/dev/null; then :; else install_rime="N"; echo ""; fi
        if [[ ! "$install_rime" =~ ^[Yy]$ ]]; then
            echo "⏭ 跳过 Rime 输入法配置。"
            echo "------------------------------"
            return 0
        fi
    fi

    echo "=== Rime / Fcitx5-Rime 输入法安装与配置 ==="
    if [[ "$EUID" -eq 0 ]]; then
        echo "⚠ 注意: 当前以 root 身份运行，输入法用户配置应面向桌面登录的普通用户；若继续将写入 root 家目录。"
    fi

    echo "▶ 请选择 Rime 前端框架："
    echo "   1) Fcitx5 + fcitx5-rime (推荐，支持 Wayland / X11 与应用程序默认英文)"
    echo "   2) IBus + ibus-rime     (Ubuntu GNOME 原生框架)"
    echo "   3) 仅更新 Rime 方案与配置文件 (不安装前端 APT 包)"
    echo "   0) 跳过"
    printf "请输入序号 (0-3，默认 1): "
    local fe_choice="1"
    if read fe_choice < /dev/tty 2>/dev/null; then :; else fe_choice="0"; echo ""; fi
    [[ -z "$fe_choice" ]] && fe_choice="1"

    local frontend="fcitx5"
    local install_frontend_pkgs=true
    local target_rime_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fcitx5/rime"
    local fcitx5_cfg_dir="${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5"

    case "$fe_choice" in
        1)
            frontend="fcitx5"
            install_frontend_pkgs=true
            target_rime_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fcitx5/rime"
            ;;
        2)
            frontend="ibus"
            install_frontend_pkgs=true
            target_rime_dir="${XDG_CONFIG_HOME:-$HOME/.config}/ibus/rime"
            ;;
        3)
            install_frontend_pkgs=false
            printf "目标 Rime 目录属于: 1) Fcitx5 (~/.local/share/fcitx5/rime，默认)  2) IBus (~/.config/ibus/rime)? [1/2]: "
            local dir_choice="1"
            if read dir_choice < /dev/tty 2>/dev/null; then :; else dir_choice="1"; echo ""; fi
            if [[ "$dir_choice" == "2" ]]; then
                frontend="ibus"
                target_rime_dir="${XDG_CONFIG_HOME:-$HOME/.config}/ibus/rime"
            else
                frontend="fcitx5"
                target_rime_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fcitx5/rime"
            fi
            ;;
        0|q|Q)
            echo "⏭ 已跳过 Rime 输入法配置。"
            echo "------------------------------"
            return 0
            ;;
        *)
            echo "⚠ 无效输入，默认选择 Fcitx5 + fcitx5-rime。"
            ;;
    esac

    echo "------------------------------"
    echo "▶ 请选择要启用的 Rime 码表 / 输入方案 (支持空格或逗号多选，直接回车默认 1):"
    echo "   1) wubi_pinyin         (五笔·拼音，推荐：五笔+拼音混输/反查)"
    echo "   2) wubi86              (五笔 86 版)"
    echo "   3) pinyin_simp         (袖珍简化字拼音)"
    echo "   4) luna_pinyin_simp    (朙月拼音·简化字)"
    echo "   5) double_pinyin_flypy (小鹤双拼)"
    echo "   6) double_pinyin       (自然码双拼)"
    echo "   7) wubi_trad           (五笔 86·简入繁出)"
    echo "   8) rime_ice            (雾凇拼音，通过官方 Plum 从 GitHub 安装)"
    echo "   0) 跳过"
    printf "请输入方案序号 (默认 1): "

    local schema_input="1"
    if read schema_input < /dev/tty 2>/dev/null; then :; else schema_input="1"; echo ""; fi
    schema_input=$(echo "${schema_input:-1}" | tr ',' ' ')
    [[ -z "$schema_input" ]] && schema_input="1"

    local selected_schemas=()
    local need_wubi_pkg=false
    local need_pinyin_simp_pkg=false
    local need_luna_pinyin_pkg=false
    local need_double_pinyin_pkg=false
    local need_rime_ice=false

    local tok
    for tok in $schema_input; do
        case "$tok" in
            0)
                echo "⏭ 已取消 Rime 配置。"
                echo "------------------------------"
                return 0
                ;;
            1)
                selected_schemas+=("wubi_pinyin")
                need_wubi_pkg=true
                need_pinyin_simp_pkg=true
                ;;
            2)
                selected_schemas+=("wubi86")
                need_wubi_pkg=true
                ;;
            3)
                selected_schemas+=("pinyin_simp")
                need_pinyin_simp_pkg=true
                ;;
            4)
                selected_schemas+=("luna_pinyin_simp")
                need_luna_pinyin_pkg=true
                ;;
            5)
                selected_schemas+=("double_pinyin_flypy")
                need_double_pinyin_pkg=true
                need_luna_pinyin_pkg=true
                ;;
            6)
                selected_schemas+=("double_pinyin")
                need_double_pinyin_pkg=true
                need_luna_pinyin_pkg=true
                ;;
            7)
                selected_schemas+=("wubi_trad")
                need_wubi_pkg=true
                ;;
            8)
                selected_schemas+=("rime_ice")
                need_rime_ice=true
                ;;
            *)
                echo "⚠ 忽略无效方案编号: $tok"
                ;;
        esac
    done

    if [[ ${#selected_schemas[@]} -eq 0 ]]; then
        selected_schemas=("wubi_pinyin")
        need_wubi_pkg=true
        need_pinyin_simp_pkg=true
    fi

    local unique_schemas=()
    local s
    for s in "${selected_schemas[@]}"; do
        if [[ " ${unique_schemas[*]} " != *" $s "* ]]; then
            unique_schemas+=("$s")
        fi
    done

    local apt_pkgs=()
    if [[ "$install_frontend_pkgs" == true ]]; then
        if [[ "$frontend" == "fcitx5" ]]; then
            apt_pkgs+=("fcitx5" "fcitx5-rime" "librime-bin")
            local install_qt_cfg="Y"
            printf "是否同时安装 fcitx5-config-qt 图形配置工具与 im-config? (Y/n) "
            if read install_qt_cfg < /dev/tty 2>/dev/null; then :; else install_qt_cfg="Y"; echo ""; fi
            [[ -z "$install_qt_cfg" ]] && install_qt_cfg="Y"
            if [[ "$install_qt_cfg" =~ ^[Yy]$ ]]; then
                apt_pkgs+=("fcitx5-config-qt" "im-config")
            fi
            if [[ "${XDG_CURRENT_DESKTOP:-}" == *GNOME* ]]; then
                local install_kimpanel="Y"
                printf "检测到 GNOME 桌面，是否安装 gnome-shell-extension-kimpanel 以在 Wayland 下更好显示候选框? (Y/n) "
                if read install_kimpanel < /dev/tty 2>/dev/null; then :; else install_kimpanel="Y"; echo ""; fi
                [[ -z "$install_kimpanel" ]] && install_kimpanel="Y"
                if [[ "$install_kimpanel" =~ ^[Yy]$ ]]; then
                    apt_pkgs+=("gnome-shell-extension-kimpanel")
                fi
            fi
        else
            apt_pkgs+=("ibus" "ibus-rime" "librime-bin")
        fi
    fi

    [[ "$need_wubi_pkg" == true ]] && apt_pkgs+=("rime-data-wubi")
    [[ "$need_pinyin_simp_pkg" == true ]] && apt_pkgs+=("rime-data-pinyin-simp")
    [[ "$need_luna_pinyin_pkg" == true ]] && apt_pkgs+=("rime-data-luna-pinyin")
    [[ "$need_double_pinyin_pkg" == true ]] && apt_pkgs+=("rime-data-double-pinyin")

    if [[ ${#apt_pkgs[@]} -gt 0 ]]; then
        ensure_sudo_ready || return 1
        ensure_apt_updated
        echo "▶ 正在通过 apt 安装 Rime 软件包: ${apt_pkgs[*]}"
        $SUDO apt-get install -y "${apt_pkgs[@]}" || echo "⚠ 部分软件包安装失败，请检查软件源（确保已启用 Ubuntu universe 源）。"
    fi

    if [[ "$need_rime_ice" == true ]]; then
        _install_rime_ice_via_plum "$target_rime_dir" || true
    fi

    _backup_rime_target_files \
        "$target_rime_dir/default.custom.yaml" \
        "$target_rime_dir/wubi_pinyin.custom.yaml" \
        "$target_rime_dir/wubi86.custom.yaml" \
        "$target_rime_dir/fcitx5.custom.yaml" \
        "$fcitx5_cfg_dir/config" \
        "$fcitx5_cfg_dir/profile"

    local config_source="builtin"
    local external_rime_dir=""

    echo "------------------------------"
    echo "▶ 请选择 Rime / Fcitx5 配置文件来源："
    echo "   1) 从 eallion/rime 在线拉取安装 (推荐，含自定义短语、符号表、五笔拼音调优与默认英文)"
    echo "   2) 使用 dotfiles 内置通用模板 (不访问 GitHub，仅写入选中码表、Fcitx5 行为与默认英文)"
    echo "   3) 从已有本地 rime 目录同步 (如 ~/WorkSpace/rime)"
    printf "请输入序号 (1-3，默认 1): "
    local cfg_src_choice="1"
    if read cfg_src_choice < /dev/tty 2>/dev/null; then :; else cfg_src_choice="1"; echo ""; fi
    [[ -z "$cfg_src_choice" ]] && cfg_src_choice="1"

    case "$cfg_src_choice" in
        1)
            ensure_cmd git || true
            ensure_github_proxy
            if command -v git &>/dev/null; then
                local tmp_rime_repo=""
                tmp_rime_repo=$(mktemp -d)
                TEMP_FILES+=("$tmp_rime_repo")
                local clone_rime_url
                clone_rime_url=$(apply_gh_proxy "$RIME_REPO_URL")
                echo "▶ 正在在线拉取 eallion/rime 配置 ($clone_rime_url)..."
                if GIT_TERMINAL_PROMPT=0 git clone --depth 1 "$clone_rime_url" "$tmp_rime_repo/rime" 2>/dev/null; then
                    :
                elif [[ "$clone_rime_url" != "$RIME_REPO_URL" ]]; then
                    echo "⚠ 代理拉取失败，尝试直连 GitHub..."
                    GIT_TERMINAL_PROMPT=0 git clone --depth 1 "$RIME_REPO_URL" "$tmp_rime_repo/rime" || true
                fi

                if _is_valid_rime_repo_dir "$tmp_rime_repo/rime"; then
                    external_rime_dir="$tmp_rime_repo/rime"
                    config_source="online_repo"
                else
                    echo "⚠ 无法在线拉取 eallion/rime 仓库，已回退使用内置通用模板。"
                fi
            else
                echo "⚠ git 不可用，已回退使用内置通用模板。"
            fi
            ;;
        3)
            printf "请输入本地 rime 仓库路径: "
            local local_rime_input=""
            if read local_rime_input < /dev/tty 2>/dev/null; then :; else local_rime_input=""; echo ""; fi
            local_rime_input="${local_rime_input/#\~/$HOME}"
            if _is_valid_rime_repo_dir "$local_rime_input"; then
                external_rime_dir="$local_rime_input"
                config_source="local_repo"
            else
                echo "⚠ 未在 '$local_rime_input' 找到有效 rime 配置目录，将回退使用内置通用模板。"
            fi
            ;;
        *)
            config_source="builtin"
            ;;
    esac

    if [[ "$config_source" == "online_repo" || "$config_source" == "local_repo" ]] && [[ -n "$external_rime_dir" ]]; then
        _sync_from_eallion_rime_repo "$external_rime_dir" "$target_rime_dir" "$fcitx5_cfg_dir" "$frontend"
    else
        if [[ "$frontend" == "fcitx5" ]]; then
            local write_fcitx5_base="Y"
            printf "是否写入推荐 Fcitx5 行为与单 Rime 输入法配置 (Shift 切换/按程序记忆状态)? (Y/n) "
            if read write_fcitx5_base < /dev/tty 2>/dev/null; then :; else write_fcitx5_base="Y"; echo ""; fi
            [[ -z "$write_fcitx5_base" ]] && write_fcitx5_base="Y"
            if [[ "$write_fcitx5_base" =~ ^[Yy]$ ]]; then
                _write_builtin_fcitx5_base_config "$fcitx5_cfg_dir"
            fi

            local write_app_opts="Y"
            printf "是否写入终端/编辑器/AI 工具默认英文补丁 (fcitx5.custom.yaml)? (Y/n) "
            if read write_app_opts < /dev/tty 2>/dev/null; then :; else write_app_opts="Y"; echo ""; fi
            [[ -z "$write_app_opts" ]] && write_app_opts="Y"
            if [[ "$write_app_opts" =~ ^[Yy]$ ]]; then
                _write_rime_fcitx5_app_options "$target_rime_dir"
            fi
        fi

        local need_wubi_tuning=false
        for s in "${unique_schemas[@]}"; do
            if [[ "$s" == "wubi86" || "$s" == "wubi_pinyin" ]]; then
                need_wubi_tuning=true
            fi
        done
        if [[ "$need_wubi_tuning" == true ]]; then
            local apply_wubi_tune="Y"
            printf "是否为所选五笔方案写入常用编码调优 (5 候选/分号单引号选重/关闭逐码提示/代码友好的英文标点)? (Y/n) "
            if read apply_wubi_tune < /dev/tty 2>/dev/null; then :; else apply_wubi_tune="Y"; echo ""; fi
            [[ -z "$apply_wubi_tune" ]] && apply_wubi_tune="Y"
            if [[ "$apply_wubi_tune" =~ ^[Yy]$ ]]; then
                for s in "${unique_schemas[@]}"; do
                    if [[ "$s" == "wubi86" || "$s" == "wubi_pinyin" ]]; then
                        _write_rime_wubi_schema_custom "$target_rime_dir" "$s"
                    fi
                done
            fi
        fi
    fi

    if [[ " ${unique_schemas[*]} " == *" wubi86 "* && ! -f "$target_rime_dir/wubi86.custom.yaml" ]]; then
        local sync_w86="Y"
        printf "检测到已启用 wubi86 且尚无 wubi86.custom.yaml，是否生成配套五笔 86 调优补丁? (Y/n) "
        if read sync_w86 < /dev/tty 2>/dev/null; then :; else sync_w86="Y"; echo ""; fi
        [[ -z "$sync_w86" ]] && sync_w86="Y"
        if [[ "$sync_w86" =~ ^[Yy]$ ]]; then
            _write_rime_wubi_schema_custom "$target_rime_dir" "wubi86"
        fi
    fi

    _write_rime_default_custom_yaml "$target_rime_dir" "${unique_schemas[@]}"

    if command -v im-config &>/dev/null && [[ "$install_frontend_pkgs" == true ]]; then
        local set_im_cfg="Y"
        printf "是否通过 im-config 将当前用户默认输入法框架设为 %s? (Y/n) " "$frontend"
        if read set_im_cfg < /dev/tty 2>/dev/null; then :; else set_im_cfg="Y"; echo ""; fi
        [[ -z "$set_im_cfg" ]] && set_im_cfg="Y"
        if [[ "$set_im_cfg" =~ ^[Yy]$ ]]; then
            im-config -n "$frontend" 2>/dev/null || echo "⚠ im-config -n $frontend 未成功，可稍后手动运行 im-config 选择 $frontend。"
            echo "✔ 已尝试将用户默认输入法框架设置为: $frontend"
        fi
    fi

    if command -v rime_deployer &>/dev/null && [[ -d /usr/share/rime-data ]]; then
        echo "▶ 正在使用 rime_deployer 预编译 Rime 方案缓存..."
        rime_deployer --build "$target_rime_dir" /usr/share/rime-data "$target_rime_dir/build" >/dev/null 2>&1 || true
    fi

    if [[ "$frontend" == "fcitx5" ]]; then
        if pgrep -x fcitx5 &>/dev/null; then
            echo "▶ 检测到 fcitx5 正在运行，正在热重载..."
            fcitx5 -r -d >/dev/null 2>&1 || true
        fi
        echo "✔ Fcitx5-Rime 配置完成 (Rime 目录: $target_rime_dir)。"
        echo "ℹ 使用提示: 注销桌面重新登录后生效；X11/XWayland 应用如无法唤出，可检查 im-config 与 XMODIFIERS=@im=fcitx；输入状态按 Ctrl + ~ 可切换已选码表或重新部署。"
    else
        if pgrep -x ibus-daemon &>/dev/null; then
            echo "▶ 正在重启 ibus-daemon 以加载 Rime..."
            ibus restart >/dev/null 2>&1 || true
        fi
        echo "✔ IBus-Rime 配置完成 (Rime 目录: $target_rime_dir)。"
        echo "ℹ 使用提示: 请在 GNOME 设置 -> 键盘 -> 输入源 中添加「中文 (Rime)」，按 Ctrl + ~ 可切换已选码表或重新部署。"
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
# 校验 SSH 公钥（支持 OpenSSH 10+ 的 ML-DSA 等新算法）
###
_is_valid_ssh_pubkey() {
    local key_line="${1:-}"
    key_line="${key_line%$'\r'}"
    [[ -n "$key_line" ]] || return 1

    # 结构兜底：<类型> <base64> [注释]，SSH 公钥的 base64 均以 AAAA 开头
    if [[ ! "$key_line" =~ ^[A-Za-z0-9][A-Za-z0-9@._+-]*[[:space:]]+AAAA[A-Za-z0-9+/]+=*([[:space:]]+.*)?$ ]]; then
        return 1
    fi

    # 优先用 ssh-keygen 做权威校验，自动兼容 ssh-ed25519、ssh-mldsa44-ed25519、sk-* 等全部类型
    if command -v ssh-keygen &>/dev/null; then
        printf '%s\n' "$key_line" | ssh-keygen -l -f - &>/dev/null
        return $?
    fi

    # 无 ssh-keygen 时回退到已知类型白名单
    [[ "$key_line" =~ ^(ssh-(rsa|dss|ed25519|mldsa[0-9]+(-[a-z0-9]+)?)|ecdsa-sha2-|sk-|webauthn-sk-) ]]
}

###
# CIDR 校验（IPv4 / IPv6）
###
_is_valid_ipv4_cidr() {
    local cidr="${1:-}"
    [[ "$cidr" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(/([0-9]{1,2}))?$ ]] || return 1
    local a=$((10#${BASH_REMATCH[1]}))
    local b=$((10#${BASH_REMATCH[2]}))
    local c=$((10#${BASH_REMATCH[3]}))
    local d=$((10#${BASH_REMATCH[4]}))
    local prefix=32
    if [[ -n "${BASH_REMATCH[6]}" ]]; then
        prefix=$((10#${BASH_REMATCH[6]}))
    fi
    (( a <= 255 && b <= 255 && c <= 255 && d <= 255 && prefix <= 32 ))
}

_is_valid_ipv6_cidr() {
    local cidr="${1:-}"
    local addr prefix
    [[ "$cidr" == *:* ]] || return 1

    if [[ "$cidr" == */* ]]; then
        addr="${cidr%/*}"
        prefix="${cidr##*/}"
        [[ "$prefix" =~ ^[0-9]{1,3}$ ]] || return 1
        (( 10#$prefix <= 128 )) || return 1
    else
        addr="$cidr"
    fi

    # 支持 IPv4-mapped IPv6（如 ::ffff:192.168.1.0），转换为两个占位 hextet 后统一校验
    if [[ "$addr" == *.* ]]; then
        local ipv4_tail="${addr##*:}"
        _is_valid_ipv4_cidr "$ipv4_tail" || return 1
        addr="${addr%:*}:0:0"
    fi

    [[ "$addr" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
    # 最多只能出现一次 "::" 压缩
    if [[ "$addr" == *::*::* ]]; then
        return 1
    fi

    local -a hextets=()
    IFS=':' read -r -a hextets <<< "$addr"
    local hextet count=0
    for hextet in "${hextets[@]}"; do
        [[ -z "$hextet" ]] && continue
        [[ "$hextet" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
        count=$((count + 1))
    done

    if [[ "$addr" == *::* ]]; then
        (( count <= 7 ))
    else
        (( count == 8 ))
    fi
}

_is_valid_cidr() {
    local cidr="${1:-}"
    [[ -n "$cidr" ]] || return 1
    if [[ "$cidr" == *:* ]]; then
        _is_valid_ipv6_cidr "$cidr"
    else
        _is_valid_ipv4_cidr "$cidr"
    fi
}

_ssh_allowlist_add() {
    local cidr="${1:-}"
    local existing
    for existing in "${SSH_ALLOWED_CIDRS[@]}"; do
        [[ "$existing" == "$cidr" ]] && return 0
    done
    SSH_ALLOWED_CIDRS+=("$cidr")
}

select_ssh_allowed_cidrs() {
    SSH_ALLOWED_CIDRS=()
    echo ""
    echo "⚠ 默认仅允许 10.10.10.0/24；如你从公网或其它网段连接，请务必一并加入，否则重启 SSH 后将无法登录。"
    echo "可选的来源网段:"
    echo "   10.10.10.0/24   默认，常用自建内网"
    echo "   192.168.0.0/16  常见家庭 / 办公局域网"
    echo "   100.64.0.0/10   Tailscale / CGNAT"
    echo "   172.16.0.0/12   Docker 默认网桥 / 阿里云 VPC"
    echo "   10.0.0.0/8      阿里云经典网络 / 大型内网"
    echo "   CUSTOM          自定义 CIDR"
    echo "   SKIP            不限制来源网段"
    echo ""

    local selected
    selected=$(select_tools "选择 SSH 允许来源网段 (默认已选中 10.10.10.0/24，空格可多选)" \
        "*10.10.10.0/24" \
        "192.168.0.0/16" \
        "100.64.0.0/10" \
        "172.16.0.0/12" \
        "10.0.0.0/8" \
        "CUSTOM(自定义)" \
        "SKIP (不限制来源网段)")

    local item custom
    for item in $selected; do
        case "$item" in
            SKIP)
                SSH_ALLOWED_CIDRS=()
                echo "ℹ 不限制 SSH 来源网段。"
                return 0
                ;;
            CUSTOM*)
                printf "请输入自定义 CIDR（多个用逗号或空格分隔）: "
                custom=""
                if read -r custom < /dev/tty 2>/dev/null; then :; else custom=""; echo ""; fi
                custom="${custom//，/,}"
                custom="${custom//；/,}"
                custom="${custom//;/,}"
                custom="${custom//,/ }"
                local custom_item
                for custom_item in $custom; do
                    if _is_valid_cidr "$custom_item"; then
                        _ssh_allowlist_add "$custom_item"
                    else
                        echo "⚠ 忽略无效 CIDR: $custom_item"
                    fi
                done
                ;;
            *)
                if _is_valid_cidr "$item"; then
                    _ssh_allowlist_add "$item"
                else
                    echo "⚠ 忽略无效 CIDR: $item"
                fi
                ;;
        esac
    done

    if [[ ${#SSH_ALLOWED_CIDRS[@]} -eq 0 ]]; then
        echo "⚠ 未选择有效网段，使用默认 10.10.10.0/24。"
        _ssh_allowlist_add "10.10.10.0/24"
    fi

    # 自动放行本机回环，避免 ssh localhost / 本地转发被误伤
    _ssh_allowlist_add "127.0.0.1/32"
    _ssh_allowlist_add "::1/128"

    echo "✔ 允许访问 SSH 的来源网段: ${SSH_ALLOWED_CIDRS[*]}"
    echo "ℹ 已自动放行本机回环 127.0.0.1/32 与 ::1/128。"
    if [[ -n "${SSH_CONNECTION:-}" ]]; then
        echo "ℹ 当前 SSH 来源 IP: ${SSH_CONNECTION%% *}（请确认它在上面的允许网段内）。"
    fi
}

###
# 写入/清理传统 sshd_config 中的来源网段限制块
###
_apply_sshd_allowlist() {
    local cfg_file="$1"
    local allow_block="${2:-}"
    local begin_marker="# BEGIN dotfiles ssh allowlist"
    local end_marker="# END dotfiles ssh allowlist"
    local tmp_file

    tmp_file=$(mktemp) || return 1
    if ! $SUDO awk -v begin="$begin_marker" -v end="$end_marker" -v block="$allow_block" '
        $0 == begin { skip = 1; next }
        skip { if ($0 == end) skip = 0; next }
        { print }
        END {
            if (block != "") {
                print ""
                print block
            }
        }
    ' "$cfg_file" > "$tmp_file"; then
        rm -f "$tmp_file"
        return 1
    fi

    if ! $SUDO cp "$tmp_file" "$cfg_file"; then
        rm -f "$tmp_file"
        return 1
    fi
    rm -f "$tmp_file"
    return 0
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

        local SSH_ALLOWED_CIDRS=()
        select_ssh_allowed_cidrs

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
                    local gh_keys valid_keys key_count raw_key
                    gh_keys=$(curl -fsSL --connect-timeout 5 -m 15 "$proxied_gh_keys_url" 2>/dev/null || curl -fsSL --connect-timeout 5 -m 15 "$gh_keys_url" 2>/dev/null || true)
                    valid_keys=""
                    key_count=0
                    while IFS= read -r raw_key; do
                        raw_key="${raw_key%$'\r'}"
                        [[ -z "$raw_key" ]] && continue
                        if _is_valid_ssh_pubkey "$raw_key"; then
                            valid_keys+="${raw_key}"$'\n'
                            key_count=$((key_count + 1))
                        fi
                    done <<< "$gh_keys"
                    if [[ "$key_count" -gt 0 ]]; then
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
                echo "提示: 支持 ssh-ed25519、ssh-rsa、ecdsa-*、sk-*、ssh-mldsa44-ed25519 等类型"
                tput cnorm 2>/dev/null || true
                printf "SSH 公钥: "
                local ssh_key_input=""
                read -r ssh_key_input < /dev/tty
                ssh_key_input="${ssh_key_input%$'\r'}"
                if ! _is_valid_ssh_pubkey "$ssh_key_input"; then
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

            if [[ ${#SSH_ALLOWED_CIDRS[@]} -gt 0 ]]; then
                local allow_match="Match Address *"
                local cidr
                for cidr in "${SSH_ALLOWED_CIDRS[@]}"; do
                    allow_match+=",!$cidr"
                done
                cat << EOF | $SUDO tee -a "$config_file" > /dev/null

# 仅允许以下来源网段访问 SSH，其余来源一律拒绝
$allow_match
    DenyUsers *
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

            local allow_block=""
            if [[ ${#SSH_ALLOWED_CIDRS[@]} -gt 0 ]]; then
                local allow_match="Match Address *"
                local cidr
                for cidr in "${SSH_ALLOWED_CIDRS[@]}"; do
                    allow_match+=",!$cidr"
                done
                allow_block="# BEGIN dotfiles ssh allowlist
# 仅允许以下来源网段访问 SSH，其余来源一律拒绝
$allow_match
    DenyUsers *
# END dotfiles ssh allowlist"
            fi
            if ! _apply_sshd_allowlist "$sshd_config" "$allow_block"; then
                echo "⚠ 写入 SSH 来源网段限制失败，请手动检查 $sshd_config。"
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
        if [[ ${#SSH_ALLOWED_CIDRS[@]} -gt 0 ]]; then
            echo "   • 来源网段: ${SSH_ALLOWED_CIDRS[*]}"
        else
            echo "   • 来源网段: 不限制"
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
    else
        local detected_base
        detected_base=$(detect_raw_candidate)
        [[ -n "$detected_base" ]] && primary="${detected_base%/}/setup.sh"
    fi

    local raw_candidates=()
    [[ -n "$primary" ]] && raw_candidates+=("$primary")
    local proxied_gh
    proxied_gh=$(apply_gh_proxy "${GH_MAIN_RAW}/setup.sh")
    raw_candidates+=("$proxied_gh" "${GH_MAIN_RAW}/setup.sh" "${CNB_MAIN_RAW}/setup.sh")

    local seen="|"
    for url in "${raw_candidates[@]}"; do
        [[ -z "$url" ]] && continue
        [[ "$seen" == *"|${url}|"* ]] && continue
        seen="${seen}${url}|"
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
    if [[ -n "$DOTFILES_DIR" && -f "$DOTFILES_DIR/setup.sh" ]]; then
        if [[ -d "$DOTFILES_DIR/.git" ]] && command -v git &>/dev/null; then
            printf "检测到当前本地仓库 (%s)，是否先执行 git pull 同步最新代码? (y/N) " "$DOTFILES_DIR"
            local sync_cur="N"
            if read sync_cur < /dev/tty 2>/dev/null; then :; else sync_cur="N"; echo ""; fi
            if [[ "$sync_cur" =~ ^[Yy]$ ]]; then
                git -C "$DOTFILES_DIR" pull --ff-only || echo "⚠ git pull 失败，将使用当前本地文件。"
            fi
        fi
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
    local interactive_purge_prompt="${1:-false}"
    local do_purge="$PURGE_MODE"

    if [[ "$do_purge" != true && "$interactive_purge_prompt" == true ]]; then
        echo "=== 卸载 / 清理 dot 命令 ==="
        echo "   1) 仅卸载全局命令 $DOT_BIN_PATH (--remove，保留配置与备份)"
        echo "   2) 彻底卸载并清理 (--purge，清理 dot、状态备份、克隆仓库及可选个人 dotfiles)"
        echo "   0) 取消返回"
        printf "请输入序号 (0-2，默认 1): "
        local rm_mode="1"
        if read rm_mode < /dev/tty 2>/dev/null; then :; else rm_mode="0"; echo ""; fi
        [[ -z "$rm_mode" ]] && rm_mode="1"
        case "$rm_mode" in
            1) do_purge=false ;;
            2) do_purge=true ;;
            0|q|Q)
                echo "⏭ 已取消卸载。"
                return 0
                ;;
            *)
                echo "⚠ 无效输入，已取消。"
                return 0
                ;;
        esac
    else
        if [[ "$do_purge" == true ]]; then
            echo "=== 彻底卸载并清理 dot (--purge) ==="
        else
            echo "=== 卸载 dot 命令 ==="
        fi
    fi

    if [[ "$do_purge" != true ]]; then
        if [[ ! -e "$DOT_BIN_PATH" && ! -L "$DOT_BIN_PATH" ]]; then
            echo "ℹ 未检测到 $DOT_BIN_PATH，无需卸载。"
            return 0
        fi

        printf "确定要卸载全局命令 %s 吗 (保留个人 dotfiles、备份目录与本地仓库)? (y/N) " "$DOT_BIN_PATH"
        local confirm_rm="N"
        if read confirm_rm < /dev/tty 2>/dev/null; then :; else confirm_rm="N"; echo ""; fi
        if [[ ! "$confirm_rm" =~ ^[Yy]$ ]]; then
            echo "⏭ 已取消卸载。"
            return 0
        fi

        ensure_sudo_ready || return 1
        if $SUDO rm -f "$DOT_BIN_PATH"; then
            echo "✔ 已卸载 $DOT_BIN_PATH（个人 dotfiles 配置、备份目录及本地仓库已保留）。"
        else
            echo "❌ 卸载失败，请检查权限。"
            return 1
        fi
        return 0
    fi

    local purge_targets=()
    local has_bin=false
    local has_state=false
    local cloned_repo=""

    if [[ -e "$DOT_BIN_PATH" || -L "$DOT_BIN_PATH" ]]; then
        has_bin=true
        purge_targets+=("$DOT_BIN_PATH (全局命令)")
    fi
    if [[ -d "$DOTFILES_STATE_DIR" ]]; then
        has_state=true
        purge_targets+=("$DOTFILES_STATE_DIR (备份与仓库状态记录)")
    fi

    local recorded_repo=""
    if [[ -f "$DOTFILES_REPO_FILE" ]]; then
        recorded_repo=$(head -n1 "$DOTFILES_REPO_FILE" 2>/dev/null || true)
    fi
    if [[ -n "$recorded_repo" && -d "$recorded_repo" ]]; then
        cloned_repo="$recorded_repo"
    elif [[ -d "$DOTFILES_DEFAULT_CLONE_DIR" ]] && is_valid_repo_dir "$DOTFILES_DEFAULT_CLONE_DIR"; then
        cloned_repo="$DOTFILES_DEFAULT_CLONE_DIR"
    fi

    if [[ -n "$cloned_repo" ]]; then
        if [[ "$cloned_repo" == "/" || "$cloned_repo" == "$HOME" ]]; then
            cloned_repo=""
        elif [[ -n "$SCRIPT_DIR" && "$cloned_repo" == "$SCRIPT_DIR" && "$cloned_repo" != "$DOTFILES_DEFAULT_CLONE_DIR" ]]; then
            echo "ℹ 检测到当前正从本地仓库目录运行 ($cloned_repo)，为防止误删源码目录，已跳过清除该目录。"
            cloned_repo=""
        else
            purge_targets+=("$cloned_repo (dot 克隆的本地仓库)")
        fi
    fi

    if [[ ${#purge_targets[@]} -eq 0 ]]; then
        echo "ℹ 未发现 $DOT_BIN_PATH、$DOTFILES_STATE_DIR 或 dot 克隆的本地仓库。"
    else
        echo "以下 dot 相关文件与目录将被永久清除："
        local pt
        for pt in "${purge_targets[@]}"; do
            echo "   • $pt"
        done
        printf "确定彻底清除以上 dot 命令、状态备份与克隆仓库吗? (y/N) "
        local confirm_purge="N"
        if read confirm_purge < /dev/tty 2>/dev/null; then :; else confirm_purge="N"; echo ""; fi
        if [[ ! "$confirm_purge" =~ ^[Yy]$ ]]; then
            echo "⏭ 已取消清理。"
            return 0
        fi

        if [[ "$has_bin" == true ]]; then
            ensure_sudo_ready || return 1
            if $SUDO rm -f "$DOT_BIN_PATH"; then
                echo "✔ 已删除 $DOT_BIN_PATH"
            else
                echo "❌ 删除 $DOT_BIN_PATH 失败，请检查权限。"
                return 1
            fi
        fi
        if [[ "$has_state" == true && -n "$DOTFILES_STATE_DIR" && "$DOTFILES_STATE_DIR" != "$HOME" && "$DOTFILES_STATE_DIR" != "/" ]]; then
            rm -rf "$DOTFILES_STATE_DIR"
            echo "✔ 已删除状态与备份目录: $DOTFILES_STATE_DIR"
        fi
        if [[ -n "$cloned_repo" ]]; then
            rm -rf "$cloned_repo"
            echo "✔ 已删除本地克隆仓库: $cloned_repo"
        fi
    fi

    local deployed_candidates=(
        ".bashrc"
        ".aliases"
        ".login_info.sh"
        ".gitconfig"
        ".config/starship.toml"
        ".config/starship-plain.toml"
        ".config/ghostty/config.ghostty"
        ".config/ghostty/auto/theme.ghostty"
        ".config/fish/config.fish"
        ".config/fish/functions/aliases.fish"
        ".config/fish/fish_plugins"
    )
    local existing_deployed=()
    local rel_cfg
    for rel_cfg in "${deployed_candidates[@]}"; do
        if [[ -f "$HOME/$rel_cfg" || -L "$HOME/$rel_cfg" ]]; then
            existing_deployed+=("$rel_cfg")
        fi
    done

    if [[ ${#existing_deployed[@]} -gt 0 ]]; then
        echo ""
        echo "检测到以下可能由 dotfiles 部署的个人配置文件："
        local ec
        for ec in "${existing_deployed[@]}"; do
            echo "   • ~/$ec"
        done
        printf "是否一并清理以上个人 dotfiles 配置文件 (删除后不可恢复)? (y/N) "
        local confirm_dotfiles="N"
        if read confirm_dotfiles < /dev/tty 2>/dev/null; then :; else confirm_dotfiles="N"; echo ""; fi
        if [[ "$confirm_dotfiles" =~ ^[Yy]$ ]]; then
            for ec in "${existing_deployed[@]}"; do
                rm -f "$HOME/$ec"
                echo "✔ 已删除 ~/$ec"
            done
            rmdir "$HOME/.config/ghostty/auto" 2>/dev/null || true
            rmdir "$HOME/.config/ghostty" 2>/dev/null || true
        else
            echo "✔ 已保留个人 dotfiles 配置文件。"
        fi
    fi

    echo "✔ 彻底卸载与清理流程完成。"
    return 0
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
    run_rime_config true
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

_confirm_action() {
    local prompt="$1"
    local default_ans="${2:-N}"
    local ans="$default_ans"
    printf "%s " "$prompt"
    if read ans < /dev/tty 2>/dev/null; then :; else ans="$default_ans"; echo ""; fi
    [[ -z "$ans" ]] && ans="$default_ans"
    [[ "$ans" =~ ^[Yy]$ ]]
}

_purge_apt_pkgs() {
    local assume_yes=false
    if [[ "${1:-}" == "--yes" ]]; then
        assume_yes=true
        shift
    fi
    local installed=()
    local p
    for p in "$@"; do
        if dpkg -l "$p" 2>/dev/null | grep -q "^ii"; then
            installed+=("$p")
        fi
    done
    if [[ ${#installed[@]} -eq 0 ]]; then
        echo "ℹ 未检测到已安装的对应 APT 软件包 (${*})。"
        return 0
    fi
    echo "将卸载以下 APT 软件包: ${installed[*]}"
    if [[ "$assume_yes" == true ]] || _confirm_action "确定执行 apt-get purge 卸载吗? (y/N)" "N"; then
        ensure_sudo_ready || return 1
        $SUDO apt-get purge -y "${installed[@]}" || echo "⚠ 部分软件包卸载异常。"
        $SUDO apt-get autoremove -y 2>/dev/null || true
        echo "✔ 选定软件包已卸载。"
    else
        echo "⏭ 已取消卸载。"
    fi
}

uninstall_apt_packages() {
    echo "=== 卸载已安装的扩展 CLI / Fish 软件包 ==="
    local candidates=("fish" "neovim" "jq" "ncurses-term" "${FISH_CLI_APT_PKGS[@]}")
    local installed_list=()
    local p
    for p in "${candidates[@]}"; do
        if dpkg -l "$p" 2>/dev/null | grep -q "^ii"; then
            if [[ " ${installed_list[*]} " != *" $p "* ]]; then
                installed_list+=("$p")
            fi
        fi
    done
    if [[ ${#installed_list[@]} -eq 0 ]]; then
        echo "ℹ 未检测到可卸载的扩展软件包。"
        return 0
    fi

    local selected
    selected=$(select_tools "选择要卸载的软件包 (空格多选，默认不选)" "${installed_list[@]}" "SKIP")
    if [[ "$selected" == *"SKIP"* ]] || [[ -z "$selected" ]]; then
        echo "⏭ 跳过软件包卸载。"
        return 0
    fi

    local to_remove=()
    local item
    for item in $selected; do
        [[ "$item" != "SKIP"* && "$item" != "ALL"* ]] && to_remove+=("$item")
    done
    if [[ ${#to_remove[@]} -eq 0 ]]; then
        echo "⏭ 未选择任何软件包。"
        return 0
    fi

    if [[ " ${to_remove[*]} " == *" fish "* ]]; then
        init_user_context
        local login_user="${TARGET_USER:-${CURRENT_USER:-$(whoami)}}"
        local cur_login_sh
        cur_login_sh=$(getent passwd "$login_user" 2>/dev/null | awk -F: '{print $NF}')
        if [[ "$(basename "${cur_login_sh:-}")" == "fish" ]]; then
            echo "⚠ 用户 $login_user 的登录 Shell 为 fish，直接卸载可能导致下次无法登录。"
            if _confirm_action "是否先将用户 $login_user 的登录 Shell 切回 /bin/bash? (Y/n)" "Y"; then
                if ensure_sudo_ready; then
                    $SUDO chsh -s /bin/bash "$login_user" || true
                fi
            fi

            cur_login_sh=$(getent passwd "$login_user" 2>/dev/null | awk -F: '{print $NF}')
            if [[ "$(basename "${cur_login_sh:-}")" == "fish" ]]; then
                echo "⚠ 用户 $login_user 的登录 Shell 仍为 fish。卸载 fish 后可能无法登录。"
                if ! _confirm_action "仍要继续卸载 fish 吗? (y/N)" "N"; then
                    local filtered=()
                    local it
                    for it in "${to_remove[@]}"; do
                        [[ "$it" != "fish" ]] && filtered+=("$it")
                    done
                    to_remove=("${filtered[@]}")
                    echo "⏭ 已从卸载列表移除 fish。"
                fi
            fi
        fi
    fi

    if [[ ${#to_remove[@]} -eq 0 ]]; then
        echo "⏭ 未选择可卸载的软件包。"
        return 0
    fi

    _purge_apt_pkgs "${to_remove[@]}"
    if [[ " ${to_remove[*]} " == *" bat "* ]] && [[ -L "$HOME/.local/bin/bat" ]]; then
        if ! dpkg -l bat 2>/dev/null | grep -q "^ii"; then
            rm -f "$HOME/.local/bin/bat"
        fi
    fi
    if [[ " ${to_remove[*]} " == *" fd-find "* ]] && [[ -L /usr/local/bin/fd ]]; then
        if ! dpkg -l fd-find 2>/dev/null | grep -q "^ii"; then
            $SUDO rm -f /usr/local/bin/fd 2>/dev/null || true
        fi
    fi
}

uninstall_apt_modernize() {
    echo "=== 移除 APT i386 架构修复 Hook ==="
    local targets=("/usr/local/bin/apt-sources-fix-amd64" "/etc/apt/apt.conf.d/99-sources-amd64")
    local any=false
    for t in "${targets[@]}"; do [[ -e "$t" ]] && any=true; done
    if [[ "$any" == true ]]; then
        if _confirm_action "确定移除 /usr/local/bin/apt-sources-fix-amd64 与 99-sources-amd64 吗? (y/N)" "N"; then
            ensure_sudo_ready || return 1
            $SUDO rm -f /usr/local/bin/apt-sources-fix-amd64 /etc/apt/apt.conf.d/99-sources-amd64
            echo "✔ 已移除 APT i386 架构修复 Hook。"
        else
            echo "⏭ 已取消。"
        fi
    else
        echo "ℹ 未检测到 APT i386 架构修复 Hook。"
    fi
    if compgen -G "/etc/apt/sources.list.d/*.list.bak" >/dev/null 2>&1; then
        echo "ℹ 提示: /etc/apt/sources.list.d/ 下保留有 apt modernize-sources 生成的 .list.bak 备份，可按需手动还原。"
    fi
}

uninstall_deb_get() {
    echo "=== 卸载 deb-get 与 eallion 源 ==="
    if [[ -f /etc/deb-get/eallion.repo ]]; then
        if _confirm_action "是否删除 /etc/deb-get/eallion.repo? (y/N)" "N"; then
            ensure_sudo_ready || return 1
            if $SUDO rm -f /etc/deb-get/eallion.repo; then
                echo "✔ 已删除 /etc/deb-get/eallion.repo"
            else
                echo "❌ 删除 /etc/deb-get/eallion.repo 失败。"
            fi
        else
            echo "⏭ 已取消删除 eallion 源。"
        fi
    fi
    if command -v deb-get &>/dev/null || dpkg -l deb-get 2>/dev/null | grep -q "^ii"; then
        if _confirm_action "是否卸载 deb-get 主程序? (y/N)" "N"; then
            ensure_sudo_ready || return 1
            local deb_get_pkg_left=false
            if dpkg -l deb-get 2>/dev/null | grep -q "^ii"; then
                $SUDO apt-get purge -y deb-get || true
                if dpkg -l deb-get 2>/dev/null | grep -q "^ii"; then
                    deb_get_pkg_left=true
                fi
            fi
            if [[ "$deb_get_pkg_left" == true ]]; then
                echo "⚠ deb-get 软件包仍存在，未删除二进制文件。"
            else
                $SUDO rm -f /usr/bin/deb-get /usr/local/bin/deb-get 2>/dev/null || true
                echo "✔ deb-get 已卸载。"
            fi
        else
            echo "⏭ 已取消卸载 deb-get。"
        fi
    else
        echo "ℹ 未检测到 deb-get。"
    fi
}

uninstall_mise() {
    echo "=== 卸载 Mise ==="
    _purge_apt_pkgs "mise"
    if [[ -f /etc/apt/sources.list.d/mise.list || -f /etc/apt/keyrings/mise-archive-keyring.gpg ]]; then
        if _confirm_action "是否删除 Mise APT 源与 GPG 密钥? (y/N)" "N"; then
            ensure_sudo_ready || return 1
            $SUDO rm -f /etc/apt/sources.list.d/mise.list /etc/apt/keyrings/mise-archive-keyring.gpg
            echo "✔ 已清理 Mise APT 源与密钥。"
        fi
    fi
    if [[ -d "$HOME/.local/share/mise" || -d "$HOME/.config/mise" || -d "$HOME/.cache/mise" ]]; then
        if _confirm_action "是否同时清理 ~/.local/share/mise、~/.config/mise 与 ~/.cache/mise (含已安装的 Node/pnpm)? (y/N)" "N"; then
            rm -rf "$HOME/.local/share/mise" "$HOME/.config/mise" "$HOME/.cache/mise"
            echo "✔ 已清理 Mise 本地数据与缓存。"
        fi
    fi

    local mise_local="$HOME/.local/bin/mise"
    if [[ -f "$mise_local" ]]; then
        if _confirm_action "是否删除官方脚本安装的 $mise_local? (y/N)" "N"; then
            rm -f "$mise_local"
            echo "✔ 已删除 $mise_local"
        fi
    else
        local mise_bin=""
        mise_bin=$(command -v mise 2>/dev/null || true)
        if [[ -n "$mise_bin" ]]; then
            echo "ℹ 检测到 mise 位于 $mise_bin，未自动删除（可能由系统包管理器或其他方式安装）。"
        fi
    fi

    if grep -q 'mise activate' "$HOME/.bashrc" 2>/dev/null || grep -q 'mise activate' "$HOME/.config/fish/config.fish" 2>/dev/null; then
        echo "ℹ .bashrc / config.fish 中仍保留 mise activate 配置；由于有 command -v mise 保护，不会报错，可按需手动删除。"
    fi
}

menu_uninstall_package_extensions() {
    while true; do
        echo "------------------------------"
        echo "=== 卸载 / 还原包管理与运行时扩展 ==="
        echo "   1) 移除 APT i386 架构修复 Hook"
        echo "   2) 卸载 deb-get 与 eallion 源"
        echo "   3) 卸载 Mise 与清理 APT 源/本地运行时"
        echo "   0) 返回"
        printf "请输入序号 (0-3): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) uninstall_apt_modernize; _menu_pause ;;
            2) uninstall_deb_get; _menu_pause ;;
            3) uninstall_mise; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

_apt_sources_backup_and_apply() {
    local mirror_name="$1"
    local main_uri="$2"
    local sec_uri="$3"
    local distro_id="$4"
    local codename="$5"
    local include_src="$6"

    local types_line="Types: deb"
    [[ "$include_src" == true ]] && types_line="Types: deb deb-src"

    local keyring="/usr/share/keyrings/ubuntu-archive-keyring.gpg"
    local suites_main="${codename} ${codename}-updates ${codename}-backports"
    local suites_sec="${codename}-security"
    local components="main restricted universe multiverse"
    local target_sources="/etc/apt/sources.list.d/ubuntu.sources"

    if [[ "$distro_id" == "debian" ]]; then
        keyring="/usr/share/keyrings/debian-archive-keyring.gpg"
        suites_main="${codename} ${codename}-updates ${codename}-backports"
        suites_sec="${codename}-security"
        components="main contrib non-free non-free-firmware"
        target_sources="/etc/apt/sources.list.d/debian.sources"
    fi

    local ts
    ts=$(date +%Y%m%d_%H%M%S)
    local bak_dir="/etc/apt/dotfiles-sources-bak.$ts"
    $SUDO mkdir -p "$bak_dir"
    if [[ -f "$target_sources" ]]; then
        $SUDO cp -f "$target_sources" "$bak_dir/$(basename "$target_sources")"
    fi
    if [[ -f /etc/apt/sources.list ]]; then
        $SUDO cp -f /etc/apt/sources.list "$bak_dir/sources.list"
    fi
    echo "✔ 已备份原有 APT 源配置至: $bak_dir"

    if [[ -f "$target_sources" || "$IS_MODERN_SYSTEM" == true ]]; then
        if [[ -f /etc/apt/sources.list && -s /etc/apt/sources.list ]]; then
            $SUDO tee /etc/apt/sources.list > /dev/null <<EOF
# 已由 dot 切换至 DEB822 格式 ($target_sources)，原配置已备份至 $bak_dir/sources.list
EOF
        fi
        $SUDO mkdir -p /etc/apt/sources.list.d
        $SUDO tee "$target_sources" > /dev/null <<EOF
# Managed by dot (${mirror_name})
$types_line
URIs: $main_uri
Suites: $suites_main
Components: $components
Signed-By: $keyring

$types_line
URIs: $sec_uri
Suites: $suites_sec
Components: $components
Signed-By: $keyring
EOF
        echo "✔ 已写入 DEB822 软件源: $target_sources ($mirror_name)"
    else
        $SUDO tee /etc/apt/sources.list > /dev/null <<EOF
# Managed by dot (${mirror_name})
deb $main_uri $codename $components
deb $main_uri ${codename}-updates $components
deb $main_uri ${codename}-backports $components
deb $sec_uri ${codename}-security $components
EOF
        if [[ "$include_src" == true ]]; then
            $SUDO tee -a /etc/apt/sources.list > /dev/null <<EOF
deb-src $main_uri $codename $components
deb-src $main_uri ${codename}-updates $components
deb-src $main_uri ${codename}-backports $components
deb-src $sec_uri ${codename}-security $components
EOF
        fi
        echo "✔ 已写入 /etc/apt/sources.list ($mirror_name)"
    fi

    echo "▶ 正在执行 apt-get update 验证新软件源..."
    if $SUDO apt-get update -y; then
        APT_UPDATED=true
        echo "✔ 软件源已切换为「${mirror_name}」并更新索引成功。"
    else
        echo "⚠ apt-get update 执行失败，可能由于系统版本代号或网络暂不可达。"
        if _confirm_action "是否立即还原切换前的 APT 源备份 ($bak_dir)? (Y/n)" "Y"; then
            [[ -f "$bak_dir/$(basename "$target_sources")" ]] && $SUDO cp -f "$bak_dir/$(basename "$target_sources")" "$target_sources"
            [[ -f "$bak_dir/sources.list" ]] && $SUDO cp -f "$bak_dir/sources.list" /etc/apt/sources.list
            $SUDO apt-get update -y || true
            echo "✔ 已还原切换前的 APT 源。"
        fi
    fi
}

restore_apt_sources() {
    echo "=== 还原 APT 软件源配置 ==="
    ensure_sudo_ready || return 1
    local latest_bak=""
    latest_bak=$(ls -1dt /etc/apt/dotfiles-sources-bak.* 2>/dev/null | head -n1 || true)
    if [[ -z "$latest_bak" ]]; then
        echo "ℹ 未找到本脚本生成的 /etc/apt/dotfiles-sources-bak.* 备份。"
        return 0
    fi
    echo "检测到最新备份: $latest_bak"
    if _confirm_action "是否从该备份还原 APT 软件源配置并执行 apt-get update? (y/N)" "N"; then
        [[ -f "$latest_bak/ubuntu.sources" ]] && $SUDO cp -f "$latest_bak/ubuntu.sources" /etc/apt/sources.list.d/ubuntu.sources
        [[ -f "$latest_bak/debian.sources" ]] && $SUDO cp -f "$latest_bak/debian.sources" /etc/apt/sources.list.d/debian.sources
        [[ -f "$latest_bak/sources.list" ]] && $SUDO cp -f "$latest_bak/sources.list" /etc/apt/sources.list
        $SUDO apt-get update -y && APT_UPDATED=true || true
        echo "✔ 已还原 APT 软件源配置。"
    else
        echo "⏭ 已取消还原。"
    fi
}

menu_apt_sources() {
    ensure_sudo_ready || return 1
    local distro_id="${DISTRO_ID:-}"
    if [[ -z "$distro_id" && -r /etc/os-release ]]; then
        distro_id=$(. /etc/os-release && echo "${ID:-ubuntu}")
    fi
    [[ "$distro_id" != "debian" ]] && distro_id="ubuntu"

    local codename=""
    if [[ -r /etc/os-release ]]; then
        codename=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
    fi
    if [[ -z "$codename" ]] && command -v lsb_release &>/dev/null; then
        codename=$(lsb_release -cs 2>/dev/null || true)
    fi
    if [[ -z "$codename" ]]; then
        echo "❌ 无法识别系统代号 (VERSION_CODENAME)，无法自动生成 APT 源。"
        return 1
    fi

    local arch="amd64"
    command -v dpkg &>/dev/null && arch=$(dpkg --print-architecture 2>/dev/null || echo "amd64")
    local ubuntu_path="ubuntu"
    [[ "$arch" != "amd64" && "$arch" != "i386" ]] && ubuntu_path="ubuntu-ports"

    while true; do
        echo "------------------------------"
        echo "=== 配置 APT 软件源 ($distro_id / $codename / $arch) ==="
        echo "   1) 官方源 ($( [[ "$distro_id" == "ubuntu" ]] && echo "${ubuntu_path} 官方" || echo "deb.debian.org" ))"
        echo "   2) 中国官方镜像源 ($( [[ "$distro_id" == "ubuntu" ]] && echo "cn.archive.ubuntu.com" || echo "ftp.cn.debian.org" ))"
        echo "   3) 阿里云镜像源 (mirrors.aliyun.com)"
        echo "   4) 清华大学镜像源 (mirrors.tuna.tsinghua.edu.cn)"
        echo "   5) 腾讯云镜像源 (mirrors.cloud.tencent.com)"
        echo "   6) 中科大镜像源 (mirrors.ustc.edu.cn，同步及时)"
        echo "   7) 南京大学镜像源 (mirror.nju.edu.cn，同步及时)"
        echo "   8) 从备份还原原 APT 源配置"
        echo "   0) 返回"
        printf "请输入序号 (0-8): "

        local sc=""
        if read sc < /dev/tty 2>/dev/null; then :; else sc="0"; echo ""; fi
        [[ -z "$sc" ]] && sc="0"

        local mirror_name="" main_uri="" sec_uri="" official_sec=""
        if [[ "$distro_id" == "ubuntu" ]]; then
            if [[ "$ubuntu_path" == "ubuntu" ]]; then
                official_sec="http://security.ubuntu.com/ubuntu"
            else
                official_sec="http://ports.ubuntu.com/ubuntu-ports"
            fi
        else
            official_sec="https://security.debian.org/debian-security"
        fi

        case "$sc" in
            1)
                mirror_name="官方源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    if [[ "$ubuntu_path" == "ubuntu" ]]; then
                        main_uri="http://archive.ubuntu.com/ubuntu"
                    else
                        main_uri="http://ports.ubuntu.com/ubuntu-ports"
                    fi
                else
                    main_uri="https://deb.debian.org/debian"
                fi
                sec_uri="$official_sec"
                ;;
            2)
                mirror_name="中国官方源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    if [[ "$ubuntu_path" == "ubuntu" ]]; then
                        main_uri="http://cn.archive.ubuntu.com/ubuntu"
                    else
                        echo "ℹ 提示: ARM/非 x86 架构的 ports 仓库无 cn.ports 镜像，将使用 ports.ubuntu.com。"
                        main_uri="http://ports.ubuntu.com/ubuntu-ports"
                    fi
                else
                    main_uri="https://ftp.cn.debian.org/debian"
                fi
                sec_uri="$official_sec"
                ;;
            3)
                mirror_name="阿里云镜像源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    main_uri="https://mirrors.aliyun.com/${ubuntu_path}"
                    sec_uri="$main_uri"
                else
                    main_uri="https://mirrors.aliyun.com/debian"
                    sec_uri="https://mirrors.aliyun.com/debian-security"
                fi
                ;;
            4)
                mirror_name="清华大学镜像源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    main_uri="https://mirrors.tuna.tsinghua.edu.cn/${ubuntu_path}"
                    sec_uri="$main_uri"
                else
                    main_uri="https://mirrors.tuna.tsinghua.edu.cn/debian"
                    sec_uri="https://mirrors.tuna.tsinghua.edu.cn/debian-security"
                fi
                ;;
            5)
                mirror_name="腾讯云镜像源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    main_uri="https://mirrors.cloud.tencent.com/${ubuntu_path}"
                    sec_uri="$main_uri"
                else
                    main_uri="https://mirrors.cloud.tencent.com/debian"
                    sec_uri="https://mirrors.cloud.tencent.com/debian-security"
                fi
                ;;
            6)
                mirror_name="中科大镜像源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    main_uri="https://mirrors.ustc.edu.cn/${ubuntu_path}"
                    sec_uri="$main_uri"
                else
                    main_uri="https://mirrors.ustc.edu.cn/debian"
                    sec_uri="https://mirrors.ustc.edu.cn/debian-security"
                fi
                ;;
            7)
                mirror_name="南京大学镜像源"
                if [[ "$distro_id" == "ubuntu" ]]; then
                    main_uri="https://mirror.nju.edu.cn/${ubuntu_path}"
                    sec_uri="$main_uri"
                else
                    main_uri="https://mirror.nju.edu.cn/debian"
                    sec_uri="https://mirror.nju.edu.cn/debian-security"
                fi
                ;;
            8)
                restore_apt_sources
                _menu_pause
                continue
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                echo "⚠ 无效选项。"
                continue
                ;;
        esac

        if [[ "$sec_uri" != "$official_sec" ]]; then
            if ! _confirm_action "安全更新 (security) 是否也使用该镜像站 (输入 n 则安全更新直连官方源)? (Y/n)" "Y"; then
                sec_uri="$official_sec"
            fi
        fi

        local include_src=false
        if _confirm_action "是否同时启用 deb-src 源码仓库? (y/N)" "N"; then
            include_src=true
        fi

        if [[ "$main_uri" == https://* ]]; then
            ensure_ca_certificates || true
        fi

        _apt_sources_backup_and_apply "$mirror_name" "$main_uri" "$sec_uri" "$distro_id" "$codename" "$include_src"
        _menu_pause
    done
}

menu_package_extensions() {
    while true; do
        echo "------------------------------"
        echo "=== 包管理与运行时扩展 ==="
        echo "   1) 配置 APT 软件源镜像 (官方 / 中国 / 阿里 / 清华 / 腾讯 / 中科大 / 南大)"
        echo "   2) 执行 APT 软件源 DEB822 (.sources) 转换与 i386 修复"
        echo "   3) 安装与配置 deb-get (含 eallion 软件源选项)"
        echo "   4) 安装与配置 Mise (及可选 Node.js / pnpm)"
        echo "   5) 一键顺序执行 (DEB822 转换 / deb-get / Mise)"
        echo "   6) 卸载 / 还原以上扩展"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-6): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) menu_apt_sources ;;
            2) run_apt_modernize true; _menu_pause ;;
            3) run_deb_get false; _menu_pause ;;
            4) run_mise false; _menu_pause ;;
            5) run_apt_modernize true; run_deb_get false; run_mise false; _menu_pause ;;
            6) menu_uninstall_package_extensions ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

uninstall_bash_configs() {
    echo "=== 删除 Bash 配置文件 ==="
    local selected
    selected=$(select_tools "选择要删除的 Bash 配置文件 (空格多选)" "~/.bashrc" "~/.aliases" "~/.login_info.sh" "SKIP")
    [[ "$selected" == *"SKIP"* || -z "$selected" ]] && { echo "⏭ 已取消。"; return 0; }

    local item real_p
    local targets=()
    for item in $selected; do
        case "$item" in
            "~/.bashrc") real_p="$HOME/.bashrc" ;;
            "~/.aliases") real_p="$HOME/.aliases" ;;
            "~/.login_info.sh") real_p="$HOME/.login_info.sh" ;;
            *) continue ;;
        esac
        [[ -f "$real_p" ]] && targets+=("$item")
    done

    if [[ ${#targets[@]} -eq 0 ]]; then
        echo "ℹ 选中的配置文件不存在。"
        return 0
    fi

    echo "将删除以下配置文件："
    for item in "${targets[@]}"; do echo "   • $item"; done
    if ! _confirm_action "确定删除以上文件吗? (y/N)" "N"; then
        echo "⏭ 已取消。"
        return 0
    fi

    echo "▶ 正在备份当前配置..."
    run_backup false

    for item in "${targets[@]}"; do
        case "$item" in
            "~/.bashrc")
                rm -f "$HOME/.bashrc"
                echo "✔ 已删除 ~/.bashrc"
                if [[ -f /etc/skel/.bashrc ]] && _confirm_action "是否从 /etc/skel/.bashrc 恢复系统默认 ~/.bashrc? (Y/n)" "Y"; then
                    cp -f /etc/skel/.bashrc "$HOME/.bashrc"
                    echo "✔ 已恢复系统默认 ~/.bashrc"
                fi
                ;;
            "~/.aliases")
                rm -f "$HOME/.aliases"
                echo "✔ 已删除 ~/.aliases"
                ;;
            "~/.login_info.sh")
                rm -f "$HOME/.login_info.sh"
                echo "✔ 已删除 ~/.login_info.sh"
                ;;
        esac
    done
}

uninstall_omb() {
    echo "=== 卸载 Oh My Bash ==="
    if [[ ! -d "$HOME/.oh-my-bash" ]]; then
        echo "ℹ 未检测到 ~/.oh-my-bash。"
        return 0
    fi
    if _confirm_action "确定删除 ~/.oh-my-bash 吗? (y/N)" "N"; then
        rm -rf "$HOME/.oh-my-bash"
        echo "✔ 已删除 ~/.oh-my-bash"
    else
        echo "⏭ 已取消。"
    fi
}

uninstall_fish_configs() {
    echo "=== 删除 Fish 配置文件 ==="
    local selected
    selected=$(select_tools "选择要删除的 Fish 配置文件 (空格多选)" "~/.config/fish/config.fish" "~/.config/fish/functions/aliases.fish" "~/.config/fish/fish_plugins" "~/.login_info.sh" "SKIP")
    [[ "$selected" == *"SKIP"* || -z "$selected" ]] && { echo "⏭ 已取消。"; return 0; }

    local item real_p
    local targets=()
    for item in $selected; do
        real_p="${item/#\~/$HOME}"
        [[ -f "$real_p" ]] && targets+=("$item")
    done

    if [[ ${#targets[@]} -eq 0 ]]; then
        echo "ℹ 选中的配置文件不存在。"
        return 0
    fi

    echo "将删除以下配置文件："
    for item in "${targets[@]}"; do echo "   • $item"; done
    if ! _confirm_action "确定删除以上文件吗? (y/N)" "N"; then
        echo "⏭ 已取消。"
        return 0
    fi

    echo "▶ 正在备份当前配置..."
    run_backup false

    for item in "${targets[@]}"; do
        real_p="${item/#\~/$HOME}"
        rm -f "$real_p"
        echo "✔ 已删除 $item"
    done
}

uninstall_fisher() {
    echo "=== 卸载 Fisher 与 Fish 插件 ==="
    if ! command -v fish &>/dev/null; then
        echo "ℹ 未安装 fish，无法运行 fisher remove；仅清理残留 fisher.fish。"
        echo "  如需彻底移除插件文件，请重新安装 fish 后执行: fisher remove"
        rm -f "$HOME/.config/fish/functions/fisher.fish" 2>/dev/null || true
        return 0
    fi
    if _confirm_action "确定移除 Fisher 管理的所有 Fish 插件及 Fisher 本身吗? (y/N)" "N"; then
        fish -c 'if type -q fisher; fisher list | fisher remove; end' < /dev/null 2>/dev/null || true
        rm -f "$HOME/.config/fish/functions/fisher.fish" 2>/dev/null || true
        echo "✔ Fisher 与相关插件已卸载。"
    else
        echo "⏭ 已取消。"
    fi
}

_disable_bash_up_cmd() {
    mkdir -p "$HOME"
    if [[ -f "$HOME/.aliases" ]] && grep -q '^up()' "$HOME/.aliases" 2>/dev/null; then
        local tmp_al
        tmp_al=$(mktemp)
        TEMP_FILES+=("$tmp_al")
        awk '
            /^up\(\) \{/ { skip=1; next }
            skip && /^\}/ { skip=0; next }
            !skip { print }
        ' "$HOME/.aliases" > "$tmp_al"
        cp -f "$tmp_al" "$HOME/.aliases"
        echo "✔ 已从 ~/.aliases 中移除 up() 函数。"
    fi
    if ! grep -Fxq 'unset -f up 2>/dev/null' "$HOME/.bashrc.local" 2>/dev/null; then
        printf '\n# 由 dot 禁用 up 命令\nunset -f up 2>/dev/null\n' >> "$HOME/.bashrc.local"
    fi
    echo "✔ 已在 ~/.bashrc.local 中持久屏蔽 Bash up 命令（执行 source ~/.bashrc 后生效）。"
}

_disable_fish_up_cmd() {
    if [[ -f "$HOME/.config/fish/functions/up.fish" ]]; then
        rm -f "$HOME/.config/fish/functions/up.fish"
        echo "✔ 已删除 ~/.config/fish/functions/up.fish"
    fi
    local fish_aliases="$HOME/.config/fish/functions/aliases.fish"
    if [[ -f "$fish_aliases" ]] && grep -q '^function up\b' "$fish_aliases" 2>/dev/null; then
        local tmp_fa
        tmp_fa=$(mktemp)
        TEMP_FILES+=("$tmp_fa")
        awk '
            /^function up([[:space:]]|$)/ { skip=1; next }
            skip && /^end$/ { skip=0; next }
            !skip { print }
        ' "$fish_aliases" > "$tmp_fa"
        cp -f "$tmp_fa" "$fish_aliases"
        echo "✔ 已从 ~/.config/fish/functions/aliases.fish 中移除 function up。"
    fi
    mkdir -p "$HOME/.config/fish/functions"
    local fish_local_cfg="$HOME/.config/fish/config.local.fish"
    if ! grep -Fxq 'functions -e up' "$fish_local_cfg" 2>/dev/null; then
        printf '\n# 由 dot 禁用 up 命令\nfunctions -e up\n' >> "$fish_local_cfg"
    fi
    echo "✔ 已在 ~/.config/fish/config.local.fish 中持久屏蔽 Fish up 命令（新开 Fish 会话或执行 functions -e up 后生效）。"
}

_restore_up_cmd() {
    local f
    for f in "$HOME/.bashrc.local" "$HOME/.aliases.local" "$HOME/.config/fish/config.local.fish" "$HOME/.config/fish/functions/aliases.local.fish"; do
        if [[ -f "$f" ]]; then
            local tmp_f
            tmp_f=$(mktemp)
            TEMP_FILES+=("$tmp_f")
            grep -vE '^# 由 dot 禁用 up 命令$|^unset -f up 2>/dev/null$|^functions -e up$' "$f" > "$tmp_f" || true
            cp -f "$tmp_f" "$f"
        fi
    done
    echo "✔ 已移除本地屏蔽规则；若曾从 aliases 中直接删掉 up 定义，可执行菜单中的「更新 Bash/Fish Aliases」恢复。"
}

menu_manage_up_command() {
    while true; do
        echo "------------------------------"
        echo "=== 删除 / 屏蔽或恢复 up 命令 ==="
        echo "   1) 仅删除/屏蔽 Bash 的 up 命令"
        echo "   2) 仅删除/屏蔽 Fish 的 up 命令"
        echo "   3) 同时删除/屏蔽 Bash 与 Fish 的 up 命令"
        echo "   4) 恢复 up 命令（清除本地屏蔽规则）"
        echo "   0) 返回"
        printf "请输入序号 (0-4): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1)
                if _confirm_action "确定删除并持久屏蔽 Bash 的 up 命令吗? (y/N)" "N"; then
                    _disable_bash_up_cmd
                fi
                _menu_pause
                ;;
            2)
                if _confirm_action "确定删除并持久屏蔽 Fish 的 up 命令吗? (y/N)" "N"; then
                    _disable_fish_up_cmd
                fi
                _menu_pause
                ;;
            3)
                if _confirm_action "确定同时删除并持久屏蔽 Bash 与 Fish 的 up 命令吗? (y/N)" "N"; then
                    _disable_bash_up_cmd
                    _disable_fish_up_cmd
                fi
                _menu_pause
                ;;
            4)
                _restore_up_cmd
                _menu_pause
                ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_uninstall_shell_and_aliases() {
    while true; do
        echo "------------------------------"
        echo "=== 卸载 / 删除 / 还原 Shell 配置、up 命令与插件 ==="
        echo "   1) 从最新备份还原 Shell 配置文件"
        echo "   2) 删除 Bash 配置文件 (.bashrc / .aliases / .login_info.sh)"
        echo "   3) 卸载 Oh My Bash (~/.oh-my-bash)"
        echo "   4) 删除 Fish 配置文件 (config.fish / aliases.fish / fish_plugins)"
        echo "   5) 卸载 Fisher 与 Fish 插件"
        echo "   6) 删除 / 屏蔽或恢复 up 命令 (Bash / Fish)"
        echo "   0) 返回"
        printf "请输入序号 (0-6): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_rollback || true; _menu_pause ;;
            2) uninstall_bash_configs; _menu_pause ;;
            3) uninstall_omb; _menu_pause ;;
            4) uninstall_fish_configs; _menu_pause ;;
            5) uninstall_fisher; _menu_pause ;;
            6) menu_manage_up_command ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_set_default_shell() {
    local login_user current_shell bash_path fish_path
    login_user="${TARGET_USER:-${CURRENT_USER:-$(whoami)}}"
    bash_path=$(command -v bash 2>/dev/null || echo "/bin/bash")
    fish_path=$(command -v fish 2>/dev/null || true)
    [[ -z "$fish_path" ]] && fish_path="/usr/bin/fish (未安装)"

    while true; do
        current_shell=$(getent passwd "$login_user" 2>/dev/null | awk -F: '{print $NF}')
        echo "------------------------------"
        echo "=== 设置默认登录 Shell ==="
        echo "当前用户: $login_user"
        echo "当前默认 Shell: ${current_shell:-未知}"
        echo "   1) Bash ($bash_path)"
        echo "   2) Fish ($fish_path)"
        echo "   0) 返回"
        printf "请选择 (0-2): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) configure_default_shell bash "$login_user" || true; _menu_pause ;;
            2) configure_default_shell fish "$login_user" || true; _menu_pause ;;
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
        echo "   8) 卸载 / 删除 / 还原 Shell 配置、up 命令与插件"
        echo "   9) 设置默认登录 Shell (Bash / Fish)"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-9): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_bash_aliases || true; _menu_pause ;;
            2) run_fish_aliases || true; _menu_pause ;;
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
            8) menu_uninstall_shell_and_aliases ;;
            9) menu_set_default_shell ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

uninstall_starship() {
    echo "=== 卸载 Starship ==="
    if [[ -e /usr/local/bin/starship || -L /usr/local/bin/starship ]]; then
        if _confirm_action "是否删除 /usr/local/bin/starship 主程序? (y/N)" "N"; then
            ensure_sudo_ready || return 1
            if $SUDO rm -f /usr/local/bin/starship; then
                echo "✔ 已删除 /usr/local/bin/starship"
            else
                echo "❌ 删除 /usr/local/bin/starship 失败。"
            fi
        fi
    elif command -v starship &>/dev/null; then
        echo "ℹ 检测到 Starship 位于 $(command -v starship)，不在本脚本管理的 /usr/local/bin，请手动处理。"
    fi
    if [[ -f "$HOME/.config/starship.toml" || -f "$HOME/.config/starship-plain.toml" ]]; then
        if _confirm_action "是否删除 ~/.config/starship.toml 与 ~/.config/starship-plain.toml? (y/N)" "N"; then
            rm -f "$HOME/.config/starship.toml" "$HOME/.config/starship-plain.toml"
            echo "✔ 已删除 Starship 主题配置文件。"
        fi
    fi
}

uninstall_fonts() {
    echo "=== 删除已安装的编程字体 ==="
    local font_dirs=()
    [[ -d "$HOME/.local/share/fonts" ]] && font_dirs+=("$HOME/.local/share/fonts")
    [[ -d "$HOME/.fonts" ]] && font_dirs+=("$HOME/.fonts")
    if [[ ${#font_dirs[@]} -eq 0 ]]; then
        echo "ℹ 未发现用户字体目录。"
        return 0
    fi
    echo "   1) JetBrainsMapleMono*"
    echo "   2) JetBrainsMono*"
    echo "   3) OpenMono*"
    echo "   4) MapleMono*"
    echo "   5) FiraCode*"
    echo "   6) Cascadia* / Caskaydia*"
    echo "   7) Hack*"
    echo "   8) 清理以上全部编程字体"
    echo "   0) 返回"
    printf "请输入要删除的字体序号 (支持空格/逗号多选，0 返回): "
    local fin=""
    if read fin < /dev/tty 2>/dev/null; then :; else fin="0"; echo ""; fi
    fin=$(echo "${fin:-0}" | tr ',' ' ')
    local patterns=()
    local tok
    for tok in $fin; do
        case "$tok" in
            0) return 0 ;;
            1) patterns+=("JetBrainsMapleMono*") ;;
            2) patterns+=("JetBrainsMono*") ;;
            3) patterns+=("OpenMono*") ;;
            4) patterns+=("MapleMono*") ;;
            5) patterns+=("FiraCode*" "Fira_Code*") ;;
            6) patterns+=("Cascadia*" "Caskaydia*") ;;
            7) patterns+=("Hack*") ;;
            8) patterns=("JetBrainsMapleMono*" "JetBrainsMono*" "OpenMono*" "MapleMono*" "FiraCode*" "Fira_Code*" "Cascadia*" "Caskaydia*" "Hack*"); break ;;
        esac
    done
    [[ ${#patterns[@]} -eq 0 ]] && return 0

    local matched_files=()
    local fd pat
    for fd in "${font_dirs[@]}"; do
        for pat in "${patterns[@]}"; do
            while IFS= read -r -d '' f; do
                matched_files+=("$f")
            done < <(find "$fd" -maxdepth 2 -type f -iname "$pat" -print0 2>/dev/null)
        done
    done
    if [[ ${#matched_files[@]} -eq 0 ]]; then
        echo "ℹ 未匹配到对应字体文件。"
        return 0
    fi
    echo "匹配到 ${#matched_files[@]} 个字体文件。"
    if _confirm_action "确定删除这些字体文件并刷新字体缓存吗? (y/N)" "N"; then
        for f in "${matched_files[@]}"; do rm -f "$f"; done
        command -v fc-cache &>/dev/null && fc-cache -f 2>/dev/null || true
        echo "✔ 字体文件已清理并刷新缓存。"
    fi
}

uninstall_ghostty_config() {
    echo "=== 删除 Ghostty 配置文件 ==="
    if [[ ! -f "$HOME/.config/ghostty/config.ghostty" && ! -f "$HOME/.config/ghostty/auto/theme.ghostty" ]]; then
        echo "ℹ 未检测到 Ghostty 配置文件。"
        return 0
    fi
    if _confirm_action "确定删除 ~/.config/ghostty/config.ghostty 与 auto/theme.ghostty 吗? (y/N)" "N"; then
        rm -f "$HOME/.config/ghostty/config.ghostty" "$HOME/.config/ghostty/auto/theme.ghostty"
        rmdir "$HOME/.config/ghostty/auto" 2>/dev/null || true
        rmdir "$HOME/.config/ghostty" 2>/dev/null || true
        echo "✔ Ghostty 配置文件已删除。"
    fi
}

uninstall_git_config() {
    echo "=== 删除或还原 Git 配置 (.gitconfig) ==="

    local backup_dir="$HOME/.config/dotfiles"
    local latest_cfg=""
    if [[ -d "$backup_dir" ]]; then
        local bdir
        while IFS= read -r bdir; do
            if [[ -n "$bdir" && -f "$backup_dir/$bdir/.gitconfig" ]]; then
                latest_cfg="$bdir"
                break
            fi
        done < <(find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)
    fi

    if [[ ! -f "$HOME/.gitconfig" && -z "$latest_cfg" ]]; then
        echo "ℹ 未检测到 ~/.gitconfig，也没有可用的 .gitconfig 备份。"
        return 0
    fi

    echo "   1) 从最新包含 .gitconfig 的备份还原 ~/.gitconfig"
    echo "   2) 删除 ~/.gitconfig"
    echo "   0) 返回"
    printf "请选择 (0-2): "
    local gc="0"
    if read gc < /dev/tty 2>/dev/null; then :; else gc="0"; echo ""; fi
    case "$gc" in
        1)
            if [[ -z "$latest_cfg" ]]; then
                echo "❌ 未找到包含 .gitconfig 的备份。"
            elif _confirm_action "是否从备份 '$latest_cfg' 还原 ~/.gitconfig? (y/N)" "N"; then
                cp -f "$backup_dir/$latest_cfg/.gitconfig" "$HOME/.gitconfig"
                echo "✔ 已从备份 $latest_cfg 还原 ~/.gitconfig"
            fi
            ;;
        2)
            if [[ ! -f "$HOME/.gitconfig" ]]; then
                echo "ℹ 未检测到 ~/.gitconfig，无需删除。"
            elif _confirm_action "确定删除 ~/.gitconfig 吗? (y/N)" "N"; then
                rm -f "$HOME/.gitconfig"
                echo "✔ 已删除 ~/.gitconfig"
            fi
            ;;
    esac
}

uninstall_rime_config() {
    echo "=== 卸载与清理 Rime / Fcitx5-Rime / IBus-Rime ==="
    if command -v im-config &>/dev/null; then
        if _confirm_action "是否将 im-config 恢复为系统默认 (default)? (y/N)" "N"; then
            im-config -n default 2>/dev/null || true
            echo "✔ 已重置 im-config。"
        fi
    fi

    local rime_dirs=()
    [[ -d "${XDG_DATA_HOME:-$HOME/.local/share}/fcitx5/rime" ]] && rime_dirs+=("${XDG_DATA_HOME:-$HOME/.local/share}/fcitx5/rime")
    [[ -d "${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/rime" ]] && rime_dirs+=("${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/rime")
    [[ -d "${XDG_CONFIG_HOME:-$HOME/.config}/ibus/rime" ]] && rime_dirs+=("${XDG_CONFIG_HOME:-$HOME/.config}/ibus/rime")

    if [[ ${#rime_dirs[@]} -gt 0 ]]; then
        echo "检测到以下 Rime 数据目录："
        for rd in "${rime_dirs[@]}"; do echo "   • $rd"; done
        if _confirm_action "是否删除以上 Rime 数据目录 (注意：含 custom_phrase 与用户词库)? (y/N)" "N"; then
            for rd in "${rime_dirs[@]}"; do rm -rf "$rd"; done
            echo "✔ 已删除 Rime 数据目录。"
        fi
    fi

    # ~/.config/fcitx5 下还包含 Fcitx5 全局配置，不能整个删除；
    # 只处理本脚本可能写入的 config / profile，并优先从 Rime 备份还原。
    local fcitx5_cfg_dir="${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5"
    local fcitx5_cfg_files=()
    local f
    for f in config profile; do
        [[ -f "$fcitx5_cfg_dir/$f" ]] && fcitx5_cfg_files+=("$f")
    done

    if [[ ${#fcitx5_cfg_files[@]} -gt 0 ]]; then
        local rime_backup_dir=""
        if [[ -d "$DOTFILES_STATE_DIR" ]]; then
            local bdir
            while IFS= read -r bdir; do
                if [[ "$bdir" == rime_* ]] && { [[ -f "$DOTFILES_STATE_DIR/$bdir/.config/fcitx5/config" ]] || [[ -f "$DOTFILES_STATE_DIR/$bdir/.config/fcitx5/profile" ]]; }; then
                    rime_backup_dir="$bdir"
                    break
                fi
            done < <(find "$DOTFILES_STATE_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)
        fi

        if [[ -n "$rime_backup_dir" ]]; then
            if _confirm_action "检测到 Fcitx5 配置备份，是否从 '$rime_backup_dir' 还原 config/profile? (Y/n)" "Y"; then
                mkdir -p "$fcitx5_cfg_dir"
                for f in "${fcitx5_cfg_files[@]}"; do
                    local backup_file="$DOTFILES_STATE_DIR/$rime_backup_dir/.config/fcitx5/$f"
                    [[ -f "$backup_file" ]] && cp -f "$backup_file" "$fcitx5_cfg_dir/$f"
                done
                echo "✔ 已从备份还原 Fcitx5 config/profile。"
            fi
        elif _confirm_action "是否删除本脚本写入的 Fcitx5 config/profile (不会删除整个 ~/.config/fcitx5 目录)? (y/N)" "N"; then
            for f in "${fcitx5_cfg_files[@]}"; do rm -f "$fcitx5_cfg_dir/$f"; done
            echo "✔ 已删除 Fcitx5 config/profile。"
        fi
    fi

    if _confirm_action "是否同时通过 apt 卸载 fcitx5 / fcitx5-rime / ibus-rime / librime-bin / rime-data-* 软件包? (y/N)" "N"; then
        _purge_apt_pkgs --yes "fcitx5-rime" "fcitx5-config-qt" "fcitx5" "gnome-shell-extension-kimpanel" \
            "ibus-rime" "librime-bin" "rime-data-wubi" "rime-data-pinyin-simp" "rime-data-luna-pinyin" "rime-data-double-pinyin"
    fi
}

menu_uninstall_desktop_and_git() {
    while true; do
        echo "------------------------------"
        echo "=== 卸载 / 删除 / 还原终端美化与个人配置 ==="
        echo "   1) 卸载 Starship 与清理配置"
        echo "   2) 删除已安装的编程字体"
        echo "   3) 删除 Ghostty 配置文件"
        echo "   4) 删除或还原 Git 配置 (.gitconfig)"
        echo "   5) 卸载与清理 Rime / Fcitx5-Rime / IBus-Rime"
        echo "   0) 返回"
        printf "请输入序号 (0-5): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) uninstall_starship; _menu_pause ;;
            2) uninstall_fonts; _menu_pause ;;
            3) uninstall_ghostty_config; _menu_pause ;;
            4) uninstall_git_config; _menu_pause ;;
            5) uninstall_rime_config; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

menu_desktop_and_git() {
    while true; do
        echo "------------------------------"
        echo "=== 终端美化、输入法与个人配置 ==="
        echo "   1) Starship 提示符安装与 Preset 主题配置"
        echo "   2) 安装编程字体 (JetBrains Maple Mono / JetBrains Mono / OpenMono 等)"
        echo "   3) 安装 Ghostty 终端配置文件"
        echo "   4) 安装与交互配置 Git (.gitconfig)"
        echo "   5) 安装与配置 Rime 输入法 (Fcitx5-Rime / IBus-Rime，含五笔/五笔拼音)"
        echo "   6) 一键顺序执行以上全部"
        echo "   7) 卸载 / 删除 / 还原以上配置或组件"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-7): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_starship false; _menu_pause ;;
            2) run_fonts false; _menu_pause ;;
            3) run_ghostty_config false; _menu_pause ;;
            4) run_git_config false; _menu_pause ;;
            5) run_rime_config false; _menu_pause ;;
            6) run_starship false; run_fonts false; run_ghostty_config false; run_git_config false; run_rime_config true; _menu_pause ;;
            7) menu_uninstall_desktop_and_git ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

restore_docker_daemon() {
    echo "=== 还原 / 删除 /etc/docker/daemon.json ==="
    ensure_sudo_ready || return 1
    if [[ -f /etc/docker/daemon.json.bak ]]; then
        if _confirm_action "检测到 /etc/docker/daemon.json.bak，是否还原? (Y/n)" "Y"; then
            $SUDO mv -f /etc/docker/daemon.json.bak /etc/docker/daemon.json
            DOCKER_NEEDS_RESTART=true
            echo "✔ 已从备份还原 /etc/docker/daemon.json。"
            return 0
        fi
    fi
    if [[ -f /etc/docker/daemon.json ]]; then
        if _confirm_action "是否删除 /etc/docker/daemon.json? (y/N)" "N"; then
            $SUDO rm -f /etc/docker/daemon.json
            DOCKER_NEEDS_RESTART=true
            echo "✔ 已删除 /etc/docker/daemon.json。"
        fi
    else
        echo "ℹ 未检测到 /etc/docker/daemon.json。"
    fi
}

uninstall_docker() {
    echo "=== 卸载 Docker 引擎与移除配置 ==="
    ensure_sudo_ready || return 1
    init_user_context

    if _confirm_action "确定停止 Docker 服务并卸载 docker-ce / docker.io 等软件包吗? (y/N)" "N"; then
        $SUDO systemctl disable --now docker.service docker.socket containerd.service 2>/dev/null || true
        _purge_apt_pkgs --yes "docker-ce" "docker-ce-cli" "containerd.io" "docker-buildx-plugin" "docker-compose-plugin" "docker.io"
    fi

    if [[ -f /etc/apt/sources.list.d/docker.list || -f /etc/apt/sources.list.d/docker.sources || -f /etc/apt/keyrings/docker.gpg ]]; then
        if _confirm_action "是否清理 Docker APT 源与 GPG 密钥? (y/N)" "N"; then
            $SUDO rm -f /etc/apt/sources.list.d/docker.list /etc/apt/sources.list.d/docker.sources /etc/apt/keyrings/docker.gpg
            echo "✔ 已清理 Docker APT 源与密钥。"
        fi
    fi

    if [[ "$TARGET_USER" != "root" ]] && id -nG "$TARGET_USER" 2>/dev/null | grep -qw "docker"; then
        if _confirm_action "是否将用户 $TARGET_USER 从 docker 组移除? (y/N)" "N"; then
            $SUDO gpasswd -d "$TARGET_USER" docker 2>/dev/null || true
            echo "✔ 已从 docker 组移除 $TARGET_USER。"
        fi
    fi

    if [[ -d /var/lib/docker || -d /var/lib/containerd ]]; then
        if _confirm_action "警告: 是否删除 /var/lib/docker 与 /var/lib/containerd (将永久清除所有镜像、容器与数据卷)? (y/N)" "N"; then
            # 即使用户刚拒绝了卸载软件包，也必须先停止服务，避免运行中的 daemon 重建数据目录
            $SUDO systemctl stop docker.service docker.socket containerd.service 2>/dev/null || true
            $SUDO rm -rf /var/lib/docker /var/lib/containerd
            echo "✔ 已清理 Docker 数据目录。"
        fi
    fi
}

menu_docker() {
    while true; do
        echo "------------------------------"
        echo "=== Docker 安装、配置与卸载 ==="
        echo "   1) 安装与配置 Docker (含 daemon.json)"
        echo "   2) 仅修改 /etc/docker/daemon.json"
        echo "   3) 还原或删除 /etc/docker/daemon.json"
        echo "   4) 卸载 Docker 引擎与清理源/用户组"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-4): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_docker false; _menu_pause ;;
            2) configure_docker_daemon; _menu_pause ;;
            3) restore_docker_daemon; _menu_pause ;;
            4) uninstall_docker; _menu_pause ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

uninstall_ssh_config() {
    echo "=== 还原 SSH 自定义配置 ==="
    ensure_sudo_ready || return 1
    local changed=false

    if [[ -f /etc/ssh/sshd_config.d/99-custom.conf || -f /etc/systemd/system/ssh.socket.d/listen.conf ]]; then
        if _confirm_action "确定移除本脚本生成的 99-custom.conf 与 ssh.socket listen.conf 吗? 注意：PermitRootLogin/PasswordAuthentication 将恢复为系统默认值 (y/N)" "N"; then
            $SUDO rm -f /etc/ssh/sshd_config.d/99-custom.conf /etc/systemd/system/ssh.socket.d/listen.conf
            $SUDO rmdir /etc/systemd/system/ssh.socket.d 2>/dev/null || true
            changed=true
            echo "✔ 已移除本脚本生成的 SSH drop-in 配置（重启 ssh 服务后生效）。"
            echo "⚠ 如果原先禁用了 root 或密码登录，请重启前重新确认 /etc/ssh/sshd_config 的登录策略。"
        fi
    else
        echo "ℹ 未检测到本脚本生成的 SSH drop-in 配置。"
    fi

    local latest_backup=""
    latest_backup=$(ls -1t /etc/ssh/sshd_config.bak.* 2>/dev/null | head -n1 || true)
    if [[ -n "$latest_backup" ]]; then
        echo "ℹ 检测到传统模式备份: $latest_backup"
        if _confirm_action "是否用该备份覆盖 /etc/ssh/sshd_config? (y/N)" "N"; then
            local pre_restore="/etc/ssh/sshd_config.pre-uninstall.$(date +%Y%m%d_%H%M%S)"
            $SUDO cp -f /etc/ssh/sshd_config "$pre_restore" 2>/dev/null || true
            if $SUDO cp -f "$latest_backup" /etc/ssh/sshd_config; then
                changed=true
                echo "✔ 已从 $latest_backup 恢复 /etc/ssh/sshd_config。"
            else
                echo "❌ 恢复 /etc/ssh/sshd_config 失败。"
            fi
        fi
    fi

    if [[ -f /etc/ssh/sshd_config ]] && $SUDO grep -q '# BEGIN dotfiles ssh allowlist' /etc/ssh/sshd_config 2>/dev/null; then
        if _confirm_action "是否同时移除 /etc/ssh/sshd_config 中由本脚本添加的 SSH 来源网段限制? (Y/n)" "Y"; then
            if _apply_sshd_allowlist /etc/ssh/sshd_config ""; then
                changed=true
                echo "✔ 已移除 SSH 来源网段限制。"
            else
                echo "❌ 移除 SSH 来源网段限制失败。"
            fi
        fi
    fi

    if [[ "$changed" == true ]]; then
        SSH_NEEDS_RESTART=true
        local effective_port=""
        if systemctl is-active --quiet ssh.socket 2>/dev/null || systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
            effective_port="22"
        else
            effective_port=$(detect_existing_ssh_port)
        fi
        SSH_RESTART_PORT="${effective_port:-22}"
        echo "ℹ 预计生效的 SSH 端口: ${SSH_RESTART_PORT}（重启 ssh 服务后生效）。"
    fi
}

uninstall_ufw() {
    echo "=== 禁用并卸载 UFW 防火墙 ==="
    ensure_sudo_ready || return 1
    if command -v ufw &>/dev/null; then
        if _confirm_action "确定禁用 UFW 并卸载 ufw 软件包吗? (y/N)" "N"; then
            $SUDO ufw disable 2>/dev/null || true
            _purge_apt_pkgs --yes "ufw"
        else
            echo "⏭ 已取消。"
        fi
    else
        echo "ℹ 未检测到 ufw。"
    fi
    echo "ℹ 如曾安装 ufw-docker，请使用“卸载 ufw-docker 与移除规则”单独清理。"
}

uninstall_ufw_docker() {
    echo "=== 卸载 ufw-docker ==="
    ensure_sudo_ready || return 1
    if [[ -e /usr/local/bin/ufw-docker ]]; then
        if _confirm_action "确定删除 /usr/local/bin/ufw-docker 吗? (y/N)" "N"; then
            $SUDO rm -f /usr/local/bin/ufw-docker
            echo "✔ 已删除 /usr/local/bin/ufw-docker"
        fi
    fi
    if [[ -f /etc/ufw/after.rules ]] && $SUDO grep -q "# ufw-docker" /etc/ufw/after.rules 2>/dev/null; then
        if _confirm_action "是否从 /etc/ufw/after.rules 中移除 # ufw-docker 规则段? (y/N)" "N"; then
            $SUDO cp /etc/ufw/after.rules /etc/ufw/after.rules.bak
            local tmp_rules
            tmp_rules=$(mktemp)
            TEMP_FILES+=("$tmp_rules")
            $SUDO awk '
                /^# ufw-docker$/ { skip=1; next }
                skip && /^COMMIT$/ { skip=0; next }
                !skip { print }
            ' /etc/ufw/after.rules > "$tmp_rules"
            $SUDO cp "$tmp_rules" /etc/ufw/after.rules
            UFW_NEEDS_RELOAD=true
            echo "✔ 已移除 /etc/ufw/after.rules 中的 ufw-docker 规则（原文件备份为 after.rules.bak）。"
        fi
    fi
}

uninstall_fail2ban() {
    echo "=== 停止并卸载 Fail2ban ==="
    ensure_sudo_ready || return 1
    if command -v fail2ban-client &>/dev/null || dpkg -l fail2ban 2>/dev/null | grep -q "^ii"; then
        if _confirm_action "确定停用并卸载 Fail2ban (含删除 jail.local / fail2ban.local)? (y/N)" "N"; then
            $SUDO systemctl disable --now fail2ban 2>/dev/null || true
            $SUDO rm -f /etc/fail2ban/jail.local /etc/fail2ban/fail2ban.local
            _purge_apt_pkgs --yes "fail2ban"
        else
            echo "⏭ 已取消。"
        fi
    else
        echo "ℹ 未检测到 Fail2ban。"
    fi
}

menu_uninstall_security() {
    while true; do
        echo "------------------------------"
        echo "=== 还原 / 卸载安全工具 ==="
        echo "   1) 还原 SSH 自定义配置 (移除 drop-in，可选恢复 sshd_config 备份)"
        echo "   2) 禁用并卸载 UFW 防火墙"
        echo "   3) 卸载 ufw-docker 与移除规则"
        echo "   4) 停止并卸载 Fail2ban"
        echo "   0) 返回"
        printf "请输入序号 (0-4): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) uninstall_ssh_config; _menu_pause ;;
            2) uninstall_ufw; _menu_pause ;;
            3) uninstall_ufw_docker; _menu_pause ;;
            4) uninstall_fail2ban; _menu_pause ;;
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
        echo "   6) 还原 / 卸载安全工具"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-6): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) run_ssh false; run_ufw false; run_fail2ban false; _menu_pause ;;
            2) run_ssh false; _menu_pause ;;
            3) run_ufw false; _menu_pause ;;
            4) run_ufw_docker false; _menu_pause ;;
            5) run_fail2ban false; _menu_pause ;;
            6) menu_uninstall_security ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

uninstall_user_sudo() {
    echo "=== 撤销用户 sudo 免密规则 / 移除权限 ==="
    ensure_sudo_ready || return 1
    printf "请输入要处理的普通用户名: "
    local target_u=""
    if read target_u < /dev/tty 2>/dev/null; then :; else target_u=""; echo ""; fi
    target_u=$(echo "$target_u" | tr -d '[:space:]')
    if [[ -z "$target_u" || "$target_u" == "root" ]] || ! id "$target_u" &>/dev/null 2>&1; then
        echo "❌ 用户 '$target_u' 不存在或不允许操作。"
        return 1
    fi
    local safe_u="${target_u//./_}"
    if [[ -f "/etc/sudoers.d/90-$safe_u" ]]; then
        if _confirm_action "是否删除 /etc/sudoers.d/90-$safe_u (撤销免密)? (y/N)" "N"; then
            if $SUDO rm -f "/etc/sudoers.d/90-$safe_u"; then
                echo "✔ 已撤销 $target_u 的 sudo 免密规则。"
            else
                echo "❌ 撤销 $target_u 的 sudo 免密规则失败。"
            fi
        fi
    fi
    if id -nG "$target_u" 2>/dev/null | grep -qw "sudo"; then
        if _confirm_action "是否将用户 $target_u 移出 sudo 组? (y/N)" "N"; then
            if $SUDO gpasswd -d "$target_u" sudo 2>/dev/null; then
                echo "✔ 已将 $target_u 移出 sudo 组。"
            else
                echo "❌ 将 $target_u 移出 sudo 组失败。"
            fi
        fi
    fi
    if [[ "$EUID" -eq 0 ]]; then
        local calling_user="${SUDO_USER:-${CURRENT_USER:-$(whoami)}}"
        if [[ -n "$calling_user" && "$target_u" == "$calling_user" ]]; then
            echo "❌ 不允许删除当前调用用户 $target_u。"
        elif _confirm_action "警告: 是否彻底删除用户 $target_u 及其家目录 (userdel -r)? (y/N)" "N"; then
            if userdel -r "$target_u" 2>/dev/null || userdel "$target_u" 2>/dev/null; then
                echo "✔ 已删除用户 $target_u。"
            else
                echo "❌ 删除用户 $target_u 失败（可能仍有进程在运行）。"
            fi
        fi
    fi
}

menu_user_and_sudo() {
    while true; do
        echo "------------------------------"
        echo "=== 用户与 sudo 权限管理 ==="
        echo "   1) 创建 / 切换用户与配置 sudo 权限"
        echo "   2) 撤销用户 sudo 免密 / 移出 sudo 组 / 删除用户"
        echo "   0) 返回主菜单"
        printf "请输入序号 (0-2): "
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) handle_root_and_sudo true true; _menu_pause ;;
            2) uninstall_user_sudo; _menu_pause ;;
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
        echo "   1) 切换配置来源模式 (远程在线 / 本地仓库，并保存为默认)"
        echo "   2) 重新配置 GitHub 加速代理 (可选，绝不强制内网节点)"
        echo "   3) 手动指定在线 Raw 基础源 (GitHub / CNB / 自定义)"
        if [[ "$INSTALL_MODE" == "local" && -d "$DOTFILES_DIR/.git" ]] && command -v git &>/dev/null; then
            echo "   4) 执行 git pull 更新当前本地仓库"
            echo "   0) 返回主菜单"
            printf "请输入序号 (0-4): "
        else
            echo "   0) 返回主菜单"
            printf "请输入序号 (0-3): "
        fi
        local c=""
        if read c < /dev/tty 2>/dev/null; then :; else c="0"; echo ""; fi
        case "$c" in
            1) select_source_mode true; _menu_pause ;;
            2) GH_PROXY_CONFIGURED=false; select_github_proxy; _menu_pause ;;
            3) ONLINE_RAW_BASE_URL=""; ensure_online_raw_base; _menu_pause ;;
            4)
                if [[ "$INSTALL_MODE" == "local" && -d "$DOTFILES_DIR/.git" ]] && command -v git &>/dev/null; then
                    git -C "$DOTFILES_DIR" pull --ff-only || echo "⚠ git pull 更新失败。"
                    _menu_pause
                else
                    echo "⚠ 无效选项。"
                fi
                ;;
            0|q|Q|"") return 0 ;;
            *) echo "⚠ 无效选项。" ;;
        esac
    done
}

_print_menu_item() {
    local num="$1"
    local title="$2"
    local desc="${3:-}"
    local num_color="${4:-$C_NUM}"
    local pad=" "
    [[ ${#num} -eq 1 ]] && pad="  "

    if [[ -n "$desc" ]]; then
        printf "  %s[%s]%s%s%s %s(%s)%s\n" "$num_color" "$num" "$C_RESET" "$pad" "$title" "$C_DESC" "$desc" "$C_RESET"
    else
        printf "  %s[%s]%s%s%s\n" "$num_color" "$num" "$C_RESET" "$pad" "$title"
    fi
}

run_dot_menu() {
    handle_root_and_sudo true false
    load_dot_preferences
    select_source_mode
    select_target_shell
    if [[ "$INSTALL_SHELL" == "fish" ]] && ! command -v fish &>/dev/null; then
        ensure_fish_installed false || true
    fi

    cd ~

    local C_RESET="" C_TITLE="" C_BORDER="" C_KEY="" C_VAL="" C_OK="" C_WARN="" C_SECTION="" C_NUM="" C_NUM_PRIMARY="" C_NUM_EXIT="" C_DESC=""
    if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
        C_RESET=$'\033[0m'
        C_TITLE=$'\033[1;36m'
        C_BORDER=$'\033[2;36m'
        C_KEY=$'\033[2m'
        C_VAL=$'\033[1;37m'
        C_OK=$'\033[32m'
        C_WARN=$'\033[33m'
        C_SECTION=$'\033[1;33m'
        C_NUM=$'\033[1;36m'
        C_NUM_PRIMARY=$'\033[1;32m'
        C_NUM_EXIT=$'\033[2m'
        C_DESC=$'\033[2m'
    fi

    while true; do
        local dot_state="未安装"
        local dot_state_color="$C_WARN"
        if [[ -x "$DOT_BIN_PATH" ]]; then
            dot_state="已安装 ($DOT_BIN_PATH)"
            dot_state_color="$C_OK"
        fi
        local src_state="在线远程"
        [[ "$INSTALL_MODE" == "local" ]] && src_state="本地 ($DOTFILES_DIR)"

        echo ""
        printf "%s========================================================================%s\n" "$C_BORDER" "$C_RESET"
        printf "%s                         Dotfiles 管理菜单 (dot)%s\n" "$C_TITLE" "$C_RESET"
        printf "%s------------------------------------------------------------------------%s\n" "$C_BORDER" "$C_RESET"
        printf "  %s系统:%s %s%s %s%s  %s|%s  %s环境:%s %s%s%s\n" "$C_KEY" "$C_RESET" "$C_VAL" "$DISTRO_NAME" "$DISTRO_VERSION" "$C_RESET" "$C_KEY" "$C_RESET" "$C_KEY" "$C_RESET" "$C_VAL" "$ENV_DESC" "$C_RESET"
        printf "  %s用户:%s %s%s%s  %s|%s  %s目标 Shell:%s %s%s%s  %s|%s  %s来源:%s %s%s%s\n" "$C_KEY" "$C_RESET" "$C_VAL" "$(whoami)" "$C_RESET" "$C_KEY" "$C_RESET" "$C_KEY" "$C_RESET" "$C_VAL" "$INSTALL_SHELL" "$C_RESET" "$C_KEY" "$C_RESET" "$C_KEY" "$C_RESET" "$C_VAL" "$src_state" "$C_RESET"
        printf "  %sdot 状态:%s %s%s%s\n" "$C_KEY" "$C_RESET" "$dot_state_color" "$dot_state" "$C_RESET"
        printf "%s------------------------------------------------------------------------%s\n" "$C_BORDER" "$C_RESET"
        _print_menu_item "1" "完整首次全流程配置" "新机器推荐" "$C_NUM_PRIMARY"
        _print_menu_item "2" "切换当前目标 Shell" "当前: $INSTALL_SHELL" "$C_NUM"
        echo ""
        printf "  %s软件与环境安装%s\n" "$C_SECTION" "$C_RESET"
        _print_menu_item "3" "APT 软件包安装" "基础工具 / CLI 工具 / Fish" "$C_NUM"
        _print_menu_item "4" "包管理与运行时扩展" "APT 换源 / DEB822 / deb-get / Mise" "$C_NUM"
        echo ""
        printf "  %sShell 与桌面美化%s\n" "$C_SECTION" "$C_RESET"
        _print_menu_item "5" "Shell 配置、Aliases 与插件" "更新 Aliases / 主配置 / 默认 Shell / OMB / Fisher" "$C_NUM"
        _print_menu_item "6" "终端美化、输入法与个人配置" "Starship / 字体 / Ghostty / Git / Rime" "$C_NUM"
        echo ""
        printf "  %s容器与服务器安全%s\n" "$C_SECTION" "$C_RESET"
        _print_menu_item "7" "Docker 安装与 daemon.json 配置" "多安装源 / docker.eallion.com / 禁 IPv6" "$C_NUM"
        _print_menu_item "8" "服务器安全加固" "一键 SSH+UFW+Fail2ban / 单项 / ufw-docker" "$C_NUM"
        echo ""
        printf "  %s备份、源与 dot 自管理%s\n" "$C_SECTION" "$C_RESET"
        _print_menu_item "9" "配置文件备份与回滚" "备份 / 恢复 / 清除" "$C_NUM"
        _print_menu_item "10" "用户与 sudo 权限配置" "" "$C_NUM"
        _print_menu_item "11" "升级 dot 命令" "--update" "$C_NUM"
        _print_menu_item "12" "安装 / 修复 dot 命令" "$DOT_BIN_PATH / --install" "$C_NUM"
        _print_menu_item "13" "卸载 / 清理 dot 命令" "--remove / --uninstall / --purge" "$C_NUM"
        _print_menu_item "14" "来源模式与 GitHub 加速代理设置" "" "$C_NUM"
        echo ""
        _print_menu_item "0" "退出菜单" "" "$C_NUM_EXIT"
        printf "%s========================================================================%s\n" "$C_BORDER" "$C_RESET"
        printf "%s请输入操作编号 (0-14):%s " "$C_VAL" "$C_RESET"

        local choice=""
        if read choice < /dev/tty 2>/dev/null; then :; else choice="0"; echo ""; fi

        case "$choice" in
            1)
                run_full_setup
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
            7) menu_docker ;;
            8) menu_security ;;
            9) menu_backup ;;
            10) menu_user_and_sudo ;;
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
                run_dot_remove true || true
                _menu_pause
                ;;
            14) menu_source_and_proxy ;;
            0|q|Q)
                print_completion_summary
                echo ""
                echo "已退出 dot 管理菜单。"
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

    case "$ACTION_MODE" in
        install-dot)
            install_dot_binary
            return $?
            ;;
        update-dot)
            run_dot_update
            return $?
            ;;
        remove-dot)
            run_dot_remove
            return $?
            ;;
        *)
            run_dot_menu
            return 0
            ;;
    esac
}

main
