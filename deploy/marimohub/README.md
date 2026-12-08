# marimohub prod stack

Portainer-deployable definition for the shared notebook server migration from
the single-instance marimo app (repo root) to
[marimohub](https://github.com/marimo-team/marimohub). One hub instance serving
`https://marimo.trashcollector.dev` with:

- **Storage:** `fs` backend — notebooks live as plain files under the host
  storage root. The hub is the source of truth for notebooks (repo `notebooks/`
  retires at cutover), so **this directory is the only copy** — back it up.
- **Compute:** `docker` backend — one sandbox container per notebook kernel,
  created on the host daemon from the sandbox image in `sandbox/` (PR #16).
- **Kernel exposure:** `proxy` — kernels are reached through the hub
  (`/proxy/<token>/…`), no wildcard DNS. This runs untrusted notebook code
  same-origin with the app (XSS-capable): **trusted internal team only.**
- **Auth:** native OIDC against Authentik. The old Traefik `authentik@docker`
  forward-auth middleware is deliberately NOT used — the hub owns login.

## Files

| File | Purpose |
| --- | --- |
| `docker-compose.yml` | The Portainer stack. Host networking (required by the docker compute backend — see the networking note inside the file). |
| `Dockerfile` | Derived hub image: published `ghcr.io/marimo-team/marimohub` + static `docker` CLI (the published image doesn't ship one and the compute backend shells out to it). |
| `.env_template` | Copy to `.env` (never committed) or paste into the Portainer stack env; fill in the OIDC/storage/image values. |

## Prerequisites

Before deploying, all of this must exist:

1. **Images the droplet can run.**
   - *Derived hub image* (`ghcr.io/fineyoungcannibals/dev-marimo-hub:<ver>`):
     either let Portainer build it from this repo (stack path `deploy/marimohub`,
     the compose `build:` section does it), or build/push it from anywhere with
     Docker and pull it on the droplet:
     ```sh
     docker build -t ghcr.io/fineyoungcannibals/dev-marimo-hub:0.7.4 deploy/marimohub/
     docker push ghcr.io/fineyoungcannibals/dev-marimo-hub:0.7.4
     ```
   - *Sandbox image* (kernel containers): built from `sandbox/` in this repo
     (branch/PR #16 — not yet merged to `develop`), tag convention per
     `sandbox/README.md`. Build + push it somewhere the droplet can pull, and
     set `MARIMOHUB_COMPUTE_IMAGE` accordingly.
2. **Authentik OIDC client.** Register an OAuth2/OpenID Connect provider for the
   hub with:
   - Redirect URI **exactly** `https://marimo.trashcollector.dev/api/auth/callback`
     (any mismatch → `redirect_uri_mismatch` at sign-in).
   - Confidential client; copy the client ID + secret into the stack env.
   - The issuer is Authentik's per-application OIDC URL
     (`https://<authentik-host>/application/o/<app-slug>/`).
   - Users' emails must be verified and within
     `MARIMOHUB_AUTH_ALLOWED_EMAIL_DOMAINS`. If sign-in fails on the
     `email_verified` claim (Authentik doesn't always send it), set
     `MARIMOHUB_AUTH_OIDC_EMAIL_VERIFICATION=trusted-issuer` in the stack env.
3. **Session secret:** generate with `openssl rand -base64 32` into
   `MARIMOHUB_AUTH_SESSION_SECRET`.
4. **Storage root:** `/opt/docker/marimohub/storage` on the droplet (created on
   first boot if missing). It must stay on a single filesystem and must be
   backed up — see the cutover notes.
5. **Firewall:** the hub binds `:3000` on the host's interfaces
   (`network_mode: host`). Only 80/443 should be reachable from outside; if
   Traefik itself runs on the host (not in a container), you can additionally
   set `MARIMOHUB_BIND_HOST=127.0.0.1` in the stack env to keep `:3000` off the
   external interfaces entirely.

### Traefik networking caveat

Traefik's docker provider resolves host-networked containers by looking up
`host.docker.internal` on the Traefik container, falling back to `127.0.0.1` if
that lookup fails — and the fallback only works if Traefik **itself** runs on
the host network. If your Traefik is a bridge-networked container without a
`host.docker.internal` mapping (which the old marimo stack's bridge + `dev_lab`
setup suggests is possible), Traefik **cannot** reach the hub at `:3000` and the
cutover fails at the routing step (502/404 on `marimo.trashcollector.dev`).

**Check before cutting over** (once the hub is deployed, before pointing the
team at the hostname): from the Traefik container or the host,

```sh
curl -f http://<droplet-address>:3000/api/health
```

must respond. If it doesn't, apply one of:

- add `extra_hosts: ["host.docker.internal:host-gateway"]` to the Traefik
  container/stack;
- run Traefik on host networking; or
- add a Traefik file-provider static route for this service pointing at
  `<droplet-address>:3000`.

This stack works with any of the three — which applies depends on how your
Traefik is actually deployed, which is not defined in this repo.

## Deploy with Portainer

1. Stacks → Add stack → from this repository, path `deploy/marimohub`.
2. Fill the environment from `.env_template` (or place a filled `.env` at
   `/opt/docker/marimohub/.env`).
3. Deploy. First boot pulls the sandbox image and runs a compute `preflight_check`.

## Validation checklist

Adapted from marimohub's single-instance deploy doc:

1. **Traefik → hub reachability** (see the "Traefik networking caveat" above):
   `curl -f http://<droplet-address>:3000/api/health` from the Traefik
   container or host. If this fails, fix routing before going further.
2. `curl -f https://marimo.trashcollector.dev/api/health` returns OK (and the
   container healthcheck goes green).
3. Startup logs (`docker logs <hub container>`): the `compute` `preflight_check`
   is NOT a failure (a missing docker CLI or unmounted socket prints one with
   the fix). A **non-fatal** warning that `fs` storage enforces conditional
   writes within one process is expected — it's the single-replica reminder.
4. Sign in through Authentik.
5. Create a project + notebook, start a kernel — a sandbox container appears in
   `docker ps`, published on `127.0.0.1:<port>` only.
6. `find /opt/docker/marimohub/storage -type f` shows `_system/…` and
   `projects/…` files.
7. Restart the hub container; the notebook survives.

## Cutover procedure

The existing `marimo.trashcollector.dev` CNAME is reused — this is a single
Portainer stack swap on the same hostname. There is no parallel run.

1. **Back up first.** Snapshot/copy the old stack's bind-mounted notebooks path
   (`/opt/docker/marimo/dev_notebooks` on the droplet). Nothing backs it up
   today; after cutover the new storage root takes over as the only copy.
2. Inventory the prod notebooks folder for data files / utils imports
   (local trial showed `notebooks/utils/` empty, but prod differs).
3. In Portainer, **stop the old marimo stack** (don't delete yet — keep it as a
   rollback).
4. **Deploy this stack** on the same hostname.
5. Run the validation checklist above.
6. **Import the notebooks** into the hub (UI import flow), open each one, and
   run it once.
7. Only after the team confirms their notebooks work: consider the old stack
   retired. Keep its data directory around until then; deleting the old stack
   is a separate, deliberate step.

Rollback before step 6: redeploy the old stack (same hostname) — the hub holds
no user data yet, so nothing is lost.

## Upgrades

Bump the base tag in `Dockerfile` (and the `image:` tag in the compose file to
match), rebuild/pull, and `docker compose up -d` (or redeploy the Portainer
stack). Single replica = a few seconds of downtime; data on the storage root is
untouched. To change kernel dependencies, update `sandbox/Dockerfile`, rebuild
the sandbox image under a version-matching tag, and update
`MARIMOHUB_COMPUTE_IMAGE`.

## Notes / cautions

- **Docker socket is root-equivalent.** Only the hub container mounts it; don't
  schedule unrelated workloads on this machine casually.
- **Capacity is one machine.** Kernels share the droplet's CPU/RAM and the
  docker backend has no admission control. Tune
  `MARIMOHUB_MAX_SESSIONS_PER_USER` / `MARIMOHUB_SESSION_IDLE_TIMEOUT_SECONDS`
  before inviting heavy use.
- **One replica only.** Never run a second hub (or compose stack) against the
  same storage root.
- If a second marimohub hub ever shares this Docker daemon, set distinct
  `MARIMOHUB_COMPUTE_DOCKER_OWNER_TAG` values on every hub — not needed today.