# Oculus Desktop: small developer shell defaults (interactive bash/zsh only).
# Opt out by creating ~/.config/oculus/no-dev-shell.
[ -n "${BASH_VERSION:-}${ZSH_VERSION:-}" ] || return 0
case $- in *i*) ;; *) return 0 ;; esac
[ -e "${XDG_CONFIG_HOME:-$HOME/.config}/oculus/no-dev-shell" ] && return 0

if command -v zoxide >/dev/null 2>&1; then
    if [ -n "${BASH_VERSION:-}" ]; then eval "$(zoxide init bash)"; else eval "$(zoxide init zsh)"; fi
fi
if command -v direnv >/dev/null 2>&1; then
    if [ -n "${BASH_VERSION:-}" ]; then eval "$(direnv hook bash)"; else eval "$(direnv hook zsh)"; fi
fi
if command -v fzf >/dev/null 2>&1; then
    if [ -n "${BASH_VERSION:-}" ]; then eval "$(fzf --bash 2>/dev/null)"; else eval "$(fzf --zsh 2>/dev/null)"; fi
fi
command -v eza >/dev/null 2>&1 && alias ll='eza -l --group-directories-first --git'
