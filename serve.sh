#!/bin/zsh
# Starts the Snag web app. Pass "lan" to open it from other devices on your Wi-Fi.
cd "$(dirname "$0")"
exec python3 web/server.py "$@"
