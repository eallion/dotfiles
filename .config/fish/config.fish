if status is-interactive
    set -gx LANG en_US.UTF-8
    set -gx LC_ALL en_US.UTF-8
    if type -q nvim
        set -gx EDITOR nvim
    else
        set -gx EDITOR vim
    end
    set -g fish_greeting ""

    fish_add_path -gP $HOME/.local/bin $HOME/bin /usr/local/bin /usr/local/go/bin /var/lib/flatpak/exports/bin

    if test -f $HOME/.login_info.sh
        bash $HOME/.login_info.sh
    end

    if test -f $HOME/.config/fish/functions/aliases.fish
        source $HOME/.config/fish/functions/aliases.fish
    end

    if type -q fzf
        fzf --fish | source
    end

    if type -q starship
        # 1. 终端定义保护：如果客户端传递 xterm-ghostty 但服务端缺少对应 terminfo，安全回退 TERM 为 xterm-256color 防止应用报错
        if test "$TERM" = "xterm-ghostty"
            if not infocmp -a xterm-ghostty >/dev/null 2>&1
                set -gx TERM xterm-256color
            end
        end

        # 2. Starship 智能主题适配逻辑：
        # 默认使用主配置（如 Gruvbox Rainbow），仅在明确不支持 Nerd Font 的环境自动降级为兼容主题
        set -l is_plain_env false

        # 环境变量显式指定 (支持快捷切换)
        if test -n "$STARSHIP_PLAIN"; and test "$STARSHIP_PLAIN" != "0"
            set is_plain_env true
        # Linux 基础虚拟控制台、串口控制台或无格式终端 (物理控制台 TTY1-6、串口 ttyS、无格式终端等)
        else if string match -rq '^(linux|dumb|vt100|vt102|vt220|ansi|console)$' "$TERM"
            set is_plain_env true
        # VNC / XRDP 远程桌面环境 (TigerVNC, TightVNC, x11vnc, TurboVNC, XRDP 等)
        else if test -n "$VNCDESKTOP"; or test -n "$VNC_PORT"; or test -n "$VNC_SOCKET"; or test -n "$XRDP_SESSION"; or test -n "$XRDP_SOCKET_PATH"
            set is_plain_env true
        # Proxmox VE (PVE) Web 控制台、串口控制台或云厂商控制台 (无 SSH 连接、无本地 GUI 显示服务、且非本地桌面终端/VTE)
        # 在 PVE Web 控制台 (xterm.js / noVNC) 中，即使 COLORTERM=truecolor，浏览器也没有 Nerd Font
        else if test -z "$SSH_CONNECTION"; and test -z "$SSH_CLIENT"; and test -z "$SSH_TTY"
            if test -z "$DISPLAY"; and test -z "$WAYLAND_DISPLAY"; and test -z "$VTE_VERSION"
                if test "$TERM" != "xterm-ghostty"; and test "$TERM" != "xterm-kitty"; and not string match -rq '^(ghostty|kitty|WezTerm|vscode|iTerm\.app)$' "$TERM_PROGRAM"
                    set is_plain_env true
                end
            end
        end

        # 根据检测结果加载对应主题
        if test "$is_plain_env" = "true"
            if not test -f $HOME/.config/starship-plain.toml
                starship preset plain-text-symbols -o $HOME/.config/starship-plain.toml --force >/dev/null 2>&1
            end
            if test -f $HOME/.config/starship-plain.toml
                set -gx STARSHIP_CONFIG $HOME/.config/starship-plain.toml
            end
        else
            set -e STARSHIP_CONFIG
        end

        starship init fish | source
    end

    if type -q mise
        mise activate fish | source
    end

    # FYCU - alias 提示
    set -gx FYCU_MESSAGE_POSITION "before"
    set -gx FYCU_ENABLE_ABBR true

    # Autosuggestions - 历史命令自动建议
    set -g fish_autosuggestion_enabled 1
    set -g fish_color_autosuggestion brblack

    # Zoxide - 智能目录跳转
    if type -q zoxide
        # 兼容 Fish 4.8+ (内置函数内嵌于二进制，磁盘无 $__fish_data_dir/functions/cd.fish) 与旧版 zoxide (< 0.9.9)
        if not builtin functions --query __zoxide_cd_internal; and not test -f "$__fish_data_dir/functions/cd.fish"
            if status get-file functions/cd.fish >/dev/null 2>&1
                status get-file functions/cd.fish | string replace --regex -- '^function cd\s' 'function __zoxide_cd_internal ' | source
            end
        end
        zoxide init fish | source
    end

    # 兼容性修复：针对 Fish <= 3.6 (如 Debian 12 默认 3.6.0)
    # puffer-fish 在 _puffer_fish_expand_dot.fish 中使用 commandline --search-field 未屏蔽 stderr 导致按点号报错
    set -l puffer_dot "$HOME/.config/fish/functions/_puffer_fish_expand_dot.fish"
    if test -f "$puffer_dot"
        if command -q sed; and command grep -q 'commandline --search-field >/dev/null' "$puffer_dot" 2>/dev/null; and not command grep -q '2>&1' "$puffer_dot" 2>/dev/null
            command sed -i 's/commandline --search-field >\/dev\/null/commandline --search-field >\/dev\/null 2>\&1/' "$puffer_dot" 2>/dev/null
        end
    end

    # 本地自定义配置（第三方脚本片段或本机专属设置，不受 dotfiles 更新覆盖；亦可使用 ~/.config/fish/conf.d/*.fish）
    if test -f $HOME/.config/fish/config.local.fish
        source $HOME/.config/fish/config.local.fish
    end
end
