# My dotfiles

My dotfiles, keep it simple.

> **注意**：本脚本专为 **Debian / Ubuntu (Deb 系)** 系统设计，仅支持 Deb 系 Linux 发行版。

### Setup

#### 方法一：安装 `dot` 交互菜单或直接在线执行

支持直接运行交互式菜单，也支持将脚本安装为全局命令 `/usr/local/bin/dot`：

**1. 安装 `dot` 命令并打开交互菜单（推荐）：**

```bash
# GitHub 源安装 dot 命令
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --install

# CNB 国内镜像安装 dot 命令
curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- --install

# 安装后直接输入 dot 打开交互菜单（或使用 --update / --remove）
dot
```

**2. 直接在线一键初始化（GitHub / CNB 源）：**

- 打开交互菜单（不带参数直接运行）：
```bash
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash
```

- Fish 全流程初始化（开发 / 桌面推荐）：
```bash
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- fish
# 国内 CNB 镜像：
curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- fish
```

- Bash 全流程初始化（服务器 / 通用推荐）：
```bash
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- bash
# 国内 CNB 镜像：
curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- bash
```

#### 方法二：克隆仓库本地运行

```bash
git clone https://github.com/eallion/dotfiles.git && cd dotfiles
```

```bash
./install.sh              # 打开 dot 交互菜单
./install.sh --install    # 安装全局命令 dot (/usr/local/bin/dot)
./install.sh fish         # 直接执行 Fish 完整初始化流程
./install.sh bash         # 直接执行 Bash 完整初始化流程
```

#### 按模块单独执行（支持 `curl` 传参 / `dot` / `./install.sh`）

所有模块均支持单独调用或自由组合。若已安装 `dot`，可直接运行 `dot <参数>`；未安装时可通过 `curl ... | bash -s -- <参数>` 传参执行：

- 常见 `curl` 在线传参列表（国内环境可将链接替换为 CNB 源 `https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh`）：
```bash
# 菜单与 dot 命令管理
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --help                    # 查看全部支持参数
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --install                 # 安装 /usr/local/bin/dot
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --update                  # 升级 /usr/local/bin/dot
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --remove                  # 卸载 /usr/local/bin/dot
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --user                    # 用户创建/切换与 sudo 免密配置
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --rollback                # 从最新备份恢复配置

# 软件包、Shell 与终端美化
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --apt                     # 统一 APT 软件包安装分支
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --bash-aliases            # 仅更新 ~/.aliases
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --fish-aliases            # 仅更新 ~/.config/fish/functions/aliases.fish
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --backup --bash-config     # 备份后更新 Bash 配置 (.bashrc / .aliases)
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --backup --fish-config     # 备份后更新 Fish 配置 (config.fish / aliases.fish)
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --bash                    # 仅跑 Bash 配置段 (OMB + CLI 工具 + Bash 配置)
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --fish                    # 仅跑 Fish 配置段 (Fish + CLI 工具 + Fish 配置 + Fisher)
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --starship                # 仅安装/更新 Starship 并配置主题
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --fonts                   # 安装编程字体 (JetBrains Maple Mono / JetBrains Mono / OpenMono 等，Nerd 可选)
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --git                     # 仅配置 .gitconfig
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --ghostty                 # 仅安装 Ghostty 配置

# 服务、安全与开发工具
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --ssh                     # 仅配置 SSH 端口、密钥与登录策略
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --ufw                     # 仅安装与配置 UFW 防火墙
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --fail2ban                # 仅安装与配置 Fail2ban
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --ssh --ufw --fail2ban    # 组合配置 SSH + UFW + Fail2ban
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --docker                  # 安装 Docker (可选官方/清华/阿里/腾讯源) 与配置 daemon.json
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --docker --ufw-docker     # 安装 Docker 并配置 ufw-docker 规则
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --mise                    # 仅安装 Mise（及可选 Node.js / pnpm）
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/setup.sh | bash -s -- --deb-get                 # 仅安装与配置 deb-get

# 国内 CNB 源与 GitHub 代理传参示例
curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- --fail2ban
curl -fsSL https://cnb.cool/eallion/dotfiles/-/git/raw/main/setup.sh | bash -s -- --starship --gh-proxy https://axisnow.gh-proxy.org/
```

| 参数 | 说明 |
|------|------|
| `--install` / `--update` | 安装或升级全局命令 `/usr/local/bin/dot` |
| `--remove` / `--uninstall` | 卸载 `/usr/local/bin/dot`（保留所有个人配置与备份） |
| `--menu` / `--all` | 强制进入交互菜单，或显式执行新机器完整初始化全流程 |
| `--apt` / `--tools` | 统一 APT 软件包安装分支（基础工具 + Fish + 现代 CLI 工具） |
| `--basic-tools` / `--cli-tools` | 仅安装基础工具或仅安装当前目标 Shell 现代 CLI 工具 |
| `--bash-aliases` / `--fish-aliases` / `--aliases` | 仅更新 Bash、Fish 或当前目标 Shell 的 Aliases 文件 |
| `--bash` / `--fish` | 仅运行 Bash 或 Fish 配置段（不含 Docker/SSH/安全服务） |
| `--bash-config` / `--fish-config` / `--shell-config` | 仅安装对应 Shell 配置文件 |
| `--omb` / `--fisher` | 仅安装 Oh My Bash 或 Fisher 及插件 |
| `--starship` / `--fonts` | 仅配置 Starship 主题，或安装多款常见编程字体（可选 Nerd 版） |
| `--git` / `--ghostty` | 仅安装并配置 `.gitconfig` 或 Ghostty 配置 |
| `--mise` / `--deb-get` / `--apt-modernize` | 仅配置 Mise、deb-get 或 APT DEB822 (`.sources`) 源转换 |
| `--docker` | 安装 Docker（官方 / 清华 / 阿里 / 腾讯源）并询问配置 `docker.eallion.com` 与禁用 IPv6 |
| `--ssh` / `--ufw` / `--ufw-docker` / `--fail2ban` | 分别配置 SSH、UFW 防火墙、`ufw-docker` 与 Fail2ban |
| `--user` / `--backup` | 检查/创建/切换用户与 `sudo` 免密，或仅备份现有配置文件 |
| `--gh-proxy <URL>` | 预设 GitHub 加速前缀（传入 `none` 直连；交互模式下询问启用且不强制内网节点） |
| `--raw-base <URL>` | 预设在线下载源（支持 URL、`github`、`cnb`） |
| `-h` / `--help` | 查看完整参数说明 |

#### 回滚配置

如果安装后需要恢复之前的配置：

```bash
./install.sh --rollback
```

备份文件保存在 `~/.config/dotfiles/` 目录下，每次安装会创建带时间戳的备份。

#### 清除备份

如果不再需要备份文件，可以清除所有备份：

```bash
./install.sh --clean-backup
```

#### 功能特性

**共同特性：**

- **统一别名管理**：`~/.aliases` 跨 Shell 共享，一致的操作体验。
- **现代化工具链**：集成 `btop`、`zoxide`、`ripgrep`、`trash-cli` 等常用工具。
- **安全防护**：`mv`/`cp`/`rm` 增加安全提示，`rm` 自动关联 `trash-cli`。
- sudo 免密码配置 (可选)。
- 安装 [Starship](https://starship.rs/) 及 [Gruvbox Rainbow Preset](https://starship.rs/presets/gruvbox-rainbow)。
- 可选安装 Git 配置。

**Bash 特性 (Server)：**

- **Oh My Bash**：可选轻量增强。
- **精简工具链**：服务器环境仅提供 `trash-cli`、`ripgrep`、`zoxide`、`btop`，保留原生 `ls`/`cat`/`grep` 行为。

**Fish 特性 (Desktop/Dev)：**

- **原生配置**：使用 `~/.config/fish/config.fish` 和 `functions` 目录管理配置。
- **现代工具链**：同样接入 `starship`, `zoxide`, `fzf`, `mise`, `eza`, `bat`。
- **别名迁移**：把常用别名翻译成 Fish 函数和 `abbr`，保留原有使用习惯。

---

# Tips

以下内容由 `setup.sh` 自动处理，仅供参考。

### Install oh-my-bash

> https://github.com/ohmybash/oh-my-bash

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/ohmybash/oh-my-bash/master/tools/install.sh)"

curl -sSL https://raw.githubusercontent.com/eallion/dotfiles/refs/heads/main/.bashrc -o "$HOME/.bashrc"
```

### Install Starship

> [Gruvbox Rainbow Preset](https://starship.rs/presets/gruvbox-rainbow)

```bash
curl -sS https://starship.rs/install.sh | sh
starship preset gruvbox-rainbow -o ~/.config/starship.toml
sed -i '1s/^/eval "$(starship init bash)"\n/' ~/.bashrc
source ~/.bashrc
```

### Install JetBrains Maple Mono

> https://github.com/SpaceTimee/Fusion-JetBrainsMapleMono

```bash
wget https://github.com/SpaceTimee/Fusion-JetBrainsMapleMono/releases/latest/download/JetBrainsMapleMono-NF-XX-XX-XX.zip
unzip JetBrainsMapleMono-NF-XX-XX-XX.zip
mkdir -p ~/.local/share/fonts
mv *.ttf ~/.local/share/fonts/
rm JetBrainsMapleMono-NF-XX-XX-XX.zip LICENSE.txt
fc-cache -f -v
```

### Install Smiley Sans

> https://github.com/atelier-anchor/smiley-sans

```bash
wget https://github.com/atelier-anchor/smiley-sans/releases/download/v2.0.1/smiley-sans-v2.0.1.zip
unzip smiley-sans-v2.0.1.zip
mkdir -p ~/.fonts
mv SmileySans-* ~/.fonts
rm smiley-sans-v2.0.1.zip
fc-cache -f -v
```

### Install Mise

> https://mise.jdx.dev/  
> Dev tools manager (Node.js, Python, etc.)

```bash
# APT 安装
sudo apt-get update -y && sudo apt-get install -y gpg curl
sudo install -dm 755 /etc/apt/keyrings
curl -fSs https://mise.jdx.dev/gpg-key.pub | gpg --dearmor | sudo tee /etc/apt/keyrings/mise-archive-keyring.gpg > /dev/null
echo "deb [signed-by=/etc/apt/keyrings/mise-archive-keyring.gpg arch=amd64,arm64,armhf] https://mise.jdx.dev/deb stable main" | sudo tee /etc/apt/sources.list.d/mise.list > /dev/null
sudo apt-get update -y
sudo apt-get install -y mise

# 添加到 shell 配置
# Bash:
echo 'eval "$(mise activate bash)"' >> ~/.bashrc
# Fish:
echo 'mise activate fish | source' >> ~/.config/fish/config.fish

# 使用 mise 安装 Node.js 和 pnpm
mise use --global node@lts
mise use --global pnpm@latest
```

### Install Docker

> https://docs.docker.com/engine/install/ubuntu/

```bash
# 使用官方安装脚本
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh

# 添加用户到 docker 组
sudo groupadd docker
sudo usermod -aG docker $USER
newgrp docker

# 配置 Docker 服务（可选）
sudo systemctl disable docker.service
sudo systemctl disable docker.socket
sudo systemctl disable containerd.service
```

### Install UFW

> https://help.ubuntu.com/community/UFW

```bash
# 安装 UFW
sudo apt-get install -y ufw

# 配置默认策略
sudo ufw default deny incoming
sudo ufw default allow outgoing

# 允许 SSH
sudo ufw allow ssh

# 启用 UFW
sudo ufw --force enable

# 查看状态
sudo ufw status
```

### Install UFW Docker

> https://github.com/chaifeng/ufw-docker

```bash
# 下载 ufw-docker 脚本
sudo wget -O /usr/local/bin/ufw-docker https://github.com/chaifeng/ufw-docker/raw/master/ufw-docker
sudo chmod +x /usr/local/bin/ufw-docker

# 配置 UFW Docker 规则
sudo tee -a /etc/ufw/after.rules > /dev/null <<EOF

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

# 重新加载 UFW
sudo ufw reload

# 使用示例
ufw-docker allow nginx
ufw-docker allow mysql
```

### Install Ghostty

> https://ghostty.org/

```bash
# 下载并安装 Ghostty (根据你的系统选择合适的包)
# Ubuntu/Debian:
curl -fsSL https://github.com/ghostty-org/ghostty/releases/latest/download/ghostty_amd64.deb -o ghostty.deb
sudo dpkg -i ghostty.deb

# 或者从源码编译 (需要 Go)
git clone https://github.com/ghostty-org/ghostty
cd ghostty
sudo apt install libgtk-4-dev libadwaita-1-dev
go build -o ghostty ./cmd/ghostty

# 配置 Ghostty
mkdir -p ~/.config/ghostty

# 下载配置文件
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/.config/ghostty/config.ghostty -o ~/.config/ghostty/config.ghostty
curl -fsSL https://raw.githubusercontent.com/eallion/dotfiles/main/.config/ghostty/auto/theme.ghostty -o ~/.config/ghostty/auto/theme.ghostty
```
