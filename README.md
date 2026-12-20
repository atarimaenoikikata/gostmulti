# gostmulti

`gostmulti` generates a [GOST](https://gost.run/) v3 configuration from a small
YAML file. It exposes one HTTP + SOCKS proxy endpoint and routes each connection
to one of several upstream proxies based on the requested domain name.

The repository also contains a `Dockerfile` that takes the GOST binary from the
official `gogost/gost` image and packages it together with the Ruby generator
and an [s6-overlay](https://github.com/just-containers/s6-overlay) supervisor.
The generator itself uses only the Ruby standard library.

## How it works

The generated configuration has one GOST service, one chain, and one hop:

- Every upstream proxy is a node in that hop.
- Each node has a `HostRegexp` matcher that matches the domains assigned to it.
- Nodes are grouped by upstream, rule kind (`domain` or `host`), and label count,
  so thousands of rules usually become only a few dozen nodes.
- A single catch-all node handles domains that match no rule. The input must
  explicitly choose an upstream, `direct`, or `reject` as `default`.

GOST picks the matching node with the highest priority:

| Rule | Matches | Priority |
| --- | --- | --- |
| `hosts` | exact hostname only | `2 * labels + 1` |
| `domains` | domain itself and all subdomains, any depth | `2 * labels` |
| `default` | everything else | no matcher, priority `0` |

This gives "most specific rule wins" semantics: an exact host beats a domain
rule, and a longer domain suffix beats a shorter one. Equal-specificity
conflicts between different targets are rejected by the generator.

## Build

```sh
docker build -t gostmulti:local .
```

If the Docker daemon is remote or reached through a forwarded socket and BuildKit
fails with a cgroup/permission error, retry with the legacy builder:
`DOCKER_BUILDKIT=0 docker build -t gostmulti:local .`

The image contains:

- `/usr/local/bin/gost` — GOST `3.3.3` from `gogost/gost` (override with `--build-arg GOST_VERSION=...`)
- `/usr/local/bin/gostmulti` — the generator
- s6-overlay (`v3.2.3.2`, override with `--build-arg S6_OVERLAY_VERSION=...`) and
  the container entrypoint, initial generator service, and reload controller

The `gost` and `gostmulti` commands can be run directly from the same image.
Passing a command as arguments bypasses the supervisor:

```sh
docker run --rm gostmulti:local gost -V
docker run --rm gostmulti:local gostmulti --help
```

## Usage

Create a routes file, for example `examples/routes.yml`:

```yaml
version: 1

listen:
  mode: auto
  address: "0.0.0.0:8080"
  auth:
    username: proxyuser
    password: ${PROXY_PASSWORD}

upstreams:
  moscow:
    type: socks5
    address: moscow-proxy.example:1080
  netherlands:
    type: socks5
    address: netherlands-proxy.example:1080
  fallback:
    type: http
    address: fallback-proxy.example:3128

routes:
  moscow:
    domains:
      - example.com
    hosts:
      - api.example.com
  netherlands:
    domains:
      - example.org

default: fallback
```

Generate a GOST configuration:

```sh
docker run --rm -v "$PWD":/work -w /work gostmulti:local \
  gostmulti generate examples/routes.yml -o gost.generated.yaml
```

Validate without writing a file:

```sh
docker run --rm -v "$PWD":/work -w /work gostmulti:local \
  gostmulti generate examples/routes.yml --check
```

Run GOST with the generated file:

```sh
docker run --rm -v "$PWD":/work -w /work -p 8080:8080 gostmulti:local \
  gost -C /work/gost.generated.yaml
```

The generated file is written with mode `0600` because it can contain upstream
credentials. `${VAR}` references in the input YAML are expanded from the
environment of the generator container; pass secrets with `-e`.

If Docker is reached through a forwarded or remote socket, bind-mount paths are
resolved on the daemon host rather than inside this container. In that case use
the repository's host path for `-v`, or avoid bind mounts for generation by
piping the input and capturing stdout:

```sh
docker run --rm -i \
  -e PROXY_PASSWORD -e US_A_USER -e US_A_PASSWORD \
  gostmulti:local gostmulti generate /dev/stdin < examples/routes.yml > gost.generated.yaml
```

## Check routing

Use `route` to see which target a hostname would use without making a network
request or changing any files:

```sh
gostmulti route routes.yml api.example.com
# api.example.com -> moscow (host api.example.com, priority 7)

gostmulti route routes.yml www.example.com
# www.example.com -> moscow (domain example.com, priority 4)

gostmulti route routes.yml unknown.example
# unknown.example -> fallback (default, priority 0)
```

The lookup uses the same normalization and precedence as the generated GOST
configuration: exact `hosts` beat `domains`, a longer domain suffix beats a
shorter one, and unmatched names use `default`. Hostnames are matched
case-insensitively with an optional trailing dot. IP literals use `default`
because route rules match hostnames only; invalid hostnames are reported as
errors.

The command only reads the routes file and environment; it does not contact any
upstream or listener.

## Supervised container

With no command arguments, the image starts an s6-overlay supervised stack:

1. An s6 one-shot service runs `gostmulti generate` and writes the active config
   to `/run/gostmulti/gost.yaml` (mode `0600`).
2. s6 starts GOST with that config and restarts GOST if it exits.
3. A small reload controller waits for `SIGUSR1`.

Mount the routes file at `/etc/gostmulti/routes.yml` and pass the environment
variables referenced by it:

```sh
docker run -d --name gostmulti \
  --env-file .env \
  -v "$PWD/routes.yml:/etc/gostmulti/routes.yml:ro" \
  -p 8080:8080 \
  gostmulti:local
```

The routes file and environment are only read by the generator; the generated
config is runtime state inside the container and does not need a volume.

After editing `routes.yml`, ask the container to regenerate and reload:

```sh
docker kill -s USR1 gostmulti
docker logs -f gostmulti
```

Use `SIGUSR1`, not `SIGHUP`: s6-overlay is PID 1 and forwards `SIGUSR1` to the
reload controller. On `SIGUSR1`, the reload controller runs the generator again,
atomically replaces
`/run/gostmulti/gost.yaml`, and sends `SIGHUP` to GOST. If the edited routes file
is invalid, the generator error is logged, the previous config stays in place,
and GOST continues serving the old routes. Changes to environment variables in
`.env` require recreating the container; `SIGUSR1` only regenerates from the
container's existing environment.

To check routing against the mounted file without sending a request or reloading:

```sh
docker exec gostmulti \
  gostmulti route /etc/gostmulti/routes.yml api.example.com
```

`SIGTERM` and `SIGINT` trigger an orderly s6 shutdown, which stops GOST
gracefully.

## Docker Compose

Save the routes YAML above as `routes.yml` next to this `compose.yaml`:

```yaml
services:
  gostmulti:
    build: .
    image: gostmulti:local
    env_file:
      - .env
    volumes:
      - ./routes.yml:/etc/gostmulti/routes.yml:ro
    ports:
      - "8080:8080"
    restart: unless-stopped
```

Put the secrets referenced by `routes.yml` in `.env` (Compose reads it for
interpolation, and `env_file` passes the values to the generator):

```dotenv
PROXY_PASSWORD=proxy-password
```

Start the container:

```sh
docker compose up --build -d
docker compose logs -f gostmulti
```

After changing `routes.yml`, regenerate the config and reload GOST in the same
container:

```sh
docker compose kill -s USR1 gostmulti
docker compose logs -f gostmulti
```

To check where a hostname would go before reloading, without touching the
running proxy:

```sh
docker compose run --rm gostmulti \
  gostmulti route /etc/gostmulti/routes.yml api.example.com
```

Or query from the running container:

```sh
docker compose exec gostmulti \
  gostmulti route /etc/gostmulti/routes.yml api.example.com
```

If the new routes are invalid, the old config remains active. Restarting or
recreating the container re-runs the generator from scratch. After changing
`.env`, run `docker compose up -d` to recreate the container with the new
environment.

Test both proxy protocols through the published port:

```sh
curl --proxy http://proxyuser:proxy-password@127.0.0.1:8080 https://example.com/
curl --proxy socks5h://proxyuser:proxy-password@127.0.0.1:8080 https://example.com/
```

Adjust `ports` to match `listen`; in `split` mode publish both the HTTP and SOCKS
ports. The BuildKit note above also applies to Compose: if `docker compose up
--build` hits the cgroup/permission error, build the image first with
`DOCKER_BUILDKIT=0 docker build -t gostmulti:local .` and then run
`docker compose up -d` without `--build`.

## Input reference

Top-level keys:

| Key | Required | Description |
| --- | --- | --- |
| `version` | yes | Must be `1`. |
| `listen` | no | Inbound listener settings. |
| `upstreams` | yes | Map of upstream name to proxy definition. May be empty. |
| `routes` | no | Map of target name to `domains` / `hosts` lists. |
| `default` | yes | Target used when no rule matches: an upstream, `direct`, or `reject`. |

### `listen`

```yaml
listen:
  mode: auto              # auto (default) or split
  address: "0.0.0.0:8080" # auto mode
  # http_address: "0.0.0.0:8080"  # split mode
  # socks_address: "0.0.0.0:1080" # split mode
  auth:
    username: user
    password: pass
```

- `auto` serves HTTP, SOCKS4, and SOCKS5 on one port using GOST's `auto` handler.
- `split` creates a separate HTTP service and SOCKS5 service on two ports.
- `auth` is optional. If set, both username and password are required.

### `upstreams`

```yaml
upstreams:
  name:
    type: socks5        # socks5 (aliases: socks, socks5h), socks4, http, https
    address: host:port
    username: user      # optional; password must also be present
    password: pass
    server_name: host   # optional, https only
```

`https` uses an HTTP connector with a TLS dialer. Upstream credentials are passed
to GOST's connector authentication.

### `routes`

```yaml
routes:
  upstream-name:
    domains:
      - example.com       # example.com and *.example.com
    hosts:
      - api.example.com   # exactly api.example.com
  reject:
    domains:
      - ads.example.net
```

Targets must be defined upstreams, or the reserved targets `direct` and
`reject`. Hostnames are normalized to lowercase with any trailing dot removed.
Only ASCII hostnames are accepted; use punycode (`xn--...`) for IDNs. Wildcards,
ports, IP addresses, and leading dots are rejected.

## Client requirements

Routing uses the hostname the client asks the proxy to connect to:

- SOCKS5 clients must send the hostname rather than resolving it locally
  (for example `curl --socks5-hostname` or a browser configured to proxy DNS).
- HTTP clients must use a hostname in the request URL or `CONNECT` target.
- Requests whose target is an IP address cannot match domain rules and go to
  `default`.

GOST falls back to a direct connection when no chain node is selected, so the
generator always emits the catch-all `default` node. With `default: reject`,
unmatched traffic fails instead of going direct.

## Limitations

- TCP proxy traffic is the supported use case. SOCKS5 UDP is not enabled by the
  generated configuration.
- Each route targets one upstream. Per-domain load balancing or failover across
  multiple upstreams is not implemented.
- Each upstream is a single proxy hop; multi-hop upstream chains are not
  implemented.
- Rules match hostnames only, not ports.

## Tests

Run the test suite with the Docker image (no Ruby installation is needed on the
host):

```sh
IMAGE=gostmulti:local sh script/test
```

Integration tests use the `gost` binary from the image and local fake upstream
proxies; they do not contact external servers.

Run the container lifecycle tests (startup, `SIGUSR1` reload, invalid reload,
gost supervision, and graceful shutdown) with:

```sh
IMAGE=gostmulti:local sh script/test-container
```
