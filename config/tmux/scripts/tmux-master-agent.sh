#!/usr/bin/env bash
# Temporary: windows opened before the rename still call this path in their hooks.
# Delete once every agent window has been reopened.
exec bash "$(dirname "$(readlink -f "$0")")/tmux-middleman.sh" "$@"
