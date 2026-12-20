# AGENTS.md

## Commands

- No host Ruby/Go/gost is assumed. Build and test through Docker.
- Build the image after changing `lib/`, `bin/`, `container/`, or `Dockerfile`; test scripts use the prebuilt image and do not rebuild it:
  `DOCKER_BUILDKIT=0 docker build -t gostmulti:local .`
  (Use the legacy builder when BuildKit fails with cgroup/permission errors, common with forwarded/remote Docker sockets.)
- Unit, CLI, and real-GOST integration tests: `sh script/test`
- Container startup/reload/supervision tests: `sh script/test-container`
- Image tag is `gostmulti:local`; scripts default to it via `IMAGE=...`.

## Environment gotchas

- Do not use host bind mounts (`docker run -v "$PWD":...`) for tests or ad-hoc checks when Docker is reached through a forwarded/remote socket: the daemon resolves paths on its own host. Use `docker cp`, stdin (`/dev/stdin`), or the existing scripts, which already avoid bind mounts.
- Tests must not contact external servers. If manually checking real upstreams, use HEAD requests only and do not spam them.
- Never commit `gost-docs/`, `_servers.txt`, `.env`, generated YAML, or real proxy hostnames. They are ignored locally; keep real hostnames out of README/examples.

## Runtime architecture

- `bin/gostmulti` is the CLI entrypoint; `lib/gostmulti/` is stdlib-only Ruby (no gems).
- The container uses s6-overlay as PID 1. `container/rootfs/etc/s6-overlay/s6-rc.d/init-config` runs the generator once into `/run/gostmulti/gost.yaml`; the `gost` longrun service depends on it and is restarted by s6.
- `container/entrypoint.sh` runs any explicit command as-is; with no arguments it execs `/init /usr/local/bin/gostmulti-reload-controller`.
- Reload signal is **SIGUSR1**, not SIGHUP. s6-overlay diverts USR1 to the reload controller (`S6_CMD_RECEIVE_SIGNALS=1`), which regenerates the config atomically and sends SIGHUP to GOST via `s6-svc -h /run/service/gost`. Invalid routes must leave the previous config active.
- The Dockerfile patches s6-overlay's `CMDSIG` helper to remove `--` from `kill`; busybox sh rejects it with `invalid number '--'`. Keep that patch.
- `GOSTMULTI_ROUTES`, `GOSTMULTI_CONFIG`, and related env vars are read by both the init and reload paths; keep their defaults aligned.

## Routing invariants

- GOST's matcher DSL parses `HostRegexp("...")` as a quoted string: regex backslashes must be doubled in the generated rule. `RouteTable#escape_for_dsl` handles this; integration tests catch regressions.
- Precedence is exact `hosts` = `2 * labels + 1`, `domains` = `2 * labels`, catch-all `default` = priority 0. Always emit one catch-all default node.
- `RouteLookup` (`gostmulti route`) must mirror `RouteTable` precedence and hostname normalization. Update both together when routing rules change.

## Tests and docs

- `test/` is minitest; `test/integration_test.rb` spawns real `gost` with local fake upstreams. No external network.
- `script/test-container` also validates the README Compose snippet with `docker compose config`.
- Keep README, `examples/routes.yml`, and CLI help in sync with behavior changes. Use placeholder hostnames in examples.
