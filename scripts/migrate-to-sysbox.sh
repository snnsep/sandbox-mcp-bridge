#!/usr/bin/env bash
# Move a running Sandbox MCP container to the Sysbox runtime, with Docker inside.
# Run on the Docker host, from the repository root. See docs/sysbox.md.
#
#   bash scripts/migrate-to-sysbox.sh snapshot  # image of the old container; before installing Sysbox
#   bash scripts/migrate-to-sysbox.sh prepare   # new container beside the old one
#   bash scripts/migrate-to-sysbox.sh cutover   # new container takes the old one's place
#
# snapshot and prepare never stop, change or remove the old container or its volumes.
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

old=${OLD_CONTAINER:-sandbox-mcp}
new=${NEW_CONTAINER:-sandbox-mcp-sysbox}
new_port=${NEW_PORT:-8081}
prefix=${NEW_VOLUME_PREFIX:-sandbox2}
snapshot=${SNAPSHOT_IMAGE:-sandbox-mcp:snapshot}
image=${SYSBOX_IMAGE:-sandbox-mcp:sysbox}
export SANDBOX_CPUS=${SANDBOX_CPUS:-2} SANDBOX_MEMORY=${SANDBOX_MEMORY:-4g} SANDBOX_PIDS=${SANDBOX_PIDS:-4096}
dirs=(workspace artifacts data)
gb=$((1024 * 1024 * 1024))

[ -f Dockerfile.sysbox ] && [ -f install.sh ] || fail 'Run this from the repository root'
command -v docker >/dev/null || fail 'Docker is required'

need_sysbox() {
  [[ $(docker info --format '{{json .Runtimes}}' 2>/dev/null) == *'"sysbox-runc"'* ]] ||
    fail 'Docker has no sysbox-runc runtime; install Sysbox first (docs/sysbox.md)'
}
exists() { docker inspect "$1" >/dev/null 2>&1; }
have_image() { docker image inspect "$1" >/dev/null 2>&1; }
volume_of() { # container, mount destination -> named volume
  docker inspect -f "{{range .Mounts}}{{if eq .Destination \"$2\"}}{{.Name}}{{end}}{{end}}" "$1"
}
bind_host_of() {
  docker inspect -f '{{range (index .HostConfig.PortBindings "8080/tcp")}}{{.HostIp}}{{end}}' "$1"
}
port_of() {
  docker inspect -f '{{range (index .HostConfig.PortBindings "8080/tcp")}}{{.HostPort}}{{end}}' "$1"
}
free_bytes() {
  echo $(( $(df -Pk "$(docker info --format '{{.DockerRootDir}}')" | awk 'NR==2 {print $4}') * 1024 ))
}
check_space() { # bytes needed, what for
  local avail
  avail=$(free_bytes)
  printf '%s needs about %s GB; %s GB free\n' "$2" "$(($1 / gb + 1))" "$((avail / gb))"
  if ((avail < $1)) && [ "${FORCE:-0}" != 1 ]; then
    fail 'Not enough free space. Free some up, or set FORCE=1 to try anyway.'
  fi
}
# Copy one volume into another with the sysbox image's tools, as root, keeping owners and modes.
copy_volume() {
  docker run --rm --entrypoint sh -v "$1:/from:ro" -v "$2:/to" "$image" \
    -c 'find /to -mindepth 1 -delete && cp -a /from/. /to/'
}
confirm() {
  printf '%s\nType yes to continue: ' "$1"
  read -r answer
  [ "$answer" = yes ] || fail 'Cancelled; nothing was changed'
}

snapshot() {
  exists "$old" || fail "Container '$old' does not exist"
  ! have_image "$snapshot" ||
    fail "Image $snapshot already exists; remove it (docker rmi $snapshot) to take a new one"
  local size
  size=$(docker inspect --size -f '{{.SizeRw}}' "$old")
  check_space $((size + size / 5)) 'The snapshot'
  step "Snapshotting '$old' as $snapshot (it pauses for a moment, then keeps running)"
  # The container's environment holds the MCP token; keep it out of the image.
  # install.sh hands the token to the new container at start, as before.
  docker commit --change 'ENV SANDBOX_TOKEN=' "$old" "$snapshot" >/dev/null
  printf "Saved. What is installed in '%s' is now kept in %s.\n" "$old" "$snapshot"
}

prepare() {
  need_sysbox
  exists "$old" || fail "Container '$old' does not exist"
  ! exists "$new" || fail "Container '$new' already exists; remove it first (docker rm -f $new)"
  for d in "${dirs[@]}" docker; do
    ! docker volume inspect "$prefix-$d" >/dev/null 2>&1 ||
      fail "Volume '$prefix-$d' already exists; pick another NEW_VOLUME_PREFIX or remove it"
  done
  for d in "${dirs[@]}"; do
    [ -n "$(volume_of "$old" "/$d")" ] || fail "'$old' has no named volume at /$d"
  done

  step 'Checking free disk space'
  local base need size d
  base=$(docker inspect -f '{{.Image}}' "$old")
  need=$gb # the Docker packages
  have_image "$snapshot" || need=$((need + $(docker inspect --size -f '{{.SizeRw}}' "$old")))
  for d in "${dirs[@]}"; do
    size=$(docker run --rm --entrypoint du -v "$(volume_of "$old" "/$d"):/v:ro" "$base" -sb /v | cut -f1)
    need=$((need + size))
  done
  check_space $((need + need / 5)) 'The new container'

  if have_image "$snapshot"; then
    printf '\nUsing the existing snapshot %s, taken %s\n' "$snapshot" \
      "$(docker image inspect -f '{{.Created}}' "$snapshot")"
  else
    snapshot
  fi

  step "Building $image (snapshot + Docker engine)"
  docker build -f Dockerfile.sysbox --build-arg BASE_IMAGE="$snapshot" -t "$image" .

  step "Copying volumes to $prefix-*"
  for d in "${dirs[@]}"; do
    docker volume create "$prefix-$d" >/dev/null
    copy_volume "$(volume_of "$old" "/$d")" "$prefix-$d"
    printf '  /%s copied\n' "$d"
  done

  step "Starting '$new' on port $new_port"
  SANDBOX_CONTAINER_NAME=$new SANDBOX_PORT=$new_port SANDBOX_BIND_HOST=$(bind_host_of "$old") \
    SANDBOX_RUNTIME=sysbox-runc SANDBOX_IMAGE=$image SANDBOX_PULL=never SANDBOX_VOLUME_PREFIX=$prefix \
    bash install.sh

  step 'Waiting for Docker inside the new container'
  for ((i = 0; i < 30; i++)); do
    if docker exec "$new" docker info >/dev/null 2>&1; then
      printf "Docker is running inside '%s'. Try: docker exec %s docker run --rm hello-world\n" "$new" "$new"
      printf "'%s' is untouched and still serving its own port.\n" "$old"
      return
    fi
    sleep 2
  done
  fail "The MCP server is up, but Docker inside '$new' did not start; see docker exec $new cat /var/log/dockerd.log"
}

cutover() {
  need_sysbox
  exists "$old" || fail "Container '$old' does not exist"
  exists "$new" || fail "Container '$new' does not exist; run prepare first"
  ! exists "$old-old" || fail "Container '$old-old' already exists from an earlier cutover"
  [ "$(docker inspect -f '{{.HostConfig.Runtime}}' "$old")" != sysbox-runc ] ||
    fail "'$old' already runs on sysbox-runc"
  confirm "This stops '$old' and '$new', copies the latest data from '$old' over the data in
'$new' (whatever was changed only in '$new' is lost), then starts the Sysbox container as
'$old' on the old port. The old container is kept, stopped, as '$old-old'."

  local port bind_host d
  port=$(port_of "$old") bind_host=$(bind_host_of "$old")
  step 'Stopping both containers'
  docker stop "$old" "$new" >/dev/null
  step 'Copying the latest data'
  for d in "${dirs[@]}"; do
    copy_volume "$(volume_of "$old" "/$d")" "$prefix-$d"
    printf '  /%s copied\n' "$d"
  done
  docker rm "$new" >/dev/null
  docker rename "$old" "$old-old"

  step "Starting the Sysbox container as '$old' on port $port"
  SANDBOX_CONTAINER_NAME=$old SANDBOX_PORT=$port SANDBOX_BIND_HOST=$bind_host \
    SANDBOX_RUNTIME=sysbox-runc SANDBOX_IMAGE=$image SANDBOX_PULL=never SANDBOX_VOLUME_PREFIX=$prefix \
    bash install.sh
  printf "\nDone. To go back: docker rm -f %s && docker rename %s-old %s && docker start %s\n" \
    "$old" "$old" "$old" "$old"
}

case "${1:-}" in
  snapshot) snapshot ;;
  prepare) prepare ;;
  cutover) cutover ;;
  *) fail 'Usage: bash scripts/migrate-to-sysbox.sh snapshot|prepare|cutover' ;;
esac
