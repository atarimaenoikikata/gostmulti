#!/bin/sh
set -eu

ROUTES="${GOSTMULTI_ROUTES:-/etc/gostmulti/routes.yml}"
CONFIG="${GOSTMULTI_CONFIG:-/run/gostmulti/gost.yaml}"
CONFIG_DIR="$(dirname "$CONFIG")"

umask 077
mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

exec gostmulti generate "$ROUTES" -o "$CONFIG"
