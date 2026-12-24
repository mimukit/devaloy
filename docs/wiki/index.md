# devaloy documentation

A Docker Compose dev box you SSH into over Tailscale and pick up a coding
session from any device. These pages cover running it, changing it, and fixing
it when it stops answering.

## Start here

- [Getting started](getting-started.md) — from a clone to a shell on the box.
- [Architecture](architecture.md) — what runs where, what persists, and why it
  is one container rather than two.
- [Reference](reference.md) — every `.env` variable, every command, and every
  file the entrypoint manages.

## Tasks

- [Install on a VM](install-on-a-vm.md): run devaloy straight on a fresh Ubuntu 24.04 or Debian 13 VM with one command, no Docker.
- [Install on an Upstash Box](install-on-an-upstash-box.md): turn a fresh Upstash Box into a devaloy box that runs T3 Code, reached from the phone through the box's preview URL.
- [Manage the box with `devaloy`](manage-the-box.md) — one command for the
  status screen, the reclaims, the toolchain update and `doctor`.
- [Manage the fleet with `devaloy fleet`](manage-the-fleet.md): list, check and update every `devaloy-*` box on the tailnet from one box.
- [Deploy with Dokploy](deploy-with-dokploy.md) — running the stack as a Dokploy
  Compose service instead of by hand.
- [Size the container resource limits](vm-resource-limits.md) — the six
  `DEVALOY_*` ceilings, and what to set them to.
- [The host resource guard](host-resource-guard.md) — earlyoom, swappiness, log
  rotation and a prune timer, on the host rather than on devaloy.
- [Prepare a host for Sysbox](prepare-a-host-for-sysbox.md) — the host-side
  prerequisite for running Docker on the box without `privileged`.
- [Run a project stack on devaloy](run-a-project-stack.md) — the optional
  `WITH_DOCKER=true` daemon, where repos go, and how to reach a port.
- [Run worktrees in parallel](run-worktrees-in-parallel.md) — `wtports` gives each linked worktree its own dev ports, and `wtforward` opens them at `localhost` on the laptop.
- [Set up a parallel worktree session](set-up-a-parallel-worktree-session.md) — the full procedure to run the main checkout and several linked worktrees at once, with the memory sizing and the start order.
- [Run an Android emulator](run-an-android-emulator.md): the optional `WITH_ANDROID=true` build, the host's `/dev/kvm` and the `docker-compose.kvm.yml` override, and how an agent boots the emulator and drives an app with Maestro.
- [Lock down the host firewall](lock-down-the-host-firewall.md) — the other
  host-side script, and the two guards that stop it locking you out.
- [Update the toolchain](update-the-toolchain.md) — which command updates what:
  `devaloy update`, `skmi`, or an edit to `bootstrap-toolchain.sh`.
- [Migrate the box to a new host](migrate-to-a-new-host.md) — re-enroll fresh,
  or move the `home` and `tailscale-state` volumes across.
- [Set up the GitHub credentials](set-up-github-credentials.md) — make `GITHUB_TOKEN`, `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL` and `GIT_SIGNING_SSH_KEY` for a GitHub account, then check that commits show as Verified.
- [Set up the Cloudflare API token](set-up-the-cloudflare-token.md) — one user token for `wrangler` and `cf`, the permissions it needs, and why the account comes from each project.
- [Connect the Paseo apps](connect-the-paseo-apps.md) — the optional
  `WITH_PASEO=true` daemon, for the phone, desktop, browser and CLI clients.
- [Connect the T3 Code apps](connect-the-t3-code-apps.md) — the optional `WITH_T3CODE=true` server, paired with the desktop app on your laptop and the phone app over Tailscale.

## When something is wrong

- [Recover a box you cannot reach](recover-an-unreachable-box.md) — the
  break-glass paths, all of which start on the Docker host.
- [Reading `docker stats`](reading-docker-stats.md) — what each column actually
  means, and the baselines for this box.

## Elsewhere in the repo

The [README](../../README.md) is the long-form setup guide: it covers every
optional step — the GitHub token, the Claude Code token, signed commits, the
optional builds — in more detail than [Getting started](getting-started.md), which
walks only the required path.

Global agent instructions live in `config/agents/AGENTS.md`.

_Verified against `main`@`a1f2d83` on 2026-08-25._
