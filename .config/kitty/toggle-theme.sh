#!/usr/bin/env bash
# Toggle kitty and all running nvim instances between the Everforest dark and light themes.
# Bound to a key in kitty.conf; can also be run directly from a shell inside kitty.
set -euo pipefail

kitty_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
current="$kitty_dir/current-theme.conf"

if grep -qi '^## name: .*light' "$current" 2>/dev/null; then
	mode=dark
else
	mode=light
fi

cp "$kitty_dir/themes/everforest-$mode.conf" "$current"
# Colours only: load-config would also reapply font_size and undo any runtime zoom.
kitten @ set-colors --all --configured "$current"
opacity="$(awk '$1 == "background_opacity" {print $2}' "$current")"
kitten @ set-background-opacity --all "${opacity:-1.0}"

for sock in "${XDG_RUNTIME_DIR:-/tmp}"/nvim.*.0; do
	[ -S "$sock" ] || continue
	nvim --server "$sock" --remote-expr "execute('set background=$mode')" >/dev/null 2>&1 || true
done
