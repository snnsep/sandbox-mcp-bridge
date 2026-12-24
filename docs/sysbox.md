# Docker inside the sandbox (Sysbox)

The default container runs with `--cap-drop ALL`, so an agent can install packages but
cannot run Docker. With the [Sysbox](https://github.com/nestybox/sysbox) runtime the
container gets its own Docker engine: an agent can `docker build` and `docker run`
vulnerable targets, for example to reproduce a CVE, while root in the container stays an
unprivileged user on the host. Do not use `--privileged` or mount the host's
`docker.sock` instead: either gives anyone holding the MCP token root on the host.

## Fresh install

1. Install Sysbox on the Docker host (Ubuntu or Debian; other Debian-based distributions
   such as Kali are not officially supported). Download `sysbox-ce_<version>.linux_<arch>.deb`
   from the [releases page](https://github.com/nestybox/sysbox/releases), then:

   ```bash
   sudo apt install ./sysbox-ce_*.deb
   docker info --format '{{json .Runtimes}}'   # must list sysbox-runc
   ```

2. Build the image and start it:

   ```bash
   docker build -f Dockerfile.sysbox -t sandbox-mcp:sysbox .
   SANDBOX_RUNTIME=sysbox-runc SANDBOX_IMAGE=sandbox-mcp:sysbox SANDBOX_PULL=never \
     SANDBOX_MEMORY=4g SANDBOX_PIDS=4096 bash install.sh
   ```

The entrypoint starts `dockerd` before the MCP server, so Docker is ready after every
restart. Its log is `/var/log/dockerd.log`. Images and containers made inside are kept in
the `<prefix>-docker` volume. Set `SANDBOX_DOCKERD=off` to skip the daemon.

## Installer settings

| Variable | Default | Meaning |
|---|---|---|
| `SANDBOX_RUNTIME` | `runc` | `sysbox-runc` drops `--cap-drop ALL` and adds the Docker volume |
| `SANDBOX_CPUS` | `2` | `--cpus` |
| `SANDBOX_MEMORY` | `2g` | `--memory` |
| `SANDBOX_PIDS` | `256` | `--pids-limit`; Docker inside needs far more, such as 4096 |
| `SANDBOX_VOLUME_PREFIX` | `sandbox` | Volumes are `<prefix>-workspace`, `-artifacts`, `-data` (`-docker` with Sysbox) |
| `SANDBOX_PULL` | `always` | `never` uses a local image such as `sandbox-mcp:sysbox` |

Limits of a running container can also be changed without recreating it:
`docker update --memory 4g --memory-swap 4g --cpus 4 --pids-limit 1024 sandbox-mcp`.

## Moving an existing sandbox

`scripts/migrate-to-sysbox.sh` keeps everything installed in a running sandbox and its
data. Run it on the Docker host from the repository root.

1. **Snapshot first, before installing Sysbox.** Installing Sysbox restarts Docker and
   may ask you to stop or remove running containers; the snapshot keeps every package
   installed in the old container even if it has to be removed.

   ```bash
   bash scripts/migrate-to-sysbox.sh snapshot
   ```

   This commits the old container as `sandbox-mcp:snapshot`, without the token in its
   environment. It still holds whatever the sandbox wrote outside its volumes (shell
   history, tool configs, API keys): keep it local and never push it to a registry.

2. Install Sysbox (step 1 above), then start the old container again if it stopped:
   `docker start sandbox-mcp`.

3. Start the new container beside the old one:

   ```bash
   SANDBOX_MEMORY=4g SANDBOX_CPUS=2 bash scripts/migrate-to-sysbox.sh prepare
   ```

   It checks free disk space, builds `sandbox-mcp:sysbox` from the snapshot, copies the
   three volumes to `sandbox2-*`, and starts `sandbox-mcp-sysbox` on port 8081 with the
   same token. The old container and its volumes are not touched.

4. Point a client at port 8081 and test it.

5. Cut over:

   ```bash
   bash scripts/migrate-to-sysbox.sh cutover
   ```

   It asks for confirmation, stops both containers, copies the latest data from the old
   volumes over the new ones, keeps the old container (stopped) as `sandbox-mcp-old`, and
   starts the Sysbox container as `sandbox-mcp` on the old port. Changes made only in the
   test container are lost, and packages installed in the old container after the
   snapshot are not carried over. It prints the commands to switch back.

Once the new container has proved itself, clean up:

```bash
docker rm sandbox-mcp-old
docker volume rm sandbox-workspace sandbox-artifacts sandbox-data   # deletes the old data
```

Overrides: `OLD_CONTAINER`, `NEW_CONTAINER`, `NEW_PORT`, `NEW_VOLUME_PREFIX`,
`SNAPSHOT_IMAGE`, `SYSBOX_IMAGE`, and `FORCE=1` to skip the disk-space check.
