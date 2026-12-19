#!/bin/sh
# Run an explicit command as-is; with no arguments, start the supervised
# container stack via s6-overlay.
set -eu

if [ "$#" -gt 0 ]; then
  exec "$@"
fi

exec /init /usr/local/bin/gostmulti-reload-controller
