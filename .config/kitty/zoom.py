#!/usr/bin/env python3
"""
Toggle the stack ("zoom") layout for the current tab, turning off focus mode when un-zooming.

Map it in kitty.conf in place of ``toggle_layout stack``:

    map kitty_mod+z kitten zoom.py

When the tab is zoomed and the window the shortcut is pressed in is also in focus mode (see focus_mode.py), the
focus mode padding is cleared before the tab returns to its previous layout.
"""

from __future__ import annotations

from collections.abc import Sequence

from kittens.tui.handler import result_handler

ZOOM_LAYOUT = "stack"


def main(args: list[str]) -> None:
    """
    Nothing runs in the kitten's own window; all the work happens in handle_result inside the kitty process.
    """


@result_handler(no_ui=True)
def handle_result(args: Sequence[str], answer: object, target_window_id: int, boss: object) -> None:
    window = boss.window_id_map.get(target_window_id)
    if window is None:
        return
    tab = boss.tab_for_id(window.tab_id)
    if tab is None:
        return

    zoomed = tab.current_layout.name == ZOOM_LAYOUT
    if zoomed and (window.padding.left is not None or window.padding.right is not None):
        # Same reset focus_mode.py does when toggled off: drop the per-window override so configured padding applies.
        window.padding.left = window.padding.right = None

    tab.toggle_layout(ZOOM_LAYOUT)
