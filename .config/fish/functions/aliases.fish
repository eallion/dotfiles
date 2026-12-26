# Abbreviations

# 当前用户为 root 时跳过 sudo；带选项（如 sudo -u）仍交给真实 sudo
function sudo
    if test (id -u) -eq 0; and test (count $argv) -gt 0; and not string match -q -- '-*' $argv[1]
        $argv
    else
        command sudo $argv
    end
end

# 数字目录跳转：Fish 使用原生 prevd，等价于 zsh 的 cd -N
for i in (seq 1 9)
    abbr --add $i "prevd $i"
end
abbr --add al sudo apt list
abbr --add alr "sudo apt list | rg"
abbr --add c clear
abbr --add dbs deb-get search
abbr --add dgi sudo deb-get install
abbr --add di sudo dpkg -i
abbr --add dlr "deb-get list --installed | rg"
abbr --add dsh npx @deepseek-ai/dsh web
abbr --add fl flatpak list
abbr --add flr "flatpak list | rg"
abbr --add gv ghostty --version
abbr --add md mkdir -p
abbr --add ml mise list
abbr --add mlr "mise list | rg"
abbr --add python python3
abbr --add rd rmdir
abbr --add sqlite sqlite3
abbr --add ugz tar -xzvf

# Git Abbreviations

abbr --add g git
abbr --add ga git add
abbr --add gaa git add --all
abbr --add gap git apply
abbr --add gapa git add --patch
abbr --add gau git add --update
abbr --add gav git add --verbose
abbr --add gb git branch
abbr --add gbD git branch -D
abbr --add gba git branch --all
abbr --add gbd git branch -d
abbr --add gbnm git branch --no-merged
abbr --add gbr git branch --remote
abbr --add gbs git bisect
abbr --add gbsb git bisect bad
abbr --add gbsg git bisect good
abbr --add gbsr git bisect reset
abbr --add gbss git bisect start
abbr --add gc git commit -v
abbr --add gca git commit -v -a
abbr --add gcam git commit -a -m
abbr --add gcamend git commit --amend
abbr --add gcan git commit -v --no-edit --amend
abbr --add gcans git commit -v -a --no-edit --amend
abbr --add gcb git checkout -b
abbr --add gcf git config --list
abbr --add gcl git clone --recurse-submodules
abbr --add gcm git commit -m
abbr --add gcms git commit -s -S -m
abbr --add gcsm git commit -s -S -m
abbr --add gcmsg git commit -m
abbr --add gco git checkout
abbr --add gcp git cherry-pick
abbr --add gcpa git cherry-pick --abort
abbr --add gcpc git cherry-pick --continue
abbr --add gd git diff
abbr --add gdc git diff --cached
abbr --add gdca git diff --cached
abbr --add gds git diff --staged
abbr --add gdt git diff-tree --no-commit-id --name-only -r
abbr --add gignore git update-index --assume-unchanged
abbr --add gignored "git ls-files -v | grep '^[[:lower:]]'"
abbr --add gl git pull
abbr --add glg git log --stat
abbr --add glgga git log --graph --decorate --all
abbr --add glgm git log --graph --max-count=10
abbr --add glgp git log --stat -p
abbr --add glod git log --graph --decorate --oneline
abbr --add glol git log --graph --oneline --decorate
abbr --add glols git log --graph --oneline --decorate --stat
abbr --add glp git log --graph --decorate --pretty
abbr --add gm git merge
abbr --add gma git merge --abort
abbr --add gp 'git push origin HEAD $(git tag --merged HEAD)'
abbr --add gpd git push --dry-run
abbr --add gpf git push --force-with-lease
abbr --add gpo git push origin
abbr --add gpt git push --tags
abbr --add gpu git push upstream
abbr --add gr git remote
abbr --add gra git remote add
abbr --add grb git rebase
abbr --add grba git rebase --abort
abbr --add grbc git rebase --continue
abbr --add grbi git rebase --interactive
abbr --add grbs git rebase --skip
abbr --add gres git reset
abbr --add grev git revert
abbr --add grh git reset HEAD
abbr --add grhh git reset HEAD --hard
abbr --add grm git rm
abbr --add grmc git rm --cached
abbr --add grmv git remote rename
abbr --add groh git reset origin/HEAD --hard
abbr --add grrm git remote remove
abbr --add grset git remote set-url
abbr --add grt "cd (git rev-parse --show-toplevel 2>/dev/null; or echo .)"
abbr --add gru git reset --
abbr --add gs git status
abbr --add gsb git status --branch
abbr --add gsd git sync
abbr --add gsh git show
abbr --add gsi git submodule init
abbr --add gsps git show --pretty=short --show-signature
abbr --add gss git status --short
abbr --add gst git status
abbr --add gsta git stash push
abbr --add gstaa git stash apply
abbr --add gstc git stash clear
abbr --add gstd git stash drop
abbr --add gstl git stash list
abbr --add gsts git stash show --text
abbr --add gsu git submodule update
abbr --add gsw git switch
abbr --add gswc git switch --create
abbr --add gts git tag -s
abbr --add gtv git tag -v

# Docker Abbreviations

abbr --add d docker
abbr --add dc docker compose
abbr --add dcu docker compose up -d
abbr --add dcd docker compose down
abbr --add dcp docker compose pull
abbr --add dclogs docker compose logs -f
abbr --add dcud docker compose up -d
abbr --add dcdown docker compose down
abbr --add dcudf docker compose up -d --force-recreate
abbr --add dcuf docker compose up -d --force-recreate
abbr --add dcup docker compose up -d
abbr --add dcupf docker compose up -d --force-recreate
abbr --add dpsa docker ps -a
abbr --add dim docker images
abbr --add dexec docker exec -it
abbr --add dstopall "docker stop (docker ps -q)"
abbr --add drmall "docker rm -f (docker ps -aq)"
abbr --add drmi docker image prune -a
abbr --add dnetrm docker network prune
abbr --add dclean docker system prune -a
abbr --add dbuild docker build --no-cache
abbr --add dcip docker inspect --format="{{.NetworkSettings.IPAddress}}"
abbr --add dlast "docker exec -it (docker ps -lq) bash"
abbr --add dlogs docker logs -f
abbr --add dlf docker logs -f

# Command wrappers

if type -q trash
    abbr --add t trash
end

if type -q rg
    abbr --add grep rg
end

if type -q nvim
    abbr --add vim nvim
end

function cat
    if type -q bat
        bat --paging=never -p $argv
    else
        command cat $argv
    end
end

function cp
    command cp -iv $argv
end

function docker-compose --wraps 'docker compose'
    docker compose $argv
end

function __dps_expand_abbr
    string replace -r '^dps' 'dps ' -- $argv[1]
end
abbr --add dps_combo --regex '^dps[arejfinmspctuwvz]+$' --function __dps_expand_abbr

function dps --wraps 'docker ps' -d "动态组合 docker ps 输出列与过滤范围"
    set -l show_all true
    set -l filter_exited false
    set -l json_mode false
    set -l need_size false
    set -l has_format false
    set -l has_quiet false
    set -l has_all false
    set -l has_size false
    set -l expect_val false
    set -l docker_args
    set -l cols

    for arg in $argv
        if test "$expect_val" = "true"
            set -a docker_args "$arg"
            set expect_val false
            continue
        end

        switch "$arg"
            case -h --help help
                echo "用法: dps [组合参数] [docker ps 原生参数...]"
                echo ""
                echo "范围与模式:"
                echo "  a  全部容器 (默认)"
                echo "  r  仅运行中容器 (不带 -a)"
                echo "  e  仅已退出容器 (--filter status=exited)"
                echo "  f  精简总览 (展开为 inmsp: ID/名称/镜像/状态/端口)"
                echo "  j  JSON 行输出 (--format \"{{json .}}\")"
                echo ""
                echo "字段字母 (按输入顺序排列; 1个字段无表头, 多个字段自动加 table 表头):"
                echo "  i  {{.ID}}          n  {{.Names}}       m  {{.Image}}"
                echo "  s  {{.Status}}      p  {{.Ports}}       c  {{.Command}}"
                echo "  t  {{.CreatedAt}}   u  {{.RunningFor}}  w  {{.Networks}}"
                echo "  v  {{.Mounts}}      z  {{.Size}} (自动附加 --size)"
                echo ""
                echo "示例: dps n | dps ni | dps spni | dps r ni | dps rf | dps -n 5"
                return 0
            case -f --filter --format -n --last
                if test "$arg" = "--format"
                    set has_format true
                end
                set -a docker_args "$arg"
                set expect_val true
            case '-*'
                if string match -q -- '--format=*' "$arg"
                    set has_format true
                end
                if test "$arg" = "-q" -o "$arg" = "--quiet"; or string match -qr '^-[alqs]*q[alqs]*$' -- "$arg"
                    set has_quiet true
                end
                if test "$arg" = "-a" -o "$arg" = "--all"; or string match -qr '^-[alqs]*a[alqs]*$' -- "$arg"
                    set has_all true
                end
                if test "$arg" = "-s" -o "$arg" = "--size"; or string match -qr '^-[alqs]*s[alqs]*$' -- "$arg"
                    set has_size true
                end
                set -a docker_args "$arg"
            case '*'
                for ch in (string split '' -- "$arg")
                    switch "$ch"
                        case a
                            set show_all true
                        case r
                            set show_all false
                        case e
                            set show_all true
                            set filter_exited true
                        case j
                            set json_mode true
                        case f
                            for fc in i n m s p
                                if not contains -- "$fc" $cols
                                    set -a cols "$fc"
                                end
                            end
                        case i n m s p c t u w v z
                            if test "$ch" = "z"
                                set need_size true
                            end
                            if not contains -- "$ch" $cols
                                set -a cols "$ch"
                            end
                        case '*'
                            echo "未知参数字符 '$ch' (来自 '$arg')，运行 'dps --help' 查看说明" >&2
                            return 1
                    end
                end
        end
    end

    if test "$expect_val" = "true"
        echo "错误: 参数缺少对应值" >&2
        return 1
    end

    set -l final_args
    if test "$show_all" = "true" -a "$has_all" = "false"
        set -a final_args -a
    end
    if test "$filter_exited" = "true"
        set -a final_args --filter "status=exited"
    end
    if test "$need_size" = "true" -a "$has_size" = "false"
        set -a final_args --size
    end
    set -a final_args $docker_args

    if test "$has_format" = "false" -a "$has_quiet" = "false"
        if test "$json_mode" = "true"
            set -a final_args --format "{{json .}}"
        else if test (count $cols) -gt 0
            set -l tpl_parts
            for c in $cols
                switch "$c"
                    case i
                        set -a tpl_parts '{{.ID}}'
                    case n
                        set -a tpl_parts '{{.Names}}'
                    case m
                        set -a tpl_parts '{{.Image}}'
                    case s
                        set -a tpl_parts '{{.Status}}'
                    case p
                        set -a tpl_parts '{{.Ports}}'
                    case c
                        set -a tpl_parts '{{.Command}}'
                    case t
                        set -a tpl_parts '{{.CreatedAt}}'
                    case u
                        set -a tpl_parts '{{.RunningFor}}'
                    case w
                        set -a tpl_parts '{{.Networks}}'
                    case v
                        set -a tpl_parts '{{.Mounts}}'
                    case z
                        set -a tpl_parts '{{.Size}}'
                end
            end
            set -l tpl (string join '\t' -- $tpl_parts)
            if test (count $cols) -ge 2
                set tpl "table $tpl"
            end
            set -a final_args --format "$tpl"
        end
    end

    docker ps $final_args
end

function git_log_pretty
    # 打印自适应宽度的横线 (使用 ─ 字符更美观)
    set_color grey
    string repeat -n $COLUMNS "─"
    set_color normal
    git log --graph --oneline --decorate \
        --format=format:'%C(bold green)%h%C(reset) - %C(bold blue)%ad%C(reset) %C(white)%s%C(reset)%C(bold yellow)%d%C(reset)' \
        --date=human \
        -10 $argv
end
abbr -a glog git_log_pretty

function gz
    if test (count $argv) -lt 1
        echo "用法: gz 文件或目录" >&2
        return 1
    end

    tar -czvf "$argv[1].tar.gz" "$argv[1]"
end

function l
    if type -q eza
        eza -lbF --git $argv
    else
        command ls -lbF $argv
    end
end

function lS
    if type -q eza
        eza -1 $argv
    else
        command ls -1 $argv
    end
end

function la
    if type -q eza
        eza -lbhHigUmuSa --time-style=long-iso --git --color-scale $argv
    else
        command ls -lAh $argv
    end
end

function ll
    if type -q eza
        eza -liangh --git $argv
    else
        command ls -laF $argv
    end
end

function ls
    if type -q eza
        eza $argv
    else
        command ls --color=auto $argv
    end
end

function lt
    if type -q eza
        eza --tree --level=2 $argv
    else
        command find . -maxdepth 2 -type d $argv
    end
end

function lx
    if type -q eza
        eza -lbhHigUmuSa@ --time-style=long-iso --git --color-scale $argv
    else
        command ls -lAh $argv
    end
end

function mcd
    if test (count $argv) -lt 1
        echo "用法: mcd 目录名" >&2
        return 1
    end

    mkdir -p -- $argv[1]
    and cd -- $argv[1]
end

function mv
    command mv -iv $argv
end

function multicd_cn
    cd (string repeat -n (math (string length -- $argv[1]) - 1) ../)
end

abbr --add dotdot_cn --regex '^。{2,}$' --function multicd_cn

function rd
    command rmdir $argv
end

function rm
    warn_rm
end

function sqlite
    command sqlite3 $argv
end

function ugz
    tar -xzvf $argv
end

function up -d "根据系统已安装的包管理器统一更新系统和工具"
    set -l step 1

    function __up_banner -a step title
        set -l padded_text (string pad -r -w 76 "$step. $title")
        echo "┌──────────────────────────────────────────────────────────────────────────────┐"
        echo "│ $padded_text │"
        echo "└──────────────────────────────────────────────────────────────────────────────┘"
    end

    # 1. APT
    if type -q apt
        __up_banner $step "APT Update & Upgrade"
        # 若有新添加的旧版 .list 源，在 update 前自动完成现代化
        if apt modernize-sources --assume-no 2>&1 | grep -q 'The following files need modernizing'
            sudo apt modernize-sources -y 2>/dev/null
        end
        # 若系统开启了 i386 多架构，自动为缺失架构字段的第三方 .sources 源补齐 Architectures: amd64
        if dpkg --print-foreign-architectures 2>/dev/null | grep -q 'i386'
            for f in /etc/apt/sources.list.d/*.sources
                if test -f "$f" -a "$f" != "/etc/apt/sources.list.d/ubuntu.sources"
                    if not grep -q '^Architectures:' "$f"
                        sudo sed -i '/^Suites:/a Architectures: amd64' "$f" 2>/dev/null
                    end
                end
            end
        end
        sudo apt update; and sudo apt upgrade -y; and sudo apt autoremove -y; and sudo apt autoclean
        set step (math $step + 1)
        echo ""
    end

    # 2. deb-get
    if type -q deb-get
        __up_banner $step "deb-get Update & Upgrade"
        sudo env DISABLE_APT=y deb-get update; and sudo env DISABLE_APT=y deb-get upgrade --dg-only

        # 清理已卸载 deb-get 软件的缓存（仅清理不在 /etc/deb-get/installed 中的包）
        set -l dg_installed (string split ' ' -f1 < /etc/deb-get/installed 2>/dev/null)
        for f in /var/cache/deb-get/*.json_extract /var/cache/deb-get/*.html
            test -e "$f"; or continue
            set -l app (basename -- "$f")
            set app (string replace -r '\.json_extract$' '' -- "$app")
            set app (string replace -r '\.html$' '' -- "$app")
            if not contains -- "$app" $dg_installed
                sudo rm -f "$f" "$f.etag" "$f.mode"
            end
        end
        for f in /var/cache/deb-get/*.deb
            test -e "$f"; or continue
            set -l app (dpkg-deb -f "$f" Package 2>/dev/null)
            if test -n "$app"; and not contains -- "$app" $dg_installed
                sudo rm -f "$f"
            end
        end

        set step (math $step + 1)
        echo ""
    end

    # 3. Snap
    if type -q snap
        __up_banner $step "Snap Refresh"
        sudo snap refresh
        set step (math $step + 1)
        echo ""
    end

    # 4. Flatpak
    if type -q flatpak
        __up_banner $step "Flatpak Update"
        flatpak update -y
        set step (math $step + 1)
        echo ""
    end

    # 5. Mise
    if type -q mise
        __up_banner $step "Mise Upgrade"
        mise up -q
        set step (math $step + 1)
        echo ""
    end

    function __up_fisher_update
        set -l fish_cfg_dir "$HOME/.config/fish"
        if set -q __fish_config_dir; and test -n "$__fish_config_dir"
            set fish_cfg_dir "$__fish_config_dir"
        end
        set -l cache_dir "$HOME/.cache/fish"
        if set -q XDG_CACHE_HOME; and test -n "$XDG_CACHE_HOME"
            set cache_dir "$XDG_CACHE_HOME/fish"
        end
        set -l rev_cache "$cache_dir/fisher_revs"
        set -l manifest "$fish_cfg_dir/fish_plugins"

        set -l installed (fisher list 2>/dev/null)
        set -l manifest_items
        if test -f "$manifest"
            for line in (string collect < "$manifest" | string split \n)
                set line (string trim -- "$line")
                if test -n "$line"; and not string match -qr '^#' -- "$line"
                    set -a manifest_items "$line"
                end
            end
        end

        set -l target_plugins $installed
        set -l sync_needed false
        if test (count $manifest_items) -gt 0
            set target_plugins $manifest_items
            if test (count $installed) -eq 0
                set sync_needed true
            else
                set -l norm_installed (printf '%s\n' $installed | string lower | sort -u | string join ',')
                set -l norm_manifest (printf '%s\n' $manifest_items | string lower | sort -u | string join ',')
                if test "$norm_installed" != "$norm_manifest"
                    set sync_needed true
                end
            end
        end

        if test (count $target_plugins) -eq 0
            echo "未检测到需要更新的 Fisher 插件。"
            return 0
        end

        # 无 git 时退化为 7 天周期更新，避免每次重复拉取压缩包
        if not type -q git
            set -l ts_cache "$cache_dir/fisher_last_update"
            set -l now (command date +%s)
            set -l last 0
            if test -f "$ts_cache"
                set last (string trim < "$ts_cache")
            end
            if test "$sync_needed" = "false"; and string match -qr '^[0-9]+$' -- "$last"; and test (math "$now - $last") -lt 604800
                echo "Fisher 插件 7 天内已更新过，本次跳过。"
                return 0
            end
            fisher update
            and begin
                command mkdir -p "$cache_dir"
                echo "$now" > "$ts_cache"
            end
            return $status
        end

        set -l tab (printf '\t')
        set -l cached_keys
        set -l cached_shas
        if test -f "$rev_cache"
            for line in (string collect < "$rev_cache" | string split \n)
                set -l kv (string split --max 1 -- "$tab" "$line")
                if test (count $kv) -eq 2
                    set -a cached_keys (string lower -- "$kv[1]")
                    set -a cached_shas "$kv[2]"
                end
            end
        end

        set -l check_args
        set -l expected_remote 0
        set -l new_keys
        set -l new_shas
        set -l changed_plugins

        for p in $target_plugins
            set -l key (string lower -- "$p")
            if string match -qr '^(~|/)' -- "$p"
                set -l local_dir (string replace -r '^~' "$HOME" -- "$p")
                if test -d "$local_dir/.git"
                    set -l sha (command git -C "$local_dir" rev-parse HEAD 2>/dev/null)
                    if test -n "$sha"
                        set -a new_keys "$key"
                        set -a new_shas "$sha"
                        continue
                    end
                end
                set -a changed_plugins "$p"
                continue
            end

            set -l parts (string split --max 1 '@' -- "$p")
            set -l repo $parts[1]
            set -l ref HEAD
            if test (count $parts) -ge 2; and test -n "$parts[2]"
                set ref $parts[2]
            end

            if string match -qr '^[0-9a-fA-F]{7,40}$' -- "$ref"
                set -a new_keys "$key"
                set -a new_shas "$ref"
                continue
            end

            set -l url "https://github.com/$repo.git"
            if string match -qr '^https?://' -- "$repo"
                set url "$repo"
            else if string match -qr '^gitlab\.com/' -- "$repo"
                set url "https://$repo.git"
            end
            set expected_remote (math $expected_remote + 1)
            set -a check_args "$p" "$url" "$ref"
        end

        set -l remote_checked 0
        if test $expected_remote -gt 0
            set -l results (printf '%s\0' $check_args | command xargs -0 -n 3 -P 3 sh -c '
                p="$1"; url="$2"; ref="$3"
                out=$(GIT_TERMINAL_PROMPT=0 timeout 10 git ls-remote -- "$url" "$ref" 2>/dev/null) || \
                    out=$(GIT_TERMINAL_PROMPT=0 timeout 10 git ls-remote -- "$url" "$ref" 2>/dev/null) || exit 0
                sha=$(printf "%s\n" "$out" | head -n1 | cut -f1)
                [ -n "$sha" ] && printf "%s\t%s\n" "$p" "$sha"
            ' _)

            for row in $results
                set -l kv (string split --max 1 -- "$tab" "$row")
                if test (count $kv) -eq 2
                    set remote_checked (math $remote_checked + 1)
                    set -a new_keys (string lower -- "$kv[1]")
                    set -a new_shas "$kv[2]"
                end
            end

            if test $remote_checked -eq 0; and test "$sync_needed" = "false"; and test (count $changed_plugins) -eq 0
                echo "警告: 无法检查 Fisher 插件远程更新（网络超时或无法连接远程仓库），跳过本次更新。"
                return 0
            end
            if test $remote_checked -lt $expected_remote
                echo "警告: 部分插件未能检查远程状态 ($remote_checked/$expected_remote)，已跳过失败项。"
            end
        end

        if test "$sync_needed" = "false"
            for p in $target_plugins
                set -l key (string lower -- "$p")
                set -l n_idx (contains -i -- "$key" $new_keys)
                if test -z "$n_idx"
                    continue
                end
                set -l o_idx (contains -i -- "$key" $cached_keys)
                if test -z "$o_idx"; or test "$cached_shas[$o_idx]" != "$new_shas[$n_idx]"
                    set -a changed_plugins "$p"
                end
            end

            if test (count $changed_plugins) -eq 0
                echo "所有 Fisher 插件均为最新版本。"
                return 0
            end
        end

        set -l update_ok false
        if test "$sync_needed" = "true"; or test (count $changed_plugins) -eq (count $target_plugins)
            fisher update
            and set update_ok true
        else
            echo "检测到有更新的插件: "(string join ', ' -- $changed_plugins)
            fisher update $changed_plugins
            and set update_ok true
        end

        if test "$update_ok" = "true"
            command mkdir -p "$cache_dir"
            set -l tmp_cache "$rev_cache.tmp"
            printf '' > "$tmp_cache"
            for p in $target_plugins
                set -l key (string lower -- "$p")
                set -l sha ""
                set -l n_idx (contains -i -- "$key" $new_keys)
                set -l o_idx (contains -i -- "$key" $cached_keys)
                if test -n "$n_idx"
                    set sha "$new_shas[$n_idx]"
                else if test -n "$o_idx"
                    set sha "$cached_shas[$o_idx]"
                end
                if test -n "$sha"
                    printf '%s\t%s\n' "$key" "$sha" >> "$tmp_cache"
                end
            end
            command mv -f "$tmp_cache" "$rev_cache"
        end
    end

    # 6. Fisher
    if type -q fisher
        __up_banner $step "Fisher Plugins Update"
        __up_fisher_update
        set step (math $step + 1)
        echo ""
    end

    # 7. npx skills
    if type -q npx; and npx --no-install skills --version >/dev/null 2>&1
        __up_banner $step "npx skills Update"
        npx skills update -g
        set step (math $step + 1)
        echo ""
    end

    functions -e __up_banner __up_fisher_update
end

function dsns -d "Docker 容器内存统计与主机占用汇总"
    set -l host_total (awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null)
    docker stats --no-stream --format "table {{.ID}}\t{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}\t{{.PIDs}}" | awk -v host_total="$host_total" '
    NR==1 {print $0; next} 
    {
        print $0;
        if (match($0, /[0-9.]+[KMG]?i?B[ ]+\/[ ]+[0-9.]+[KMG]?i?B/)) {
            str = substr($0, RSTART, RLENGTH);
            split(str, parts, "/");
            match(parts[1], /[0-9.]+/);
            u_val = substr(parts[1], RSTART, RLENGTH);
            u_unit = substr(parts[1], RSTART+RLENGTH);
            gsub(/[ ]/, "", u_unit);
            if (u_unit ~ /GiB/) u_val *= 1024;
            else if (u_unit ~ /KiB/) u_val /= 1024;
            else if (u_unit ~ /B$/ && u_unit !~ /MiB/ && u_unit !~ /KiB/) u_val /= (1024*1024);
            u_sum += u_val;
        }
    } END {
        host_total_mib = host_total / 1024;
        if (host_total_mib > 0) 
            printf "\nTotal Memory Usage: %.2f MiB (%.2f%% of Host Total)\n", u_sum, (u_sum / host_total_mib) * 100;
        else 
            printf "\nTotal Memory Usage: %.2f MiB\n", u_sum;
    }'
end

function warn_rm
    if type -q trash
        echo "🚨 警告：rm 功能已禁用！" >&2
        echo " " >&2
        echo "请使用安全的 'trash file' 命令将文件放入回收站。" >&2
        echo "用 '\\rm file' 可强制使用系统 rm 功能。" >&2
        return 1
    else
        echo "🚨 警告：rm 功能已禁用！" >&2
        echo " " >&2
        echo "请安装 'trash-cli' 以使用回收站代替 rm。" >&2
        echo " " >&2
        echo "• sudo apt install trash-cli" >&2
        echo " " >&2
        echo "用 '\\rm file' 可强制使用系统 rm 功能。" >&2
        return 1
    end
end

# Starship 主题快捷切换
function starship-plain -d "切换为无 Nerd 字体纯文本 Starship 主题"
    set -gx STARSHIP_CONFIG $HOME/.config/starship-plain.toml
    echo "✔ 已切换为 Starship 纯文本兼容主题"
end

function starship-rainbow -d "恢复为默认 Starship 主题 (如 Gruvbox Rainbow)"
    set -e STARSHIP_CONFIG
    echo "✔ 已恢复为 Starship 默认预设主题"
end

if type -q nvim
    abbr --add vim nvim
end

# 加载本机额外别名（不受 dotfiles 更新覆盖）
if test -f $HOME/.config/fish/functions/aliases.local.fish
    source $HOME/.config/fish/functions/aliases.local.fish
end
