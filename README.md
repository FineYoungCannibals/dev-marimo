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

1. **Images blackmesa-services can run.**
   - *Derived hub image* (`ghcr.io/fineyoungcannibals/dev-marimo-hub:<ver>`):
     either let Portainer build it from this repo (stack path is the repo root,
     the compose `build:` section does it), or build/push it from anywhere with
     Docker and pull it on blackmesa-services:
     ```sh
     docker build -t ghcr.io/fineyoungcannibals/dev-marimo-hub:0.7.4 .
     docker push ghcr.io/fineyoungcannibals/dev-marimo-hub:0.7.4
     ```
   - *Sandbox image* (kernel containers): built from `sandbox/` in this repo
     (merged to `develop` via PR #16), tag convention per `sandbox/README.md`.
     Already built and pushed:
     `ghcr.io/fineyoungcannibals/dev-marimo-sandbox:py3.13-marimo0.26.1` —
     set `MARIMOHUB_COMPUTE_IMAGE` accordingly. **The GHCR package must be
     PUBLIC** (or the host must have GHCR credentials): the hub's docker CLI
     has no GHCR credentials (compose mounts only docker.sock) and pulls
     anonymously — a private package 401s on kernel launch. The hub package
     `dev-marimo-hub` stays private (Portainer pulls it on the host, which has
     credentials).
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
4. **Storage root:** `/opt/docker/marimohub/storage` on blackmesa-services (created on
   first boot if missing). It must stay on a single filesystem and must be
   backed up — see the cutover notes.
5. **Firewall:** the hub binds `:3000` on all of blackmesa-services' interfaces
   (`network_mode: host`); keep the default `0.0.0.0` bind. It must be reachable
   from the Traefik container over the `dev_lab` bridge gateway (`172.21.0.1`);
   restrict `:3000` with the tailnet/firewall as appropriate (exposure
   consideration: `:3000` listens on the host's interfaces).
   `MARIMOHUB_BIND_HOST=127.0.0.1` is test-deploy-only hardening — do NOT set it
   at cutover (Traefik could not reach the hub; see "Traefik networking" below).

### Traefik networking — same host, host-mode hub (confirmed)

**Confirmed (2026-12-10): Traefik runs on the SAME host as the hub.** The
Traefik container (`traefik-traefik-1`) sits on the external `dev_lab` network
and discovers services through the local `docker.sock`; every other service is
routed by its `dev_lab` container IP.

The hub is the exception. It must use `network_mode: host` (kernels publish on
the host's `127.0.0.1` and the hub dials them there), and Docker does not allow
a host-mode container to also join `networks: dev_lab`. A host-mode container
has no `dev_lab` IP, so with a plain `loadbalancer.server.port` label Traefik
registers the backend as `http://127.0.0.1:3000` — Traefik's OWN loopback —
and every request 502s.

The fix is in `docker-compose.yml`: the label
`traefik.http.services.marimohubtr.loadbalancer.server.url=http://172.21.0.1:3000`
points Traefik at the `dev_lab` bridge gateway, which is the host as seen from
`dev_lab`; the hub answers there. If `dev_lab` is ever recreated with a
different subnet, update that address.

**Reachability check** (validation checklist step 1): from the host,

```sh
docker exec traefik-traefik-1 wget -qO- http://172.21.0.1:3000/api/health
```

must respond (verified OK 2026-12-10). If it doesn't, the host firewall is
most likely blocking the `dev_lab` bridge → host path on `:3000`; allow
`172.21.0.0/16` to `:3000`.

## Deploy with Portainer

1. Stacks → Add stack → from this repository, path `/` (the compose file is at
   the repo root).
2. Fill the environment from `.env_template` (or place a filled `.env` at
   `/opt/docker/marimohub/.env`).
3. Deploy. First boot pulls the sandbox image and runs a compute `preflight_check`.

## Pre-cutover test deploy (parallel run)

Optional: stand this stack up **alongside** the still-running old marimo stack
without touching prod routing. The old stack serves `:2718` and the hub binds
`:3000`, so they coexist on blackmesa-services. Deploy with `TRAEFIK_ENABLE=false` in
the stack env so Traefik ignores this container entirely — no second router for
the same `marimo.trashcollector.dev` Host rule is created while the old stack's
router is live. Fill the stack env from `.env_template` as usual (the compose
fails fast on missing values; dummy OIDC values are fine for a test run).

Use a **throwaway storage root** for the test (e.g.
`MARIMOHUB_STORAGE_ROOT=/opt/docker/marimohub/storage-test`) so the prod
storage directory stays untouched, and tear the test stack down when done. This
doesn't change the cutover plan — cutover is still the single stack swap below.

What CAN be validated in parallel mode:

- hub health on `:3000`: `curl -f http://<blackmesa-services-address>:3000/api/health`
  from the host;
- network reachability from the Traefik container to the hub —
  `docker exec traefik-traefik-1 wget -qO- http://172.21.0.1:3000/api/health`.
  This creates no router, so it's safe in parallel mode (see "Traefik
  networking" above). (Factual note: the actual test deploy ran with
  `TRAEFIK_ENABLE=false` and was reached via `tailscale serve`, so Traefik
  routing was never exercised there — by design).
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

1. **Traefik → hub reachability** (see "Traefik networking" above): from the
   host, `docker exec traefik-traefik-1 wget -qO- http://172.21.0.1:3000/api/health`.
   If this fails, fix the network path before going further.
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
   (`/opt/docker/marimo/dev_notebooks` on blackmesa-services). Nothing backs it up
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

Images are built by the **"Build and push hub/sandbox images"** workflow
(Actions tab → *Run workflow*, `.github/workflows/build-images.yml`). It is
manual-only. Run it from `main` after the change is merged. Pick `hub` or
`sandbox` (not `both` unless both changed) and fill in only that image's
version field. If the tag already exists in GHCR the workflow pushes
`<version>-1`, `-2`, ... instead, and the run log ends with a
`PUSHED: <image>:<tag>` line. **Use the tag from that line, not the one you
typed.**

The docker compute backend has NO always-pull (that's Kubernetes-only) —
`docker run` pulls only when the image is not already local — so NEVER rebuild
a tag in place. Every change gets a NEW tag; the workflow enforces this.

**Upgrading the hub** (new upstream marimohub version, e.g. 0.7.5):
1. In one PR: change `FROM ghcr.io/marimo-team/marimohub:X.Y.Z` in `Dockerfile`
   and the `image: ...dev-marimo-hub:X.Y.Z` tag in `docker-compose.yml`; merge.
2. Run the workflow: `image=hub`, `hub_version=X.Y.Z`.
3. In Portainer, redeploy the stack (it pulls the new tag; the `ghcr.io`
   registry credential for the private hub package must exist in Portainer).
   Single replica = a few seconds of downtime; the storage root is untouched.

**Updating the sandbox image** (new marimo/Python base, or changed kernel deps):
1. In one PR: change the `FROM ghcr.io/marimo-team/marimo-sandbox:<tag>` and/or
   the dependency list in `sandbox/Dockerfile`; merge.
2. Run the workflow: `image=sandbox`, `sandbox_version=py<python>-marimo<marimo>`
   (e.g. `py3.13-marimo0.26.2`; convention in `sandbox/README.md`). If only deps
   changed, reuse the same value and let the workflow add the `-1` suffix.
3. In Portainer, set `MARIMOHUB_COMPUTE_IMAGE` in the stack env to the tag from
   the `PUSHED:` line, and redeploy. Kernels launched afterwards pull the new
   image automatically (the package is public).

## Notes / cautions

- **Docker socket is root-equivalent.** Only the hub container mounts it; don't
  schedule unrelated workloads on this machine casually.
- **Capacity is one machine.** Kernels share blackmesa-services' CPU/RAM and the
  docker backend has no admission control. Tune
  `MARIMOHUB_MAX_SESSIONS_PER_USER` / `MARIMOHUB_SESSION_IDLE_TIMEOUT_SECONDS`
  before inviting heavy use.
- **One replica only.** Never run a second hub (or compose stack) against the
  same storage root.
- If a second marimohub hub ever shares this Docker daemon, set distinct
  `MARIMOHUB_COMPUTE_DOCKER_OWNER_TAG` values on every hub — not needed today.