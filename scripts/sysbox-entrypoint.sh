#!/bin/sh
# Start the inner Docker daemon when the container may run one, then run the MCP server.
# Under `--cap-drop ALL` (the default runtime) the daemon cannot work, so it is skipped
# and the server starts exactly as it does in the base image.
# SANDBOX_DOCKERD=off disables the daemon even where it could run.
set -eu

caps=$(sed -n 's/^CapEff:[[:space:]]*//p' /proc/self/status)
if [ "${SANDBOX_DOCKERD:-auto}" != off ] && command -v dockerd >/dev/null 2>&1 &&
   [ -n "$caps" ] && [ "$caps" != 0000000000000000 ]; then
  if ! pgrep -x dockerd >/dev/null 2>&1; then
    # Leftovers from an unclean stop would make dockerd refuse to start.
    rm -f /var/run/docker.sock /var/run/docker.pid
    mkdir -p /var/log
    setsid dockerd >>/var/log/dockerd.log 2>&1 < /dev/null &
  fi
fi

exec /usr/local/bin/sandbox-mcp "$@"
