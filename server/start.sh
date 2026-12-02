#!/usr/bin/env bash
# PiBuddy server launcher. Token is stable across restarts; override with PIBUDDY_TOKEN.
cd "$(dirname "$0")"
export PIBUDDY_TOKEN="${PIBUDDY_TOKEN:-pibuddy-7f3a9c2e1d}"
export PIBUDDY_PORT="${PIBUDDY_PORT:-8788}"
exec node index.mjs
