# Sandbox MCP Bridge

**Connect an MCP client to a dedicated Linux workspace over Streamable HTTP.** Sandbox MCP Bridge exposes commands, files, processes, packages, artifacts, and resource information inside that workspace. The bundled Docker image makes getting started easy; Docker or the surrounding VM provides the isolation.

[![CI](https://github.com/newnol/sandbox-mcp-bridge/actions/workflows/ci.yml/badge.svg)](https://github.com/newnol/sandbox-mcp-bridge/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> **Trust boundary:** Anyone with the bearer token can execute commands and read or change data inside the container. Use a dedicated sandbox without sensitive host mounts, credentials, or the Docker socket. The service is intended for trusted operators and clients, not as a hardened multi-tenant execution platform.

## What it does

- Provides 18 MCP tools to run commands, manage files and processes, install packages, transfer artifacts and inspect resources.
- Supports persistent shell state during a running server via `session_id`, plus background jobs and managed processes.
- Uses a bearer token for `/mcp`, keeps an audit trail, and starts with resource limits and Linux capabilities dropped in the supplied installer.
- Persists `/workspace`, `/artifacts` and `/data` as Docker volumes. Shell sessions, process state, and packages installed outside those volumes do not survive container replacement.

The project supplies an MCP server **inside its own Linux container**. It does not create or manage Docker Desktop Sandboxes, connect automatically to an existing host, or provide a cloud control plane.

## Quick start

The GitHub repository is now `newnol/sandbox-mcp-bridge`. Existing deployments keep the same `ghcr.io/newnol/sandbox-mcp` image name, `sandbox-mcp` container name, token path, and named volumes. Use the updated script URLs below for new downloads.

Requirements: Docker with a running daemon, `curl`, Bash, and access to GHCR. Linux, macOS, and WSL are the intended shell environments. Review downloaded scripts before executing them; the URLs below track the mutable `main` branch.

**1. Run the published image** (no source checkout):

```bash
curl -fsSL https://raw.githubusercontent.com/newnol/sandbox-mcp-bridge/main/install.sh -o sandbox-mcp-install.sh && bash sandbox-mcp-install.sh
```

**2. Build the image from source** (also requires Git):

```bash
curl -fsSL https://raw.githubusercontent.com/newnol/sandbox-mcp-bridge/main/install-source.sh -o sandbox-mcp-source.sh && bash sandbox-mcp-source.sh
```

Choose one. Both start a container named `sandbox-mcp`, bind it to `127.0.0.1:8080`, generate a token once under `~/.sandbox-mcp/token` with restrictive permissions, and create named Docker volumes. They refuse to replace an existing container. To change the host port, set `SANDBOX_PORT=8081` before invoking Bash. `SANDBOX_BIND_HOST`, `SANDBOX_CONTAINER_NAME`, `SANDBOX_STATE_DIR` and `SANDBOX_IMAGE` are optional overrides; volume names remain shared, so separate instances need separate volume configuration.

```bash
cat ~/.sandbox-mcp/token                # keep this secret
curl -fsS http://127.0.0.1:8080/healthz
docker logs -f sandbox-mcp
docker stop sandbox-mcp                 # start again: docker start sandbox-mcp
```

To reinstall, explicitly remove the stopped container with `docker rm sandbox-mcp` and rerun the installer. Named volumes and the token file are retained. Removing volumes deletes their data. Installed system packages outside the volumes disappear when the container is removed.

### Docker Sandbox Cloud

When running the installer inside a cloud sandbox with HTTPS port forwarding, opt in to publishing on all IPv4 interfaces:

```bash
curl -fsSL https://raw.githubusercontent.com/newnol/sandbox-mcp-bridge/main/install.sh -o sandbox-mcp-install.sh
SANDBOX_BIND_HOST=0.0.0.0 bash sandbox-mcp-install.sh
docker port sandbox-mcp
```

Configure port 8080 in the cloud provider's ingress and use its HTTPS URL with the `/mcp` path and bearer token. Check `/healthz` on that URL first. Port publishing alone does not configure cloud ingress. Keep the token secret; anyone holding it can execute commands in the container. Do not expose plaintext HTTP publicly.

For an existing installation, stop and remove the container before reinstalling; named volumes and the token persist, but the writable container layer does not.

## Connect an MCP client

Configure a client supporting **Streamable HTTP** and static headers:

- URL: `http://127.0.0.1:8080/mcp`
- Header: `Authorization: Bearer <token from ~/.sandbox-mcp/token>`

For a client running on another machine, `127.0.0.1` refers to that machine, not the sandbox host. Use an authenticated private tunnel or a correctly configured HTTPS reverse proxy; the installer defaults to loopback. Never expose plaintext HTTP publicly. Client syntax and header support vary by version; consult the client documentation.

Example of a generic MCP configuration, if your client supports this schema:

```json
{
  "mcpServers": {
    "sandbox": {
      "type": "streamable-http",
      "url": "http://127.0.0.1:8080/mcp",
      "headers": { "Authorization": "Bearer REPLACE_WITH_TOKEN" }
    }
  }
}
```

Configuration files containing the token are secrets. Use the actual token, not the placeholder.

## Tool overview

| Area | Tools |
| --- | --- |
| Command | `execute_command`, `get_command_output`, `cancel_command` |
| Files | `read_file`, `write_file`, `list_directory`, `search_files` |
| Processes | `start_process`, `list_processes`, `stop_process` |
| Packages | `install_package`, `list_packages` |
| Artifacts | `upload_artifact`, `download_artifact`, `list_artifacts` |
| System | `get_system_info`, `get_resource_usage`, `get_sandbox_status` |

Use `session_id` with `execute_command` to reuse a shell; use `background: true` for a job and poll its `job_id` with `get_command_output` as `task_id`. The MCP transport is stateless; shell sessions are application state and are lost on server restart. Tool schemas are discoverable through `tools/list`.

See [usage and troubleshooting](docs/usage.md), [Docker inside the sandbox with Sysbox](docs/sysbox.md), [security](docs/security.md), and [contributing](CONTRIBUTING.md).

## Configuration

These are **server environment variables**. For the one-command installer, only `SANDBOX_PORT`, `SANDBOX_BIND_HOST`, `SANDBOX_CONTAINER_NAME`, `SANDBOX_STATE_DIR`, and `SANDBOX_IMAGE` are forwarded as installer settings; configure other server variables in a custom Docker deployment or Compose file.

| Variable | Default | Purpose |
| --- | --- | --- |
| `SANDBOX_TOKEN` | required | Bearer token for `/mcp` |
| `SANDBOX_ADDR` | `:8080` | Listen address inside container |
| `SANDBOX_WORKSPACE_DIR` | `/workspace` | Command working directory |
| `SANDBOX_ARTIFACTS_DIR` | `/artifacts` | Artifact directory |
| `SANDBOX_DATA_DIR` | `/data` | Logs directory |
| `SANDBOX_DEFAULT_TIMEOUT` | `2m` | Default command timeout |
| `SANDBOX_MAX_TIMEOUT` | `15m` | Maximum requested timeout |
| `SANDBOX_MAX_OUTPUT_BYTES` | `262144` | Output limit |
| `SANDBOX_MAX_SESSION_BUFFER_BYTES` | `2097152` | Session buffer limit |
| `SANDBOX_MAX_ARTIFACT_BYTES` | `52428800` | Artifact size limit |
| `SANDBOX_SESSION_IDLE_TTL` | `30m` | Idle session expiry |
| `SANDBOX_BLOCKED_COMMANDS` | built-in patterns | Comma-separated regex command denylist |
| `SANDBOX_DISABLE_AUTH` | false | Disable authentication for testing only |

The denylist is not a security boundary. `/healthz` is unauthenticated. See [security](docs/security.md) for the deployment model and logging considerations.

## Development

```bash
git clone https://github.com/newnol/sandbox-mcp-bridge.git
cd sandbox-mcp
go test ./...
go vet ./...
docker compose up -d --build
```

Compose reads `SANDBOX_TOKEN` from the environment or `.env`. Compose defaults to `127.0.0.1:8080`. Set `SANDBOX_PORT` to change the host port; opt in to `SANDBOX_BIND_HOST=0.0.0.0` only behind restricted HTTPS ingress. The installer checks the new container and its published loopback port; run it on the Docker host or a local Docker Desktop context. Custom images must include curl and serve the same health response. The source installer builds in a temporary checkout, while volumes and token persist independently.

## Project status

Single-container execution is implemented; multi-provider management is a future idea, not a current feature. Contributions and bug reports are welcome. MIT licensed; see [LICENSE](LICENSE).
