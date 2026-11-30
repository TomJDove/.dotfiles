#!/usr/bin/env bash
# Run inside a freshly launched kitty tab: pick a project from ~/repos (or home/tmp) with fzf, title the tab and
# start a shell (with kitty shell integration) in the chosen directory. Cancelling fzf closes the tab.

set -euo pipefail

# Kitty launches this without ~/.bashrc, so pick up Homebrew (newer fzf than /usr/bin/fzf).
if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]]; then
    eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
fi

repos="$HOME/repos"

# Draw fzf as a centred, bordered box so it looks like a popup over the empty tab.
popup=(--height=100% --margin=20%,30% --border=rounded --padding=1,2 --info=inline-right)

choice=$(
    {
        printf '%s\n' home tmp
        find "$repos" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort
    } | fzf "${popup[@]}" --border-label=' new tab ' --prompt='project> '
) || exit 0

case "$choice" in
    home)
        dir="$HOME"
        # No input, so fzf exits non-zero but still prints the typed query.
        title=$(fzf "${popup[@]}" --border-label=' tab title ' --prompt='title> ' --disabled --print-query \
            </dev/null | head -n1) || true
        ;;
    tmp)
        i=1
        while ! mkdir "/tmp/kitty_tmp_$i" 2>/dev/null; do
            i=$((i + 1))
        done
        dir="/tmp/kitty_tmp_$i"
        title="tmp_$i"
        ;;
    *)
        dir="$repos/$choice"
        title="$choice"
        ;;
esac

if [[ -n "${title// /}" ]]; then
    kitten @ set-tab-title "$title"
fi

exec kitten run-shell --shell="${SHELL:-bash}" --cwd="$dir"
