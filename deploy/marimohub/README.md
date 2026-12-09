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
   - Users' emails must be within `MARIMOHUB_AUTH_ALLOWED_EMAIL_DOMAINS`, and
     the hub requires the IdP to assert the email is verified. Authentik
     >=2025.10 sends `email_verified: false` from its default email scope
     mapping, and the hub rejects a present-and-false claim under ANY policy.
     Fix it on the Authentik side: create a custom Scope Mapping named `email`
     returning `{"email": request.user.email, "email_verified": True}`
     (Customization → Property Mappings) and assign it to this provider ONLY.
     `MARIMOHUB_AUTH_OIDC_EMAIL_VERIFICATION=trusted-issuer` (stack env;
     wired through compose) only forgives an ABSENT claim — keep it as a
     safety net.
3. **Session secret:** generate with `openssl rand -base64 32` into
   `MARIMOHUB_AUTH_SESSION_SECRET`.
4. **Storage root:** `/opt/docker/marimohub/storage` on the droplet (created on
   first boot if missing). It must stay on a single filesystem and must be
   backed up — see the cutover notes.
5. **Firewall:** the hub binds `:3000` on the host's interfaces
   (`network_mode: host`); keep the default `0.0.0.0` bind. Only 80/443 should
   be reachable from outside — restrict `:3000` with the droplet's
   firewall/tailnet as appropriate (exposure consideration: `:3000` listens on
   the host's interfaces). Note that `MARIMOHUB_BIND_HOST=127.0.0.1` is **NOT
   usable** in this deployment: the droplet's Traefik is a bridge-attached
   container (confirmed — see the caveat below), so the hub must be reachable
   from that container, and a loopback-only bind is unreachable from it even
   with the `host.docker.internal` fix.

### Traefik networking caveat — fix required (confirmed)

**Confirmed (2026-12-08): the droplet's Traefik runs INSIDE A CONTAINER**
(Portainer-managed, bridge-attached to the `dev_lab` network — the old marimo
stack's `traefik.docker.network=dev_lab` label shows this). So the reachability
problem is expected, not merely possible: Traefik's docker provider resolves
host-networked containers by looking up `host.docker.internal` on the Traefik
container, falling back to `127.0.0.1` if that lookup fails — and the fallback
only works if Traefik **itself** runs on the host network. A bridge-networked
Traefik container without a `host.docker.internal` mapping **cannot** reach the
hub at `:3000`, and the cutover fails at the routing step (502/404 on
`marimo.trashcollector.dev`).

**Recommended fix (primary):** add this to the Traefik container/stack in
Portainer and redeploy Traefik:

```yaml
extra_hosts: ["host.docker.internal:host-gateway"]
```

That maps `host.docker.internal` to the droplet's gateway inside the Traefik
container, so it can reach the host-networked hub on the host address.

Alternatives, if you'd rather not touch the Traefik stack:

- run Traefik on host networking — the `127.0.0.1` fallback then works; or
- add a Traefik file-provider static route for this service pointing at
  `<droplet-address>:3000`.

This stack works with any of the three.

**Check before cutting over** (once the hub is deployed, before pointing the
team at the hostname — this is validation checklist step 1): from the Traefik
container or the host,

```sh
curl -f http://<droplet-address>:3000/api/health
```

must respond. If it doesn't, apply one of the fixes above before going further.

## Deploy with Portainer

1. Stacks → Add stack → from this repository, path `deploy/marimohub`.
2. Fill the environment from `.env_template` (or place a filled `.env` at
   `/opt/docker/marimohub/.env`).
3. Deploy. First boot pulls the sandbox image and runs a compute `preflight_check`.

## Pre-cutover test deploy (parallel run)

Optional: stand this stack up **alongside** the still-running old marimo stack
without touching prod routing. The old stack serves `:2718` and the hub binds
`:3000`, so they coexist on the droplet. Deploy with `TRAEFIK_ENABLE=false` in
the stack env so Traefik ignores this container entirely — no second router for
the same `marimo.trashcollector.dev` Host rule is created while the old stack's
router is live. Fill the stack env from `.env_template` as usual (the compose
fails fast on missing values; dummy OIDC values are fine for a test run).

Use a **throwaway storage root** for the test (e.g.
`MARIMOHUB_STORAGE_ROOT=/opt/docker/marimohub/storage-test`) so the prod
storage directory stays untouched, and tear the test stack down when done. This
doesn't change the cutover plan — cutover is still the single stack swap below.

What CAN be validated in parallel mode:

- hub health on `:3000`: `curl -f http://<droplet-address>:3000/api/health`
  from the host;
- Traefik → hub reachability (the caveat check above) from the Traefik
  container — i.e. whether the `extra_hosts` fix works;
- sandbox image pull and the compute `preflight_check` in the startup logs;
- storage layout: `find /opt/docker/marimohub/storage-test -type f` shows
  `_system/…` and `projects/…` files.

What CANNOT be validated in parallel mode:

- full OIDC sign-in end-to-end. The Authentik redirect URI is
  `https://marimo.trashcollector.dev/api/auth/callback`, which still routes to
  the old stack. That requires the cutover window itself: stop the old stack
  (don't delete — instant rollback), deploy this stack with Traefik enabled,
  and run the full validation checklist; the cutover procedure below covers it.
- kernel container launch. Launching a kernel requires an authenticated
  session, and OIDC sign-in cannot complete while the prod hostname still
  routes to the old stack (previous bullet). Kernel launch is therefore
  validated during the cutover window instead — validation checklist step 5,
  immediately after OIDC login succeeds, with the old stack stopped-but-not-
  deleted for instant rollback.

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
Portainer stack swap on the same hostname. There is no parallel run: the
optional pre-cutover test deploy above is validation-only (`TRAEFIK_ENABLE=false`,
throwaway storage root, serves no team traffic) and does not change this plan.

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