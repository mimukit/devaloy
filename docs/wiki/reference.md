# Reference

Declared surface only: the variables, commands, flags and managed paths this
repo defines in one place. For what any of it is *for*, see
[Architecture](architecture.md).

## Environment variables

All are set in `.env` beside `docker-compose.yml`, and every one is optional
except `TS_AUTHKEY` on a first boot.

On a native VM the same names live in `/etc/devaloy/env` instead, and the compose-only ones (`DEVALOY_NAME`, `DEVALOY_RUNTIME`, `DEVALOY_PRIVILEGED`, the resource ceilings) do not apply. See [Native install](#native-install).

On an Upstash Box they live in `/workspace/.devaloy/env`, with `WITH_T3CODE`, `WITH_DOCKER`, `WITH_PASEO` and `RUNTIME` fixed and two keys of its own. See [Upstash install](#upstash-install).

### Identity

| Variable | Default | Effect |
|---|---|---|
| `DEVALOY_NAME` | `devaloy` | Names the box everywhere it can collide: `container_name`, `hostname`, the compose project name (so the `home`, `tailscale-state` and `docker-data` volume prefixes), and the `TS_HOSTNAME` default. Set it to run a second devaloy on one host. Under Dokploy the volume prefix comes from the app name via `-p` instead, and this key governs the rest. |

### Tailscale

| Variable | Default | Effect |
|---|---|---|
| `TS_AUTHKEY` | empty | Auth key for joining the tailnet. Must be **reusable, non-expiring and untagged**. Optional on a redeploy — the node identity is already in the `tailscale-state` volume. |
| `TS_HOSTNAME` | `DEVALOY_NAME` (`devaloy`) | Node name on the tailnet, and the name given to the signing key registered on GitHub. Set it only when the tailnet name must differ from the container name; otherwise let `DEVALOY_NAME` drive it. The name is global to the tailnet, so two boxes that share one join as `<name>` and `<name>-1`. |
| `TS_ACCEPT_DNS` | `false` | `true` passes `--accept-dns=true`. Letting Tailscale rewrite `/etc/resolv.conf` inside a container clobbers Docker's resolver — turn it on only if you need MagicDNS resolution *from* the box. On a native VM the default is `true`, because there is no Docker resolver to protect; `false` still turns it off. |

### Credentials

| Variable | Default | Effect |
|---|---|---|
| `GITHUB_TOKEN` | empty | Authenticates `gh` and `git push` over HTTPS from first boot. Written to `~/.devaloy_secrets` **and** stored via `gh auth login --with-token`. |
| `CLAUDE_CODE_OAUTH_TOKEN` | empty | Authenticates Claude Code with no interactive `/login`. Generate with `claude setup-token` on a machine that has a browser. |
| `INFISICAL_CLIENT_ID` | empty | Client ID of the Infisical machine identity the `infisical` CLI authenticates with. Written to `~/.devaloy_secrets` only; nothing is stored at boot, because the caller runs the `infisical login --method=universal-auth --plain --silent` exchange itself. Give this box the **`dev`** identity, never `prod` — see below. |
| `INFISICAL_CLIENT_SECRET` | empty | Client secret of that identity. Same handling as the ID above. |
| `CLOUDFLARE_API_TOKEN` | empty | Cloudflare **user** API token that `wrangler` and `cf` use in place of a browser login. Written to `~/.devaloy_secrets` only. There is no `CLOUDFLARE_ACCOUNT_ID`: each project names its account in its wrangler config, and the variable would override that. Permissions and setup are in [Set up the Cloudflare API token](set-up-the-cloudflare-token.md). |
| `DOKPLOY_URL` | empty | URL of a Dokploy panel, for example `http://<panel-host>:3000`, for a project deploy script that reads it from the environment. There is no default. Written to `~/.devaloy_secrets` only. When it is empty, the script uses its own credentials file. |
| `DOKPLOY_API_KEY` | empty | API key for that panel. Written to `~/.devaloy_secrets` only, never to the image or a log. When it is empty, the script uses its own credentials file. |
| `GIT_AUTHOR_NAME` | empty | `user.name`. Falls back to the `GITHUB_TOKEN` account's name. |
| `GIT_AUTHOR_EMAIL` | empty | `user.email`. Falls back to that account's `ID+login@users.noreply.github.com` address. |
| `GIT_SIGNING_SSH_KEY` | empty | Base64 of a **passphrase-less OpenSSH private key**. Enables SSH commit and tag signing. |
| `DEVALOY_REPOS` | empty | Whitespace-separated repos to clone into `~/projects` on each boot. See [Cloning repos on boot](#cloning-repos-on-boot). |

Clearing any of these and redeploying **revokes** it: `~/.devaloy_secrets`,
`~/.config/gh/hosts.yml` and the signing key are all
deleted and rebuilt from scratch on every boot.

The Infisical pair is the one credential here with a scope rule attached. Give the box the `dev` machine identity and nothing else. The `prod` identity can read the production `DATABASE_URL`, and a dev-time runner that loads an app folder's `.env` would then point `pnpm dev` and an e2e database reset at production. Agents run on this box unattended in bypass permission mode, so nothing would stop that. Run a production migration or deploy from a laptop instead.

`GIT_SIGNING_SSH_KEY` wants the **private** half. A correct value runs to several
hundred characters and decodes to a `BEGIN OPENSSH PRIVATE KEY` block; anything
near a hundred characters is the public half and is rejected at boot. Literal PEM
is also accepted, for the case where the value arrives through some channel that
can carry newlines.

### Cloning repos on boot

`DEVALOY_REPOS` seeds `~/projects` so a fresh box starts on real code. The list lives in `.env`, which is gitignored, so no repo of yours is named in this repository. Entries are separated by whitespace, and each one takes one of three forms:

| Form | Example | Clones to |
|---|---|---|
| `owner/repo` | `mimukit/devaloy` | `~/projects/devaloy` |
| `https://` URL | `https://github.com/cli/cli` | `~/projects/cli` |
| `git@host:path` | `git@github.com:you/private.git` | `~/projects/private` |

A trailing `.git` or `/` is stripped before the directory is named. Cloning goes over HTTPS through the credential helper that `gh auth setup-git` installs, so a private repo needs `GITHUB_TOKEN`. The `git@` form needs an SSH key on the box, which devaloy does not install for you.

The step runs on every boot and is idempotent. A repo already cloned in `~/projects` is left alone and logs nothing, so adding an entry and redeploying clones only that one. Nothing is ever pulled, updated or deleted; `git pull` stays yours to run.

Failures never stop the box. An entry with an illegal character, an unrecognized form, a failed clone, or a name already taken by something that is not a clone logs one `[entrypoint] WARNING` line and the rest of the list continues. Two repos of the same name from different owners hit that last case: the second is skipped, and you clone it by hand under another name.

When T3 Code is on, the boot then adds each directory in `~/projects` as a T3 Code project. See [What devaloy sets](connect-the-t3-code-apps.md#what-devaloy-sets-and-what-it-leaves-to-you).

### Paseo daemon

Off by default. See [Connect the Paseo apps](connect-the-paseo-apps.md).

| Variable | Default | Effect |
|---|---|---|
| `WITH_PASEO` | `false` | Installs the `paseo` CLI through mise, writes `~/.paseo/config.json`, and starts the daemon on `<tailnet-ip>:6767`. A **runtime** variable, unlike `WITH_DOCKER` — `docker compose up -d` picks up a change with no `--build`. Setting it back to `false` stops the daemon; it uninstalls nothing and stops rewriting the config. |
| `WITH_PASEO_WEB_UI` | `false` | Sets `features.webUi.enabled`, serving a browser client from the daemon's origin. Static files load without auth. |
| `PASEO_PASSWORD` | empty | Optional, and **daemon-wide** rather than web-UI only: setting it makes the phone's direct connection ask for it too. Written to `~/.devaloy_secrets` (0600), never to the config file — `daemon.auth.password` takes a bcrypt hash only. Empty with `WITH_PASEO_WEB_UI=true` logs a warning and serves anyway. |
| `PASEO_PLUGINS` | empty | Plugins to install once the daemon answers. Whitespace-separated; each entry is a git source (`owner/repo:plugins/name`) or a directory on the box, optionally prefixed `id=`. A plugin whose id is already installed is skipped. |

Flipping `WITH_PASEO` re-runs the toolchain bootstrap, because the revision
marker records the key alongside the revision (`5` vs `5+paseo`). The boot path
installs and never upgrades, so nothing already on the volume moves.

The daemon takes no command-line settings. They live in `~/.paseo/config.json`,
which every `paseo` on the box reads too, and which the entrypoint rebuilds on
each boot from three layers: the file already in the `home` volume, then
`config/paseo/config.json` from the repo, then the values derived from the
container.

| Key | Layer | Value |
|---|---|---|
| `daemon.listen` | container | `<tailnet-ip>:6767` |
| `daemon.hostnames` | container | `["${TS_HOSTNAME}", ".ts.net"]` |
| `features.webUi.enabled` | container | `WITH_PASEO_WEB_UI` |
| `daemon.relay.enabled` | repo | `false` |
| `daemon.cors.allowedOrigins` | repo | `["https://app.paseo.sh"]` |
| `worktrees.root` | repo | `~/worktrees/` |
| `daemon.agentProfiles` | repo | manager, thinker, worker, thinker cx, worker cx |
| `daemon.terminalProfiles` | repo | Claude Code, Codex, Lazygit |

Objects merge key by key and arrays are replaced whole, so a key the repo does
not ship survives a redeploy, and every key in the table above does not. Add a
profile in the app and the next boot drops it. Add it to
`config/paseo/config.json` and it holds. See
[Connect the Paseo apps](connect-the-paseo-apps.md) for the profile lists.

### T3 Code server

Off by default. See [Connect the T3 Code apps](connect-the-t3-code-apps.md).

| Variable | Default | Effect |
|---|---|---|
| `WITH_T3CODE` | `false` | Installs the `t3` CLI through mise (`config/mise/optional/t3code.toml`), links `~/.t3/worktrees` to `~/worktrees`, labels the environment with `TS_HOSTNAME` through `/etc/machine-info`, and starts `t3 serve` on `<tailnet-ip>:3773`. A **runtime** variable: `docker compose up -d` picks up a change with no `--build`. Setting it back to `false` stops the server on the next boot, and the next `devaloy update` removes the CLI. |
| `WITH_T3CODE_PROXY_CLAUDE_USAGE` | `false` | Shows Claude limits in T3 Code's **Usage → Limits** on a box that signs in with `CLAUDE_CODE_OAUTH_TOKEN`. Needs `WITH_T3CODE=true` and the token. The boot creates the key `~/.config/t3-claude-usage-proxy/key` (0600), writes one `usageLimitSources["devaloy-claude-usage"]` entry labelled `Claude (token)` in `~/.t3/userdata/settings.json` (backup in `settings.json.devaloy-bak`), and starts `t3-claude-usage-proxy` on `127.0.0.1:8317` before `t3 serve`. With the key off, or with no token, the boot removes the entry and starts no proxy; with no token it also logs a warning, because a `/login` box reads the limits natively. A **runtime** variable. The numbers come from `usage --json`, which sends no request to Anthropic, so they can be old. A stopgap until T3 Code fixes pingdotgg/t3code#24114. |

The server runs with `T3CODE_TELEMETRY_ENABLED=false` and `T3CODE_SERVER_BROWSER_SANDBOX=0`. `~/.t3/userdata/settings.json` belongs to the apps. devaloy writes one entry in it, and only with `WITH_T3CODE_PROXY_CLAUDE_USAGE=true`. There is no pin variable, for the same reason as Paseo: edit `config/mise/optional/t3code.toml` to hold a version.

### Toolchain pins

| Variable | Default | Effect |
|---|---|---|
| `MISE_NODE_VERSION` | `24` | Node **major**, not mise's floating `lts` alias — that alias rolls across majors. |

Everything else in the toolchain (`pnpm`, `gh`, `turbo`, `lazygit`, `claude`,
`codex`, `skills`, `@getpaseo/cli`, `t3`) tracks `latest` and is pinned by editing
`bootstrap-toolchain.sh`, not by a variable.

Do not add a variable here whose tool name is not a real mise registry entry.
mise reads every `MISE_<TOOL>_VERSION` in its environment as a declaration of a
tool called `<TOOL>`, so an unknown name makes every `mise` command on the box
fail. `MISE_PASEO_VERSION` did exactly that: Paseo ships as
`npm:@getpaseo/cli`, there is no `paseo` in the registry, and the toolchain
bootstrap died at `mise use` on every boot.

### Resource ceilings

All off by default. See [Size the container resource limits](vm-resource-limits.md).

| Variable | Default | Compose key |
|---|---|---|
| `DEVALOY_MEM_LIMIT` | `0` (unlimited) | `mem_limit` |
| `DEVALOY_MEMSWAP_LIMIT` | `0` (2× `mem_limit`) | `memswap_limit` |
| `DEVALOY_MEM_RESERVATION` | `0` | `mem_reservation` |
| `DEVALOY_CPUS` | `0` (unlimited) | `cpus` |
| `DEVALOY_CPU_SHARES` | `1024` | `cpu_shares` |
| `DEVALOY_PIDS_LIMIT` | `-1` (unlimited) | `pids_limit` |
| `DEVALOY_SHM_SIZE` | `512m` | `shm_size` |

`DEVALOY_SHM_SIZE` is the one with a real default. Docker's own is 64 MB, and a
headless Chromium crashes at that on a heavy page; Playwright's advice is
`--ipc=host`, which would share the host's IPC namespace, and a bigger tmpfs
fixes the same crash without it. It costs nothing until written to, and then
counts against `DEVALOY_MEM_LIMIT`. Set whether `WITH_BROWSER` is on or off.

### Nested Docker

Both grant the container authority over its own namespaces, which is what a
nested `dockerd` needs. Set **one**, never both. See
[Prepare a host for Sysbox](prepare-a-host-for-sysbox.md).

| Variable | Default | Compose key | Effect |
|---|---|---|---|
| `DEVALOY_RUNTIME` | `runc` | `runtime` | Set to `sysbox-runc` on a shared host. Needs Sysbox installed there first. No privilege is granted. |
| `DEVALOY_PRIVILEGED` | `false` | `privileged` | All-or-nothing: every host device, so an agent here can mount the host disk. Only on a host you own alone. |

`WITH_DOCKER` is the third key and it is a build argument, listed below.

### Browser capture

| Variable | Default | Effect |
|---|---|---|
| `WITH_BROWSER` | `false` | The runtime half of the build argument of the same name. Makes the bootstrap install `playwright-cli` (pinned, see below) and download a Chromium into `~/.cache/ms-playwright`, and makes the entrypoint export the three `PLAYWRIGHT_MCP_*` defaults into `~/.devaloy_env`. Warns at boot when the image was built without the libraries. |

Flipping it re-runs the toolchain bootstrap, because the revision marker
records the flag the way it records `WITH_PASEO`.

The three exports, only present when the key is on:

| Export | Value | Why |
|---|---|---|
| `PLAYWRIGHT_MCP_BROWSER` | `chromium` | The CLI defaults to Google Chrome, which the image does not carry. |
| `PLAYWRIGHT_MCP_SANDBOX` | probed: `true` under runc, `false` under sysbox-runc | Playwright launches the bundled Chromium with `--no-sandbox` on Linux unless told otherwise. The sandbox needs a user namespace, so the entrypoint sets `true` only when `unshare -Ur true` passes as `dev`. Under sysbox-runc it fails, and `true` there stops every launch. |
| `PLAYWRIGHT_MCP_OUTPUT_DIR` | `/tmp/playwright-cli` | A bare `screenshot` would otherwise write into `.playwright-cli/` under the current directory. |

### Android emulator

| Variable | Default | Effect |
|---|---|---|
| `WITH_ANDROID` | `false` | The runtime half of the build argument of the same name. Makes the bootstrap install Java 17 (`config/mise/optional/android.toml`), the Android SDK into `~/.local/share/android-sdk`, the AVD `devaloy-35` and Maestro, and makes the entrypoint export the SDK paths into `~/.devaloy_env`. Container on x86_64 only: on a native VM, an Upstash Box or an arm64 host the boot logs a warning and treats the key as `false`. Warns at boot when the image has no emulator libraries or the box has no usable `/dev/kvm`. See [Run an Android emulator](run-an-android-emulator.md). |

Flipping it re-runs the toolchain bootstrap, because the toolset marker covers the `android.toml` fragment. The SDK, the AVD and Maestro have a marker of their own, a hash over the Android pins in `bootstrap-toolchain.sh`. The boot installs them in the background after T3 Code and Paseo start, so the first download does not keep the apps offline. Setting it back to `false` uninstalls nothing.

The pins, in `bootstrap-toolchain.sh`:

| Download | Pin | Checked by |
|---|---|---|
| Android command-line tools | 22.0, build `15859902` | SHA-256 in the script |
| Maestro | `2.14.0` | SHA-256 in the script |
| `platform-tools`, `emulator`, `platforms;android-36`, `build-tools;36.0.0`, `system-images;android-35;google_apis;x86_64` | package paths; `sdkmanager` installs the newest revision of each | `sdkmanager`, against Google's repository index |

The exports, only present when the key applies:

| Export | Value |
|---|---|
| `ANDROID_HOME`, `ANDROID_SDK_ROOT` | `~/.local/share/android-sdk` |
| `JAVA_HOME` | `~/.local/share/mise/installs/java/temurin-17`, when it exists |
| `PATH` | appends `platform-tools`, `emulator` and `cmdline-tools/latest/bin` under the SDK |
| `MAESTRO_CLI_NO_ANALYTICS` | `1` |
| `MAESTRO_CLI_ANALYSIS_NOTIFICATION_DISABLED` | `true` |

The emulator pool reads these when `devaloy android` runs. They are not `.env` keys: set them in the shell or in `~/.zshrc.local`.

| Variable | Default | Effect |
|---|---|---|
| `DEVALOY_ANDROID_POOL` | `2` | The most emulators the pool runs at once. Each one holds about 3.4 GB of RAM. |
| `DEVALOY_ANDROID_IDLE` | `900` | Seconds a released emulator stays up for the next lease before the reaper stops it. |
| `DEVALOY_ANDROID_AVD` | `devaloy-35` | The AVD every slot boots, with `-read-only`. |
| `DEVALOY_ANDROID_BASE_PORT` | `5600` | Slot N uses console port `5600+2N` and the serial `emulator-<port>`, away from the `5554` that a hand-started emulator takes. |
| `DEVALOY_ANDROID_MIN_FREE_MB` | `4096` | A new slot does not boot when `MemAvailable` is below this. The lease waits for a running slot. |
| `DEVALOY_ANDROID_BOOT_TIMEOUT` | `300` | Seconds a slot may take to reach `sys.boot_completed=1`. |
| `DEVALOY_ANDROID_TTL` | `3600` | Seconds a `devaloy android lease` lasts when nobody releases it. |
| `DEVALOY_ANDROID_APK_CACHE` | `~/.cache/devaloy/android-apk` | Where projects keep debug APKs, as `<application id>/<native fingerprint>.apk`. Passed to the leased command. |
| `DEVALOY_ANDROID_APK_KEEP` | `3` | APKs the reaper keeps per application id, the newest first. |

### Rex terminal server

| Variable | Default | Effect |
|---|---|---|
| `WITH_REX` | `false` | The runtime half of the build argument of the same name. Makes the entrypoint run `rex server start` as `dev` on every boot. Connect over Tailscale SSH. Warns at boot when the image was built without Rex. |

Flipping it does not re-run the toolchain bootstrap, because Rex comes from the image, not from `mise`. A restart with the new value is enough when the image already has Rex.

### Network

| Variable | Default | Effect |
|---|---|---|
| `DEVALOY_TCP_CC` | `bbr` | The TCP congestion control the boot writes to `net.ipv4.tcp_congestion_control`, first in the boot, before any server opens a socket. In a container it sets the container's network namespace; on a native VM it sets the VM's default. `off` leaves the current default. In `.env` an empty value also means off; in `/etc/devaloy/env` an empty value becomes `bbr` on the next installer run. |

A container cannot load kernel modules. When the algorithm is missing from `/proc/sys/net/ipv4/tcp_available_congestion_control`, the boot logs one `WARNING` and keeps the current algorithm. For `bbr`, the fix is on the host: put `tcp_bbr` in `/etc/modules-load.d/tcp-bbr.conf`, run `modprobe tcp_bbr`, then restart the container. On a native VM the boot runs `modprobe tcp_bbr` itself on every boot, and warns only when the kernel has no such module. The VM needs no `/etc/sysctl.d` entry, and the boot overwrites one unless the key is `off`.

To check a box, run `cat /proc/sys/net/ipv4/tcp_congestion_control` in the container or on the VM. A server that was already running keeps its algorithm: after a change on a VM, run `sudo systemctl restart devaloy-boot devaloy-t3code devaloy-paseo`.

## Build arguments

| Argument | Default | Effect |
|---|---|---|
| `WITH_DOCKER` | `false` | Builds in Docker Engine, CLI, Compose and buildx, and adds `dev` to the `docker` group. About +460 MB on arm64 (918 MB to 1.38 GB, measured with Docker 29). Needs `DEVALOY_RUNTIME` or `DEVALOY_PRIVILEGED` set as well, or the daemon will not start. |
| `WITH_BROWSER` | `false` | Builds in the shared libraries a headless Chromium needs, plus `ffmpeg`. About +430 MB on arm64 (660 MB to 1.09 GB, measured with Docker 29). The browser itself is not in the image: the same key, read at runtime, makes the bootstrap download it into the home volume (982 MB, measured). |
| `WITH_ANDROID` | `false` | Builds in the shared libraries in `config/apt/android.txt` that the headless Android emulator links. The SDK and the system image are not in the image: the same key, read at runtime, makes the bootstrap install them into the home volume (about 10 GB). |
| `WITH_REX` | `false` | Installs Rex from Superlogical's snapshot apt channel. The same key starts the server at runtime. |

All four are read from `.env` like the variables above, but they are **build
arguments** — `docker compose up -d` alone will not pick up a change to any
of them. You need `docker compose up -d --build`. `WITH_BROWSER`, `WITH_ANDROID` and `WITH_REX`
are also read at runtime, and are listed above for that half.

`WITH_PASEO` is the one to keep separate in your head. It looks like a sibling
and is not: it is an environment variable listed above, because Paseo installs
into the home volume rather than the image. It needs no `--build`.

One more is pinned in `lib/system/steps.sh` rather than exposed through
compose: `ZSH_COMPLETIONS_VERSION` (`0.36.0`). Changing it means editing that
file and rebuilding, or re-running the installer on a native VM.

## Commands on the box

Run as the `dev` user unless noted.

Every management verb belongs to one command, `devaloy`. The five older names are symlinks to it and still work; `devaloy` reads its own name to pick the verb. See [Manage the box](manage-the-box.md) for the picker and its keys.

| Command | Effect |
|---|---|
| `kp [-9] [PORT ...]` | Sends SIGTERM to your TCP listeners on the given ports. With no ports, opens an fzf picker. Tab selects multiple rows. Escape cancels. `-9` sends SIGKILL. Each PID receives one signal. Missing listeners cause no error. Requires `lsof`; the picker also requires a terminal and `fzf`. For a Docker service, use `docker compose stop <service>`. |
| `wtports [list \| clean]` | Gives a linked worktree its own dev ports, so several worktrees of a project run `pnpm dev` at the same time. Run it by hand in the worktree before `pnpm dev`. It reads the committed `.devports.json` at the project root, which maps each service to its default port (`"services"`) and each `.env.local` path to the keys it gets (`"env"`). A key's value is a template: `{<service>}` becomes that service's port, `{slug}` a 6-character worktree ID. Each port is `10000 + int(sha256("<repo>:<service>:<branch>")[:8], 16) % 10000`. A port that another worktree's block or a live listener holds moves to the next free one, with a `# hash N taken by <branch>` comment, and later runs keep it. The values go into a `# >>> wtports` to `# <<< wtports` block, and every other line stays. It prints one URL per service, then `no change` or a note to restart `pnpm dev`. In the main checkout it exits `1`: the main checkout keeps its default ports. `wtports list` prints every worktree of every repo under `~/projects` (or `WTPORTS_PROJECTS`) with a `.devports.json`, with each port and whether a listener holds it. `wtports clean` removes the block. |
| `devaloy` | Opens the picker. With no terminal and no verb, prints `devaloy status` as plain text and exits `0`. Needs fzf 0.65+ to draw; below that it refuses and names `devaloy update`, while every verb still runs. Modules live in `/usr/local/lib/devaloy/`, overridable with `DEVALOY_LIB`. |
| `devaloy status` | Disk on the home volume, memory and swap against the container's ceiling, the Paseo daemon, the T3 Code server, Docker, and the toolset revision. |
| `devaloy doctor` | What this box was built with and what is working. Exits `1` only when a capability the image *was* built with is broken; absent by build flag exits `0`. Reads `/opt/devaloy/build-flags`, which the Dockerfile writes (the native installer on a VM). Prints `runtime: container` or `runtime: native` under the date, from `RUNTIME` in the environment, then `RUNTIME` in build-flags, then `container`. On native it checks the units in place of `docker info` and the process probes: `tailscaled.service`, `devaloy-boot.service` (a oneshot: ok after a successful run, an off row while it still runs), and `docker.service`, `devaloy-paseo.service` and `devaloy-t3code.service` when their `WITH_*` key in `/opt/devaloy/runtime-flags` is `true`. |
| `devaloy health` | The Docker healthcheck's probe. Exits `0` when Tailscale's backend state is `Running` and, where the entrypoint starts dockerd (`WITH_DOCKER=true` in `/opt/devaloy/runtime-flags` and `/usr/bin/dockerd` present), `docker info` answers. Otherwise prints one line per failure to stderr and exits `1`. Each probe has a 5 second timeout. Unlike `doctor`, it ignores the toolchain, Paseo and T3 Code, because none of them decides whether you can get in. On native it checks `systemctl is-active tailscaled.service`, Tailscale's backend state, and `systemctl is-active docker.service` when `WITH_DOCKER=true` in runtime-flags. |
| `devaloy fleet [list \| status \| doctor \| update [box...]]` | Runs the `devaloy` verbs on every Linux tailnet node whose Tailscale machine name starts with `devaloy-`. `list` shows each box's state, runtime and `~/projects/devaloy` clone. `status` and `doctor` run on every online box in parallel and print one prefixed block per box. `update` runs a clone gate (clean `main`, not ahead of `origin/main`, then a fast-forward), `devaloy update` and `devaloy health` on one box at a time, this box last, and stops at the first failure. An offline box in the `upwake` mapping file shows `paused`; `status`, `doctor` and `update` run `upwake` on it first and wait up to `DEVALOY_FLEET_WAKE_WAIT` seconds (default `30`) for Tailscale to show it online. Run as root, it switches to the dev user first. See [Manage the fleet](manage-the-fleet.md). |
| `devaloy android [run \| lease \| release \| build \| status \| stop \| reap]` | The emulator pool, on a box with `WITH_ANDROID=true`. `run [--wait S] -- CMD` leases a device, resets it, runs CMD with `ANDROID_SERIAL` set and releases the device when CMD ends. `lease [--wait S] [--ttl S]` prints `export ANDROID_SERIAL=...` for `eval`, so a lease lasts across shell calls until `release [SERIAL]` or the TTL. A lease waits up to `--wait` seconds (default `600`) when every slot is leased. `build -- CMD` runs CMD under one box-wide lock, so two Gradle builds never run at once. `status` lists each slot, its state, its RAM and its owner. `stop` stops every emulator nobody leases. `reap` stops emulators idle longer than `DEVALOY_ANDROID_IDLE` and prunes the APK cache and `~/.maestro/tests`. Run as root, it switches to the dev user first. See [Run an Android emulator](run-an-android-emulator.md#share-the-emulators-between-worktrees). |
| `devaloy update` (`devaloy-update`) | Re-runs the bootstrap with `--force`, refreshes the `/usr/local/bin` mirror, then runs `mise prune` to delete tool versions no tracked config still asks for. A failed prune warns and does not fail the update. Run as root, it switches to the dev user first. Takes `--config-only` (seed the config and stop) and `--no-config` (toolchain only). On native, unless `--no-config`, it first runs `sudo git -C /opt/devaloy pull --ff-only` and `sudo /opt/devaloy/scripts/install-native.sh --cli-only`; on a detached tag it skips the pull and says so. |
| `bootstrap-toolchain.sh` | Seeds `config/mise/` into `~/.config/mise` and installs the toolchain, but **skips itself** if the home volume already records the hash of that config. |
| `bootstrap-toolchain.sh --force` | Installs regardless, and additionally runs `mise upgrade` to re-resolve everything tracking `latest`. |
| `link-shims` | Mirrors mise's shims into `/usr/local/bin`. **Needs root.** Reads `DEV_HOME` (default `/home/dev`). Never clobbers a real file, only symlinks. |
| `devaloy nvim-sync` (`devaloy-nvim-sync`) | Copies the repo's LazyVim config from `/opt/devaloy/config/nvim` over `~/.config/nvim`, then runs a headless `Lazy! sync`. Moves the current directory to `~/.config/nvim.bak-<timestamp>` first, unless given `--no-backup`. Run as root, it switches to the dev user first. See [The editor config](#the-editor-config). |
| `devaloy prune` (`devaloy-prune`) | Reclaims disk from the nested Docker daemon. Only on a `WITH_DOCKER=true` build. **Reports by default; needs `--apply` to act** — a change from the old `devaloy-prune`, which pruned immediately. Removes build cache older than `--builder-age <duration>` (default `168h`), dangling images older than `--age <duration>` (default `168h`), and each anonymous volume that no container uses. `--all` also takes images no container is running. `--age` governs images only; `--builder-age` exists because the builder GC always keeps 10GB of reserved cache, so it never frees a smaller cache. Each volume goes through its own `docker volume rm`, never `docker volume prune`, and named volumes are never listed. Never touches a running container, and never runs on a timer. |
| `devaloy ram` (`devaloy-ram`) | Reclaims RAM inside the box. **Reports by default; needs `--apply` to act.** Restarts the Paseo daemon and its worker tree, and TERMs orphaned language servers (`ppid` 1, idle past `--age <minutes>`, default 60). Dev servers are listed, never killed. Takes `--paseo` or `--orphans` to run one half. `--t3` restarts the T3 Code server, which cancels its running turns; it never runs by default. Never touches `drop_caches`, which is not namespaced and would hit the whole host. |
| `devaloy disk` (`devaloy-disk`) | Reclaims disk from the home volume, which `devaloy prune` does not cover. **Dry run by default; needs `--apply` to act.** Removes `node_modules` untouched for `--age <days>` (default 30), and the `node_modules` at the root of any linked worktree, whatever its age, whose tree is clean, whose `HEAD` has no commit missing from every remote, and in which no process has its cwd; the apply checks those three again before it deletes. It prunes dead git worktree records, and with `--caches` removes `~/.cache/pnpm`, `~/.npm/_npx`, `~/.local/share/pnpm/package-manager-store`, `~/.cache/mise` and `~/.cache/turbo`, runs `npm cache clean --force` and `pnpm store prune`, and removes each `~/.cache/ms-playwright` revision that no installed `playwright-core` names. `--logs <days>` (7 or more, off by default) also removes agent logs older than that: `*.jsonl` under `~/.codex/sessions`, each `~/.claude/projects/*/<uuid>.jsonl` with its `<uuid>/` directory, and files under `~/.t3/userdata/logs`. A deleted session can no longer be resumed. It never deletes the pnpm store, the aube store, mise installs (only `mise prune` touches them) or Claude agent memory, and the apply refuses any row under those paths. `--docker` hands off to `devaloy prune`, and `mise prune` reaps the stale tool versions that are usually the largest share. Lists linked worktrees but never deletes one, since it cannot tell a stale checkout from uncommitted work. |
| `devaloy clean` | The routine reclaim: the disk half and the Docker half in one pass, with one report and one total. **Dry run by default; needs `--apply` to act.** It runs the `devaloy disk` and `devaloy prune` scans and applies from their rows, with no filter of its own. Download caches are on (`--no-caches` turns them off), build cache older than `24h` goes (`devaloy prune` keeps `168h`), images are dangling only unless `--all`, and agent logs stay off unless `--logs <days>`. `--age <days>` sets the `node_modules` age, default 30. With no Docker daemon the disk half still runs and the report says so. `--json` prints one JSON object (`disk`, `docker`, `totals`, each row `{type, path, size_kb, note}`, schema in the `lib/clean.sh` header) and nothing else on stdout. `--save <file>` writes the scanned rows. `--from <file>` uses those rows instead of a new scan: it refuses a file older than 60 minutes, and drops with a message each row with an unknown type, a path outside the home volume, or a path on the never-delete list. Without `--apply` it only reports. Build cache, image prune, `mise prune`, `pnpm store prune` and `npm cache clean` are not rows, so `--apply --from` still runs them. |
| `maestro` | Drives an Android app on the emulator with YAML flows. Only with `WITH_ANDROID=true`. A link in `~/.local/bin` to `~/.local/share/maestro/bin/maestro`, mirrored into `/usr/local/bin`. Pinned in `bootstrap-toolchain.sh`. |
| `emulator`, `adb`, `sdkmanager`, `avdmanager` | The Android SDK tools. Only with `WITH_ANDROID=true`. On `PATH` through `~/.devaloy_env`. See [Run an Android emulator](run-an-android-emulator.md). |
| `playwright-cli` | Drives a headless Chromium. Only with `WITH_BROWSER=true`. `open <url>`, `screenshot` (prints a path under `/tmp/playwright-cli/`), `close`; `close-all` ends every session. Tracks latest `@playwright/cli` through `config/mise/optional/browser.toml`. |
| `usage [--line \| --json] [--fetch \| --curl] [--force]` | `config/bin/usage`, alias `u`. Prints the Claude 5-hour and 7-day limits. With no flag, a coloured one-screen report; `--line` prints one line, and `--json` prints `{fetchedAtMs, source, utilization:{five_hour, seven_day}}`. A run without `--fetch` or `--curl` sends no request to Anthropic. It reads three caches and the newest reading wins: the last `rate_limit_event` of the default `claudeAgent` instance in `${T3CODE_HOME:-~/.t3}/userdata/logs/provider/events.*.log*` (files changed in the last 7 days), `~/.claude/usage-live-cache.json` (written by the status line), and `cachedUsageUtilization` in `~/.claude.json` (written on `/login`). The footer and `source` name it: `t3 log`, `statusline cache`, `account cache`, `live (claude -p)` or `live (curl)`. A window whose reset time has passed shows 0% with the reset time unknown, and `--json` marks it `"reset_inferred": true`. `--fetch` runs one real `claude -p --safe-mode` Haiku turn and reads its `rate_limit_event`; `--curl` sends a 1-token API request from curl and reads the rate-limit headers. Both write `~/.claude/usage-live-cache.json`, and both carry account risk: `--fetch` is automated Claude Code use that spends tokens, and `--curl` claims to be Claude Code, while [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance) reserve the OAuth token for ordinary use of Claude Code. Both refuse when the newest reading is under 60 s old, print `usage: newest reading is <n> s old (<source>); use --force to fetch anyway` and exit `3`; `--force` skips that check. `--no-fetch` is accepted and does nothing. Exits `1` with no reading from any source, `2` on an unknown argument. |
| `t3-claude-usage-proxy` | `config/bin/t3-claude-usage-proxy`, the Claude usage proxy. Node, no dependencies. Only with `WITH_T3CODE_PROXY_CLAUDE_USAGE=true`; a restart loop in `entrypoint.sh` starts it as `dev` and restarts it 10 s after an exit. Binds `127.0.0.1:8317` (`T3_CLAUDE_USAGE_PROXY_PORT`). Each request needs `Authorization: Bearer <key>`, the key from `~/.config/t3-claude-usage-proxy/key` (`T3_CLAUDE_USAGE_PROXY_KEY` overrides it); a wrong key gets `401`. `GET /v0/management/auth-files` returns one `provider: "claude"` file. `POST /v0/management/api-call` with a `url` whose path is `/api/oauth/usage` runs `usage --json` (`T3_CLAUDE_USAGE_PROXY_CMD`) and returns `status_code: 200` with the oauth/usage body; any other path returns `status_code: 404`, and a `usage` failure `status_code: 502`. `GET /v0/management/auth-files/models`, which T3 0.1.13 calls for an optional model list, gets `404` with no log line, and T3 then shows the limits without a model list. It never creates the key and exits `1` without one. It sends nothing out. It logs its start, errors and each 401 or other 404 to `/var/log/devaloy-claude-usage-proxy.log`. `devaloy doctor` and `devaloy status` show it as a `claude usage` row. |

Any argument to `bootstrap-toolchain.sh` other than `--force` exits `2` without
installing anything.

### Aliases

devaloy-specific, from `config/zsh/zshrc`. The file also carries the usual
`ll`/`gs`/`gd` shorthands, which are not listed here.

| Alias | Expands to |
|---|---|
| `update` | `devaloy update` |
| `u` | `usage` |
| `skmi` | `skills add mimukit/skills --global --skill '*' -a claude-code -a codex -y` |
| `skup` | `skills update --global -y` |
| `clc` | `claude --model "claude-opus-5[1m]"` |
| `clcy` | `claude --allow-dangerously-skip-permissions` |
| `cx` | `codex` |
| `gg` | `lazygit` |
| `v` | `nvim`, or `vim` when `nvim` is not installed yet |
| `reload` | `exec zsh` |
| `zsrc` | `. "$HOME/.zshrc"` |

`skmi` is what picks up a **newly authored** skill. `skup` only refreshes what is
already in the lockfile, so it will never notice one that was not installed
before.

## The editor config

`v` opens Neovim with a LazyVim config, and `$EDITOR` points at the same binary, so `git commit` and `gh` open it too. Both fall back to stock `vim` when `nvim` is missing, which is only the case on a cold volume before the toolchain bootstrap has run.

The config is not upstream's LazyVim starter. It is a vendored copy of `mimukit/dotfiles:dot_config/nvim`, kept in this repo at `config/nvim/` and carried into the image at `/opt/devaloy/config/nvim`. It sets tokyonight with a transparent background, `scrolloff` 20, `;` for command mode, 2-space tabs, the snacks explorer on the right showing hidden and gitignored files, and the `lang.json`, `lang.toml` and `util.dot` LazyVim extras. `lazy-lock.json` is vendored with it, so a fresh box resolves the same plugin commits as the laptop.

**The seed runs once.** `bootstrap-toolchain.sh` copies `config/nvim/` into `~/.config/nvim` only when that directory does not exist. This is deliberate and it is why the copy does not go through the boot's `step_seed_config` (`lib/steps/env.sh`), which re-copies the zsh, Claude Code and Codex files on every boot. Once seeded, `~/.config/nvim` is yours: edit it on the box and it survives every `docker compose up --build`, and `devaloy update` will not touch it.

To pull the repo copy back over your own, run `devaloy nvim-sync`. It moves the current directory to `~/.config/nvim.bak-<timestamp>` and prints the path, so a sync you did not mean to run costs nothing. Use it after changing `config/nvim/` in this repo, or on a box seeded before `config/nvim/` existed and still holding the plain starter.

To start over completely, delete the config and its state, then seed again:

```sh
rm -rf ~/.config/nvim ~/.local/share/nvim ~/.local/state/nvim ~/.cache/nvim
devaloy nvim-sync --no-backup
```

**One divergence from the laptop.** The laptop config maps `<C-h/j/k/l>` to `Navigator.nvim`, which hops between Neovim splits and tmux panes with one key. That plugin is not in the spec, so the maps are dropped here rather than left to print `E492` on every press. LazyVim's own window maps take those keys instead, so split-to-split movement still works; the tmux pane hop and the terminal-mode variant do not. This is an omission on purpose, not an oversight.

## Commands on the Docker host

Both live in `scripts/`, which is excluded from the Docker build context — so
neither is in the image, and both are run on the host. Each has its own page:
[Lock down the host firewall](lock-down-the-host-firewall.md) and
[The host resource guard](host-resource-guard.md).

### `host-firewall-lockdown.sh`

Needs root. No flags. Refuses to run unless Tailscale is up on the host *and*
your SSH session came from a tailnet address.

It reads the session from `SSH_CONNECTION`, which `sudo` strips, and it refuses an empty one. Run it as `sudo SSH_CONNECTION="$SSH_CONNECTION" ./scripts/host-firewall-lockdown.sh`, or with `ALLOW_NON_TAILNET=1` from a console with no SSH session. `install-native.sh --lockdown` finds the session and passes it for you.

| Variable | Default | Effect |
|---|---|---|
| `TS_IFACE` | `tailscale0` | Interface to allow traffic on |
| `ALLOW_NON_TAILNET` | unset | `1` overrides the second anti-lockout guard and the empty-`SSH_CONNECTION` refusal |

### `host-resource-guard.sh`

| Flag | Effect |
|---|---|
| `--check` | Report only. **Default. Writes nothing.** |
| `--apply` | Install and configure everything. Needs root. |
| `--restart-docker` | With `--apply`, also restart dockerd. **Bounces every container on the host.** |
| `--yes`, `-y` | Skip the confirmation prompt |
| `--sysbox` | Switch to Sysbox mode: report the host's subnets and daemon.json, and on `--apply` write only `bip` and `default-address-pools`. Never installs Sysbox, never removes a container. |
| `--bip CIDR` | With `--sysbox --apply`. The Docker default bridge address. **Required, no default.** |
| `--pool BASE/PREFIX/SIZE` | With `--sysbox --apply`. The pool user-defined networks come from. **Required, no default.** |
| `-h`, `--help` | Usage |

| Variable | Default |
|---|---|
| `SWAPPINESS` | `10` |
| `LOG_MAX_SIZE` | `10m` |
| `LOG_MAX_FILE` | `3` |
| `PRUNE_KEEP_HOURS` | `168` |
| `EARLYOOM_AVOID` | `^(sshd\|dockerd\|containerd\|tailscaled\|traefik\|mariadbd\|mysqld)$` |
| `EARLYOOM_PREFER` | `^(apache2\|node\|npm\|pnpm\|turbo\|esbuild)$` |
| `SYSBOX_BIP` | empty (same as `--bip`) |
| `SYSBOX_POOL` | empty (same as `--pool`) |
| `SYSBOX_VERSION` | `0.7.1` |

## Native install

`scripts/install-native.sh` installs devaloy on an Ubuntu 24.04 or Debian 13 VM with no Docker. It runs on the VM, as root, usually piped from curl. The task page is [Install on a VM](install-on-a-vm.md).

```sh
curl -fsSL https://raw.githubusercontent.com/mimukit/devaloy/main/scripts/install-native.sh | sudo TS_AUTHKEY=tskey-auth-... bash
```

Flags go after `bash -s --` when the script is piped.

| Flag | Effect |
|---|---|
| `--no-wait` | Return once Tailscale SSH is up. The toolchain bootstrap goes on in `devaloy-boot.service`. |
| `--lockdown` | At the end of the install, after Tailscale SSH is up, run `scripts/host-firewall-lockdown.sh`. Finds the SSH session that `sudo` hid and passes its `SSH_CONNECTION`. Refuses when it finds none, unless `ALLOW_NON_TAILNET=1`. Skipped when `ufw` already denies incoming traffic except on `tailscale0`. |
| `--cli-only` | Reinstall the CLI and `lib/` from `/opt/devaloy` and stop. Internal: `devaloy update` runs it after its pull. Does not reinstall the unit files. |
| `-h`, `--help` | Usage |

| Variable | Default | Effect |
|---|---|---|
| `TS_AUTHKEY` | none | Asked for on `/dev/tty` when it is in neither the environment nor `/etc/devaloy/env`, and the node is not already on the tailnet. With no tty, the installer exits and prints the command to re-run. |
| `TS_HOSTNAME` | `devaloy` | Node name on the tailnet. |
| `TS_ACCEPT_DNS` | `true` | The native default. `false` passes `--accept-dns=false`. |
| `DEVALOY_REF` | `main` | Branch or tag to clone to `/opt/devaloy`. Put the same ref in the curl URL. A branch tracks `origin`; a tag checks out detached. |
| `WITH_DOCKER` | `false` | Docker Engine from Docker's apt repo, `dev` in the `docker` group, `/etc/docker/daemon.json` with free ranges. Turning it off leaves Docker installed. |
| `WITH_BROWSER` | `false` | The packages in `config/apt/browser.txt`. |
| `WITH_PASEO` | `false` | Enables `devaloy-paseo.service`. `false` disables and stops it. |
| `WITH_T3CODE` | `false` | Enables `devaloy-t3code.service`. `false` disables and stops it. |
| `WITH_REX` | `false` | Installs Rex and enables socket activation for `dev`. `false` stops the server and disables socket activation. |
| `ALLOW_NON_TAILNET` | unset | `1` lets `--lockdown` run with no SSH session found, or from a non-tailnet address. Not stored. |
| `DEVALOY_SRC` | unset | Test only: the clone URL or path, used for the first clone and on a re-run only when set. |

Each `WITH_*` takes only `true` or `false`. The installer also stores `GITHUB_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `CLOUDFLARE_API_TOKEN`, `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET`, `DOKPLOY_URL`, `DOKPLOY_API_KEY`, `DEVALOY_REPOS`, `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_SIGNING_SSH_KEY`, `WITH_PASEO_WEB_UI`, `PASEO_PASSWORD`, `PASEO_PLUGINS`, `MISE_NODE_VERSION` and `DEVALOY_TCP_CC` (default `bbr`), with the meanings in [Environment variables](#environment-variables).

`/etc/devaloy/env` holds every key above except `ALLOW_NON_TAILNET` and `DEVALOY_SRC`, plus `RUNTIME=native`. It is root-owned, mode 0600, and every value is double-quoted in systemd's `EnvironmentFile=` syntax. The precedence on each run: a non-empty environment variable overwrites the file value, an empty or unset one keeps it, and a key in neither takes the default. To clear a value, edit the file and run `sudo systemctl restart devaloy-boot`. A key you add by hand is kept.

`/opt/devaloy/build-flags` carries `WITH_DOCKER`, `WITH_BROWSER`, `WITH_ANDROID` and `RUNTIME`. The installer always writes `WITH_ANDROID=false`: the key is not supported on a VM yet, and the installer prints a warning when it is set. The Dockerfile writes `RUNTIME=container`; the installer writes `RUNTIME=native`. The CLI and the boot steps read it to pick the native or the container path.

| Unit | Kind | Runs |
|---|---|---|
| `devaloy-boot.service` | oneshot, `RemainAfterExit=yes`, `TimeoutStartSec=2h` | `/usr/local/lib/devaloy/steps/native-boot.sh` as root on every boot, after `tailscaled.service` and `network-online.target`. The same steps `entrypoint.sh` calls, minus the process starts. Fails when the toolchain bootstrap fails. |
| `devaloy-paseo.service` | `User=dev`, `Restart=always`, `RestartSec=10`, `OOMScoreAdjust=-250` | `native-serve.sh paseo` on `<tailnet-ip>:6767`, after `devaloy-boot.service`. Installs `PASEO_PLUGINS` in `ExecStartPost`. |
| `devaloy-t3code.service` | same as Paseo | `native-serve.sh t3code`, `t3 serve` on `<tailnet-ip>:3773`. |
| `tailscaled.service` | the `tailscale` package's unit | Drop-in `devaloy-oom.conf`: `OOMScoreAdjust=-500`. |
| `docker.service` | Docker's unit, with `WITH_DOCKER=true` | Drop-in `devaloy-oom.conf`: `OOMScoreAdjust=-250`. |

All three `devaloy-*` unit files load `/etc/devaloy/env` and are always installed; the two servers are enabled only when their flag is on. `native-serve.sh` starts each server with a login environment, so `TS_AUTHKEY` and the other tokens in the file do not reach the agents it spawns. The boot logs to `journalctl -u devaloy-boot` with a `[devaloy]` prefix in place of `[entrypoint]`.

## Upstash install

`scripts/install-upstash.sh` installs devaloy on an Upstash Box on the Node runtime (Debian 12 or newer, `x86_64` or `aarch64`). It runs on the box as `boxuser`, not as root, usually piped from curl, and calls `sudo -n` for the root steps. The task page is [Install on an Upstash Box](install-on-an-upstash-box.md).

```sh
curl -fsSL https://raw.githubusercontent.com/mimukit/devaloy/main/scripts/install-upstash.sh | bash
```

| Flag | Effect |
|---|---|
| `--no-sdk` | Install and boot, but leave the init command and the public URL alone. Needs no API key. |
| `--sdk-only` | Only the SDK step: set the init command and open the public URL for port 3773. Run it after a snapshot restore. |
| `--cli-only` | Reinstall the CLI and `lib/` from `/workspace/devaloy` and stop. Internal: `devaloy update` runs it after its pull. |
| `-h`, `--help` | Usage |

The three flags do not combine.

| Variable | Default | Effect |
|---|---|---|
| `UPSTASH_BOX_API_KEY` | none | The Upstash API key for the SDK step. Asked for on `/dev/tty` when missing. Passed to one Node process only, never stored. With no key and no tty, the installer prints the two console steps. |
| `DEVALOY_REF` | `main` | Branch or tag to clone to `/workspace/devaloy`. Put the same ref in the curl URL. |
| `WITH_TAILSCALE` | `true` | Userspace `tailscaled` (`--tun=userspace-networking`) and Tailscale SSH, plus a same-uid `dev` user. `false` turns it off. A box installed before this default has `WITH_TAILSCALE="false"` in its env file and stays off until you remove the line or set it to `true`. |
| `TS_AUTHKEY` | none | With `WITH_TAILSCALE=true`. Use a reusable, pre-approved, untagged key that is not ephemeral. Asked for on `/dev/tty` when the node never logged in. With no key, every boot leaves Tailscale off and logs a warning, and the env file keeps `WITH_TAILSCALE="true"`. |
| `TS_HOSTNAME` | the box's `UPSTASH_BOX_NAME` | Node name on the tailnet and the T3 environment label. |
| `WITH_BROWSER` | `false` | The packages in `config/apt/browser.txt`. |
| `DEVALOY_SLIM` | `false` | Leave `neovim`, `tree-sitter`, `npm:wrangler`, `npm:cf` and `infisical` out of the toolset. Recorded in `runtime-flags`, read by `bootstrap-toolchain.sh`. |
| `UPSTASH_HOME_MODE` | `move` | `move` sets the passwd home of `boxuser` to `/workspace/home`. `links` keeps `/home/boxuser` and links a fixed list of names into `/workspace/home`. |
| `DEVALOY_SRC` | unset | Test only: the clone URL or path. `scripts/upstash-lookalike.sh` uses `/srv/devaloy`. |

The installer also stores `GITHUB_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `CLOUDFLARE_API_TOKEN`, `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET`, `DOKPLOY_URL`, `DOKPLOY_API_KEY`, `DEVALOY_REPOS`, `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_SIGNING_SSH_KEY`, `TS_ACCEPT_DNS` and `MISE_NODE_VERSION`, with the meanings in [Environment variables](#environment-variables).

`/workspace/.devaloy/env` holds every key above except `UPSTASH_BOX_API_KEY` and `DEVALOY_SRC`, plus `WITH_T3CODE="true"`, `WITH_DOCKER="false"`, `WITH_PASEO="false"` and `RUNTIME="upstash"`, which are fixed. It is owned by `boxuser`, mode 0600, in the same grammar as `/etc/devaloy/env`, and both installers read and write it through `lib/system/envfile.sh`. The precedence is the native one. To apply a change, run `bash /workspace/devaloy/lib/steps/upstash-boot.sh`.

| Script | Runs |
|---|---|
| `lib/steps/upstash-boot.sh` | The boot, as `boxuser`; it re-runs itself as root with `sudo -n`. Reinstalls the overlay (the `/opt/devaloy` link, the passwd home and shell, the apt packages, the CLI, `build-flags` with `RUNTIME=upstash`), runs the `native-boot.sh` steps minus Docker and Paseo, writes `t3-pair` and `boot-status`, and starts the server loops. `--detach` starts the same boot with `setsid` and exits 0; that form is the Upstash init command. |
| `lib/steps/upstash-serve.sh` | `t3 [start\|stop\|restart]` and `tailscaled [start\|stop\|restart]`. Each runs a `setsid nohup` restart loop with a pidfile in `/workspace/.devaloy/run/`. `t3 serve` binds `0.0.0.0:3773` with the login environment of `native-serve.sh`. |
| `~/.local/bin/t3-pair` | `t3 pair` with every printed link rewritten to `https://<box-id>-3773.preview.box.upstash.com`. Written by the boot. |
| `scripts/upstash-lookalike.sh` | Test only: `start\|sync\|shell\|root\|stop` for a local container shaped like an Upstash Box. |
| `upwake <host>` | `config/bin/upwake`, in `~/.local/bin` on every box; copy it to the laptop with `scp`. Runs from `Match exec "upwake %h"` at the top of `~/.ssh/config`. For a host in the mapping file whose port 22 does not answer, it requests `https://<box-id>-3773.preview.box.upstash.com/` and waits for port 22. Exits `0` when the host is not in the file or answers, `1` on a timeout, `2` on a bad argument or setting. Messages go to stderr. See [Reach a paused box](install-on-an-upstash-box.md#reach-a-paused-box). |

| Path | What it is |
|---|---|
| `/workspace/devaloy` | The clone, owned by `boxuser`. `/opt/devaloy` links to it. |
| `/workspace/home` | The home of `boxuser`, with the toolchain and repos. |
| `/workspace/.devaloy/logs/boot.log`, `boot.log.1` | The last boot and the one before. `t3.log` and `tailscaled.log` sit beside them. |
| `/workspace/.devaloy/boot-status` | `ok <time>` or `failed <step> <time>`. |
| `/workspace/.devaloy/run/` | `t3.pid`, `tailscaled.pid` and `boot.lock`. |
| `/workspace/.devaloy/tailscale/` | The Tailscale node state. |
| `~/.config/devaloy/upstash-boxes` | The `upwake` mapping file, on the laptop and on every box that runs `devaloy fleet`. One `<tailnet-name> <box-id>` line per box, added by hand from the line the installer prints. `#` starts a comment. A host matches by its full name or its first DNS label. A missing file means no box. |

| `upwake` variable | Default | Effect |
|---|---|---|
| `UPWAKE_MAP` | `~/.config/devaloy/upstash-boxes` | The mapping file. `devaloy fleet` reads the same variable. |
| `UPWAKE_TIMEOUT` | `90` | Seconds to wait for port 22 after the wake request. |
| `UPWAKE_PORT` | `22` | The port that must answer. |
| `UPWAKE_URL_BASE` | `https://<box-id>-3773.preview.box.upstash.com` | Test only: the wake URL base, used as given. |

## Managed files

Written or overwritten on **every boot** by the step functions in `lib/steps/`, which `entrypoint.sh` calls in the container and `devaloy-boot.service` calls on a native VM. Editing any of these
on the box is pointless — the change is gone at the next redeploy, or the next `sudo systemctl restart devaloy-boot` on a VM.

| Path | Mode | Contents |
|---|---|---|
| `~/.devaloy_env` | default | `PATH`, the mise release-age exclusion, sources `~/.devaloy_secrets`, resets `oom_score_adj`; plus the three `PLAYWRIGHT_MCP_*` exports when `WITH_BROWSER=true`, and the Android exports when `WITH_ANDROID=true` |
| `~/.devaloy_secrets` | **600** | `GITHUB_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `PASEO_PASSWORD`, `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET`, `CLOUDFLARE_API_TOKEN`, `DOKPLOY_URL`, `DOKPLOY_API_KEY` — each only written when set. Do not hand-edit it: the entrypoint deletes and rewrites it on every boot, which is what makes clearing a value in `.env` a real revocation. |
| `~/.zshrc` | default | Copied from `config/zsh/zshrc` |
| `~/.ssh/devaloy_signing` | **600** | The private signing key. Its `.pub` is derived beside it at the default mode. |
| `~/.config/git/allowed_signers` | **600** | Local `git log --show-signature` only; GitHub does not read it |
| `~/.config/gh/hosts.yml` | — | Deleted unconditionally, then rewritten if `GITHUB_TOKEN` is set |

Merged rather than replaced, so files the repo does not ship survive:

| Path | Source |
|---|---|
| `~/.config/agents/AGENTS.md` | `config/agents/AGENTS.md` |
| `~/.claude/` | `config/claude/` |
| `~/.codex/` | `config/codex/` |
| `~/.local/bin/` | `config/bin/` |
| `~/.claude.json` | `hasCompletedOnboarding` only, and only when `CLAUDE_CODE_OAUTH_TOKEN` is set |

Codex follows `~/.codex/AGENTS.md` to the shared file. Claude Code imports that file from `~/.claude/CLAUDE.md`. The first install saves the previous instruction files beside their original paths with the suffix `.pre-devaloy-shared`.

For the first update to a revision with shared instructions, run the updater from that revision. On a native box with an updated `/opt/devaloy` checkout, run `DEVALOY_LIB=/opt/devaloy/lib /opt/devaloy/devaloy update --config-only` as the development user. A container can install the instructions on boot from an image built from that revision. Before rolling back to an older updater or image, remove the managed Codex link so the older seed can restore the regular file.

Never touched:

| Path | Why |
|---|---|
| `~/.zshrc.local` | Your escape hatch, sourced last by `~/.zshrc` |
| `~/.claude/.credentials.json`, `~/.codex/auth.json` | Credentials the repo does not own |
| `~/.gitconfig` | Only the individual keys below are set, one at a time |

### git config keys the entrypoint owns

`user.name`, `user.email`, `gpg.format`, `user.signingkey`, `commit.gpgsign`,
`tag.gpgsign`, `gpg.ssh.allowedSignersFile`.

The last five are **unset** when no usable signing key is configured, so a box
that signed yesterday does not fail every commit today.

One more key is rewritten rather than set: `credential.https://<host>.helper`, for each host `gh auth setup-git` configured. gh records the helper as the absolute path of the gh binary it ran as, which is the versioned mise install directory. `devaloy update` moves gh and `mise prune` then deletes that directory, so the helper points at nothing and `git push` over HTTPS dies on `gh: not found` and asks for a username. The entrypoint and `devaloy update` both repoint it at `/usr/local/bin/gh`, which carries no version and resolves the current one at exec time. The empty `helper =` reset line gh writes first is left alone.

### Other paths

| Path | Notes |
|---|---|
| `~/.local/share/mise/shims` | Where the toolchain actually lives |
| `~/.local/share/mise/.devaloy-bootstrapped` | The toolset marker: 12 hex characters of a hash over the mise config the bootstrap installed, optional fragments included. Written last, and only on success. |
| `~/.local/share/mise/.devaloy-android-bootstrapped` | The Android marker: 12 hex characters of a hash over the Android pins. Written only when the SDK, the AVD and Maestro are all installed. Only with `WITH_ANDROID=true`. |
| `~/.cache/ms-playwright` | The Chromium builds `playwright-cli` launches. Only with `WITH_BROWSER=true`. In the home volume, so it survives a redeploy; Playwright's installer removes builds no installed release links to, and `devaloy disk --caches` removes a revision that no `playwright-core/browsers.json` on the box names. |
| `~/.local/share/android-sdk` | The Android SDK: command-line tools, platform tools, emulator, platform, build tools and the system image. About 10 GB. Only with `WITH_ANDROID=true`. Not removed when the key goes off; delete it by hand with `~/.android` and `~/.local/share/maestro`. |
| `~/.android/avd/devaloy-35.avd` | The AVD the bootstrap creates. Recreated only when its system image is not the pinned one, so a hand edit to `config.ini` survives. |
| `~/.local/state/devaloy/android/` | The emulator pool's state: `slot-N.lock` (the lease lock), `slot-N.pid`, `slot-N.owner`, `slot-N.last` (the release time), `slot-N.log` (the emulator's output), `build.lock` and `reaper.log`. Safe to delete when no emulator runs. |
| `~/.cache/devaloy/android-apk/` | The shared debug APK cache. See `DEVALOY_ANDROID_APK_CACHE`. |
| `~/.local/share/maestro` | Maestro, replaced whole when the pin changes. |
| `/tmp/playwright-cli` | Where a bare `playwright-cli screenshot` writes. Created by Playwright on first use. Not a volume: gone with the container. |
| `/usr/local/bin` | The `link-shims` mirror. Outside the volume, so it is rebuilt each boot. |
| `~/.config/mise/config.toml` | The declared toolset, copied from `config/mise/config.toml` on each boot. A `mise use -g` here is overwritten by the next one. |
| `~/.config/mise/conf.d/` | The optional tools, one fragment per `WITH_*` key. Deleted when the key is off. |
| `/opt/devaloy/config` | The image's copy of `config/`, the source for the sync |
| `/var/lib/tailscale` | The `tailscale-state` volume. Node identity. |
| `/var/lib/docker` | The `docker-data` volume. The nested daemon's images and containers. |
| `/etc/docker/daemon.json` | The nested daemon's config, copied from `config/docker/daemon.json` each boot. Its own copy line, because the config sync targets `/home/dev`. On a native VM the installer writes it once, and moves the ranges to free `10.x/16` ones when the repo's overlap the VM's network; the boot does not copy it. |
| `/var/log/devaloy-claude-usage-proxy.log` | The output of `t3-claude-usage-proxy`: its start, errors, and each 401 or 404. Only with `WITH_T3CODE_PROXY_CLAUDE_USAGE=true`. Not rotated; it resets with the container. |
| `~/.config/t3-claude-usage-proxy/key` | The proxy's management key, 48 hex characters, mode 0600 in a 0700 directory. Created once by the boot, never rotated. T3 moves its copy to `~/.t3/userdata/secrets/`. |
| `/var/log/dockerd.log` | The nested daemon's output. Kept out of the container log, which `dockerd` would bury at info level. |

## Ports

| Port | Bound where | When |
|---|---|---|
| 22 | Tailnet address only, inside the container's network namespace | Always. Not changeable — Tailscale SSH assumes 22. |
| 3773 | Tailnet address only | Only with `WITH_T3CODE=true`. The T3 Code server. |
| 3773 (Upstash Box) | `0.0.0.0`, reached through `https://<box-id>-3773.preview.box.upstash.com` and the Upstash internal network | Always. The T3 pairing token is the only lock. |
| 22 (native VM) | Every address, the VM's own sshd | Until `install-native.sh --lockdown` sets `ufw` to allow inbound only on `tailscale0`. |
| 8317 | `127.0.0.1` only | Only with `WITH_T3CODE_PROXY_CLAUDE_USAGE=true`. The Claude usage proxy, for the T3 server on the same box. |
| 6767 | Tailnet address only | Only with `WITH_PASEO=true`. The Paseo daemon. |
| whatever a project stack publishes | `0.0.0.0` inside the container | Only on a `WITH_DOCKER=true` build. Reachable at `http://<tailnet-name>:<port>` and from the Docker host. |

There is no `ports:` key in `docker-compose.yml`, so nothing is published to the
Docker host or the internet. The exception worth knowing: a port a project
stack publishes binds `0.0.0.0`, so it is reachable on the container's bridge IP
from the Docker host — do not attach other containers to devaloy's network.

## Volumes

| Volume | Mounted at | Holds |
|---|---|---|
| `home` | `/home/dev` | Repos, toolchain, credentials, history, skills |
| `tailscale-state` | `/var/lib/tailscale` | Node identity |
| `docker-data` | `/var/lib/docker` | The nested daemon's images, containers and volumes. Only used on a `WITH_DOCKER=true` build, but always declared. |

`docker compose down` keeps all three. `docker compose down -v` destroys all
three. `docker-data` is pure cache and is the one safe to delete on purpose when
the disk fills.

_Verified against `main`@`d2e6886` plus the uncommitted browser-capture change on 2026-09-07. The native-install rows are verified from the code on 2026-10-28; the VM steps are not yet verified on a real VM._
