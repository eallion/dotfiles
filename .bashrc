# 此文件仅用于 Bash + Oh My Bash，在其他 Shell 下直接跳过
[ -z "$BASH_VERSION" ] && return

# Enable the subsequent settings only in interactive sessions
case $- in
  *i*) ;;
    *) return;;
esac

export PATH="$HOME/.local/bin:$HOME/bin:/usr/local/bin:/usr/local/go/bin:/var/lib/flatpak/exports/bin:$PATH"

# Path to your oh-my-bash installation.
export OSH="$HOME/.oh-my-bash"

# Set name of the theme to load. Optionally, if you set this to "random"
# it'll load a random theme each time that oh-my-bash is loaded.
OSH_THEME=""

# If you set OSH_THEME to "random", you can ignore themes you don't like.
# OMB_THEME_RANDOM_IGNORED=("powerbash10k" "wanelo")
# You can also specify the list from which a theme is randomly selected:
# OMB_THEME_RANDOM_CANDIDATES=("font" "powerline-light" "minimal")

# Uncomment the following line to use case-sensitive completion.
# OMB_CASE_SENSITIVE="true"

# Uncomment the following line to use hyphen-insensitive completion. Case
# sensitive completion must be off. _ and - will be interchangeable.
# OMB_HYPHEN_SENSITIVE="false"

# Uncomment the following line to disable bi-weekly auto-update checks.
# DISABLE_AUTO_UPDATE="true"

# Uncomment the following line to change how often to auto-update (in days).
# export UPDATE_OSH_DAYS=13

# Uncomment the following line to disable colors in ls.
# DISABLE_LS_COLORS="true"

# Uncomment the following line to disable auto-setting terminal title.
# DISABLE_AUTO_TITLE="true"

# Uncomment the following line to enable command auto-correction.
# ENABLE_CORRECTION="true"

# Uncomment the following line to display red dots whilst waiting for completion.
# COMPLETION_WAITING_DOTS="true"

# Uncomment the following line if you want to disable marking untracked files
# under VCS as dirty. This makes repository status check for large repositories
# much, much faster.
# DISABLE_UNTRACKED_FILES_DIRTY="true"

# Uncomment the following line if you don't want the repository to be considered dirty
# if there are untracked files.
# SCM_GIT_DISABLE_UNTRACKED_DIRTY="true"

# Uncomment the following line if you want to completely ignore the presence
# of untracked files in the repository.
# SCM_GIT_IGNORE_UNTRACKED="true"

# Uncomment the following line if you want to change the command execution time
# stamp shown in the history command output.  One of the following values can
# be used to specify the timestamp format.
# * 'mm/dd/yyyy'     # mm/dd/yyyy + time
# * 'dd.mm.yyyy'     # dd.mm.yyyy + time
# * 'yyyy-mm-dd'     # yyyy-mm-dd + time
# * '[mm/dd/yyyy]'   # [mm/dd/yyyy] + [time] with colors
# * '[dd.mm.yyyy]'   # [dd.mm.yyyy] + [time] with colors
# * '[yyyy-mm-dd]'   # [yyyy-mm-dd] + [time] with colors
# If not set, the default value is 'yyyy-mm-dd'.
# HIST_STAMPS='yyyy-mm-dd'

# Uncomment the following line if you do not want OMB to overwrite the existing
# aliases by the default OMB aliases defined in lib/*.sh
# OMB_DEFAULT_ALIASES="check"

# Would you like to use another custom folder than $OSH/custom?
# OSH_CUSTOM=/path/to/new-custom-folder

# To disable the uses of "sudo" by oh-my-bash, please set "false" to
# this variable.  The default behavior for the empty value is "true".
OMB_USE_SUDO=true

# To enable/disable display of Python virtualenv and condaenv
# OMB_PROMPT_SHOW_PYTHON_VENV=true  # enable
# OMB_PROMPT_SHOW_PYTHON_VENV=false # disable

# To enable/disable Spack environment information
# OMB_PROMPT_SHOW_SPACK_ENV=true  # enable
# OMB_PROMPT_SHOW_SPACK_ENV=false # disable

# Which completions would you like to load? (completions can be found in ~/.oh-my-bash/completions/*)
# Custom completions may be added to ~/.oh-my-bash/custom/completions/
# Example format: completions=(ssh git bundler gem pip pip3)
# Add wisely, as too many completions slow down shell startup.
completions=(
  git
  composer
  ssh
)

# Which aliases would you like to load? (aliases can be found in ~/.oh-my-bash/aliases/*)
# Custom aliases may be added to ~/.oh-my-bash/custom/aliases/
# Example format: aliases=(vagrant composer git-avh)
# Add wisely, as too many aliases slow down shell startup.
aliases=(
  general
)

# Which plugins would you like to load? (plugins can be found in ~/.oh-my-bash/plugins/*)
# Custom plugins may be added to ~/.oh-my-bash/custom/plugins/
# Example format: plugins=(rails git textmate ruby lighthouse)
# Add wisely, as too many plugins slow down shell startup.
plugins=(
  git
  bashmarks
  bu
  starship
  sudo
)

# Which plugins would you like to conditionally load? (plugins can be found in ~/.oh-my-bash/plugins/*)
# Custom plugins may be added to ~/.oh-my-bash/custom/plugins/
# Example format:
#  if [ "$DISPLAY" ] || [ "$SSH" ]; then
#      plugins+=(tmux-autoattach)
#  fi

# If you want to reduce the initialization cost of the "tput" command to
# initialize color escape sequences, you can uncomment the following setting.
# This disables the use of the "tput" command, and the escape sequences are
# initialized to be the ANSI version:
#
#OMB_TERM_USE_TPUT=no

# Starship 终端字体自适应与保护
if command -v starship &>/dev/null; then
  # 终端定义保护
  if [[ "$TERM" == "xterm-ghostty" ]]; then
    if ! infocmp -a xterm-ghostty &>/dev/null; then
      export TERM=xterm-256color
    fi
  fi

  # Starship 智能主题适配逻辑：默认使用主配置，仅在明确不支持 Nerd Font 环境下自动降级
  is_plain_env=false
  if [[ -n "$STARSHIP_PLAIN" && "$STARSHIP_PLAIN" != "0" ]]; then
    is_plain_env=true
  elif [[ "$TERM" =~ ^(linux|dumb|vt100|vt102|vt220|ansi|console)$ ]]; then
    is_plain_env=true
  elif [[ -n "$VNCDESKTOP" || -n "$VNC_PORT" || -n "$VNC_SOCKET" || -n "$XRDP_SESSION" || -n "$XRDP_SOCKET_PATH" ]]; then
    is_plain_env=true
  elif [[ -n "$DISPLAY" && -z "$SSH_CONNECTION" && -z "$SSH_CLIENT" && "$TERM" != "xterm-ghostty" && "$TERM" != "xterm-kitty" && ! "$TERM_PROGRAM" =~ ^(ghostty|kitty|WezTerm|vscode|iTerm\.app)$ ]]; then
    is_plain_env=true
  elif [[ -z "$SSH_CONNECTION" && -z "$SSH_CLIENT" && "$TERM" =~ xterm && -z "$COLORTERM" && "$TERM" != "xterm-ghostty" && "$TERM" != "xterm-kitty" && ! "$TERM_PROGRAM" =~ ^(ghostty|kitty|WezTerm|vscode|iTerm\.app)$ ]]; then
    is_plain_env=true
  fi

  if [[ "$is_plain_env" == true && -f "$HOME/.config/starship-plain.toml" ]]; then
    export STARSHIP_CONFIG="$HOME/.config/starship-plain.toml"
  else
    unset STARSHIP_CONFIG
  fi

  # 如果未安装 Oh My Bash，或者 OMB 未启用 starship 插件，直接在此初始化
  if [[ ! -d "$OSH" ]] || [[ ! -f "$OSH/custom/plugins/starship/starship.plugin.sh" ]]; then
    eval "$(starship init bash)"
  fi
fi

# Oh My Bash (仅在已安装时加载)
if [[ -d "$OSH" && -f "$OSH/oh-my-bash.sh" ]]; then
  source "$OSH"/oh-my-bash.sh
fi

# User configuration
# export MANPATH="/usr/local/man:$MANPATH"

# You may need to manually set your language environment
# export LANG=en_US.UTF-8

# Preferred editor for local and remote sessions
# if [[ -n $SSH_CONNECTION ]]; then
#   export EDITOR='vim'
# else
#   export EDITOR='mvim'
# fi

# Compilation flags
# export ARCHFLAGS="-arch x86_64"

# ssh
# export SSH_KEY_PATH="~/.ssh/rsa_id"

# Set personal aliases, overriding those provided by oh-my-bash libs,
# plugins, and themes. Aliases can be placed here, though oh-my-bash
# users are encouraged to define aliases within the OSH_CUSTOM folder.
# For a full list of active aliases, run `alias`.
#
# Example aliases
# alias bashconfig="mate ~/.bashrc"
# alias ohmybash="mate ~/.oh-my-bash"

# Custom
if command -v nvim &>/dev/null; then
    export EDITOR="nvim"
else
    export EDITOR="vim"
fi
export HISTSIZE=10000
export HISTFILESIZE=10000

# 大小写不敏感补全（如小写 cd w<Tab> 可补全 WordSpace）
if [[ "${OMB_CASE_SENSITIVE:-}" != "true" ]]; then
    bind 'set completion-ignore-case on' 2>/dev/null
fi

# Zoxide (智能目录跳转)
if command -v zoxide &>/dev/null; then
    eval "$(zoxide init bash)"
fi

# Custom Aliases
# 加载通用 Alias 文件
[ -f ~/.aliases ] && source ~/.aliases

# 你的远程会话信息显示逻辑
if [[ -f "$HOME/.login_info.sh" ]]; then
    bash "$HOME/.login_info.sh"
fi

# Mise (Version Manager)
if command -v mise &>/dev/null; then
    eval "$(mise activate bash)"
fi

# 统一 locale（放在 .bashrc.local 之前，方便本机配置覆盖）
export LANG="en_US.UTF-8"
export LC_ALL="en_US.UTF-8"

# 本地自定义配置（放置本机专属环境变量或第三方工具初始化，不受 dotfiles 更新覆盖）
[ -f ~/.bashrc.local ] && source ~/.bashrc.local
