# Oculus Desktop: forward missing developer commands to mise (interactive bash/zsh only).
# `npm`, `python`, `dotnet`, ... are not installed on the immutable host. If the shell finds no such command, run it
# through `mise x <tool>` (installing the tool on first use, honouring the project's mise.toml/.tool-versions/global.json).
# Real installed tools always win: the handler only runs when the command was not found.
# Disable with OCULUS_NO_MISE_FALLBACK=1. The command list is /usr/share/oculus/mise-tools.list.
[ -n "${BASH_VERSION:-}${ZSH_VERSION:-}" ] || return 0
case $- in *i*) ;; *) return 0 ;; esac
command -v mise >/dev/null 2>&1 || return 0

_oculus_mise_tool_for() {
    awk -v c="$1" '$1 !~ /^#/ && $1 == c { print $2; exit }' /usr/share/oculus/mise-tools.list 2>/dev/null
}

_oculus_mise_forward() {
    local cmd=$1 tool spec
    shift
    tool=$(_oculus_mise_tool_for "$cmd")
    if [ -z "$tool" ] || [ -n "${OCULUS_NO_MISE_FALLBACK:-}" ]; then
        printf '%s: command not found\n' "$cmd" >&2
        return 127
    fi
    spec=$tool
    [ -n "$(mise current "$tool" 2>/dev/null)" ] || spec="$tool@latest"
    mise x "$spec" -- "$cmd" "$@"
}

if [ -n "${BASH_VERSION:-}" ]; then
    command_not_found_handle() { _oculus_mise_forward "$@"; }
    eval "$(mise activate bash)"
elif [ -n "${ZSH_VERSION:-}" ]; then
    command_not_found_handler() { _oculus_mise_forward "$@"; }
    eval "$(mise activate zsh)"
fi
