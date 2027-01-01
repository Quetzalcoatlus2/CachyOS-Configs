export PATH="$HOME/.local/bin:$PATH"
typeset -g POWERLEVEL9K_INSTANT_PROMPT=quiet

# Only draw the banner on a real terminal: `zsh -i -c ...` and piped shells
# shouldn't pay ~0.4s or emit fastfetch output into captured output.
[[ -t 1 ]] && FORCE_COLOR=1 fastfetch 2>/dev/null

# Enable Powerlevel10k instant prompt. Should stay close to the top of ~/.zshrc.
# Initialization code that may require console input (password prompts, [y/n]
# confirmations, etc.) must go above this block; everything else may go below.
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# cachyos-config.zsh defines `alias cleanup="sudo pacman -Rsn $(pacman -Qtdq)"`,
# which runs `pacman -Qtdq` eagerly (~0.3s) on every shell start. The cleanup
# function below replaces that alias anyway, so short-circuit only that exact
# query while sourcing the distro defaults, then restore real pacman.
pacman() {
    if [[ $# -eq 1 && $1 == -Qtdq ]]; then
        return 1
    fi
    command pacman "$@"
}
source /usr/share/cachyos-zsh-config/cachyos-config.zsh
unfunction pacman

# ~/.p10k.zsh is already sourced by cachyos-config.zsh above; sourcing it
# again just reruns the 1.7k-line config for every new shell.

# Overrides the p10k default threshold of 3s (set in ~/.p10k.zsh) so every command shows its duration.
typeset -g POWERLEVEL9K_COMMAND_EXECUTION_TIME_THRESHOLD=0

export EDITOR="micro"
export VISUAL="micro"
export NEWT_COLORS='root=white,default:border=white,default:window=white,default:shadow=default,default:title=white,default:button=white,default:actbutton=black,white:checkbox=white,default:actcheckbox=black,white:entry=white,default:label=white,default:listbox=white,default:actlistbox=white,default:sellistbox=black,white:actsellistbox=black,white'
alias xdg-mime='nocorrect xdg-mime'

# Shell workflow enhancements
setopt autocd
setopt interactivecomments
export COLORTERM=truecolor
export HISTORY_IGNORE="(\&|[bf]g|c|clear|history|exit|q|pwd|* --help)"

unalias update cleanup 2>/dev/null

function update {
  command paru \
    --pacman /usr/local/bin/pacman-filtered \
    --combinedupgrade \
    --upgrademenu \
    --color always \
    -Syu

  local rc=$?
  if (( rc == 0 )) && [[ -x "$HOME/.local/bin/update-scenefx" ]]; then
    "$HOME/.local/bin/update-scenefx" --install || true
  fi
  pkill -RTMIN+8 -x waybar 2>/dev/null || true
  return "$rc"
}

if command -v atuin >/dev/null 2>&1; then
  eval "$(atuin init zsh)"
  bindkey -M vicmd '^R' atuin-search
fi
setopt correct_all

# Format man pages with bat syntax highlighting
if command -v bat >/dev/null 2>&1; then
    export MANROFFOPT="-c"
    export MANPAGER="sh -c 'col -bx | bat -l man -p'"
fi

# CachyOS directory, process, and package telemetry aliases
if command -v eza >/dev/null 2>&1; then
    alias ls='eza -al --color=always --group-directories-first --icons'
    alias la='eza -a --color=always --group-directories-first --icons'
    alias ll='eza -l --color=always --group-directories-first --icons'
    alias lt='eza -aT --color=always --group-directories-first --icons'
    alias l.="eza -a | grep -e '^\.'"
fi
if command -v btop >/dev/null 2>&1; then
    alias top='btop'
fi
if command -v duf >/dev/null 2>&1; then
    alias df='duf'
fi

alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias .....='cd ../../../..'
alias tarnow='tar -acf '
alias untar='tar -zxvf '
alias wget='wget -c '
alias psmem='ps auxf | sort -nr -k 4'
alias psmem10='ps auxf | sort -nr -k 4 | head -10'
alias big="expac -H M '%m\t%n' | sort -h | nl"
alias rip="expac --timefmt='%Y-%m-%d %T' '%l\t%n %v' | sort | tail -200 | nl"
alias gitpkg='pacman -Q | grep -i "\-git" | wc -l'
alias mirror='run0 cachyos-rate-mirrors'
alias fixpacman='run0 rm /var/lib/pacman/db.lck'
function cleanup {
  local -a orphans=(${(f)"$(pacman -Qtdq)"})
  if (( ! ${#orphans} )); then
    print 'No orphaned packages to remove.'
    return 0
  fi
  run0 pacman -Rns -- "${orphans[@]}"
}
alias jctl='journalctl -p 3 -xb'
alias tb='nc termbin.com 9999'
