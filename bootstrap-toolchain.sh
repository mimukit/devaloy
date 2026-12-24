#!/usr/bin/env bash
# Installs the devaloy toolchain via mise. Runs as the dev user, never root.
# Shared by entrypoint.sh (first boot) and devaloy-update (deliberate upgrade)
# so the tool list and the pins only ever live in one place.
#
# That one place is config/mise/config.toml, NOT this file. This script seeds
# that config into ~/.config/mise and runs `mise install`; adding or dropping a
# tool is an edit to the TOML and nothing here. What is left below is the work
# a declaration cannot do: the optional keys, the install gate, agent skills,
# the LazyVim seed, the Chromium download.
#
# Usage: bootstrap-toolchain.sh [--force | --skip-android | --android-only]
#   no args         install only if the home volume is behind the declared toolset
#   --force         install regardless — what devaloy-update runs
#   --skip-android  no args, without the Android SDK part — what the boot runs
#                   before it starts the servers
#   --android-only  the Android SDK part alone — what the boot runs in the
#                   background after it starts the servers
set -euo pipefail

MARKER="${HOME}/.local/share/mise/.devaloy-bootstrapped"
# The Android part has its own marker, because the boot installs it apart from
# the rest. lib/doctor.sh tests the lock to tell a running install from a
# missing one.
ANDROID_MARKER="${HOME}/.local/share/mise/.devaloy-android-bootstrapped"
ANDROID_LOCK="${HOME}/.local/share/mise/.devaloy-android.lock"
MISE_CONFIG_DIR="${HOME}/.config/mise"

# The optional tools. Each is a fragment under config/mise/optional/ that lands
# in ~/.config/mise/conf.d/ when its key is true and is DELETED when it is
# false, so turning a key off actually undeclares the tool. mise loads every
# non-hidden TOML in that directory.
#
# The environment is only the answer on the boot path, where entrypoint.sh
# forwards the keys. `devaloy update` runs from a shell, and no shell on the
# box has them: they live in PID 1's environment and nothing exports them. A
# plain `:-false` default therefore read "off" on every update, deleted the
# fragments, and left `paseo` and `playwright-cli` as shims with no declared
# version until the next boot put them back. So an unset key falls back to
# the runtime flags file the entrypoint writes on every boot, and only then
# to false.
RUNTIME_FLAGS_FILE="${RUNTIME_FLAGS_FILE:-/opt/devaloy/runtime-flags}"
runtime_flag() { # runtime_flag <name>
  local v
  v="$(sed -n "s/^$1=//p" "${RUNTIME_FLAGS_FILE}" 2>/dev/null | head -1)"
  printf '%s' "${v:-false}"
}
WITH_PASEO="${WITH_PASEO:-$(runtime_flag WITH_PASEO)}"
WITH_BROWSER="${WITH_BROWSER:-$(runtime_flag WITH_BROWSER)}"
WITH_T3CODE="${WITH_T3CODE:-$(runtime_flag WITH_T3CODE)}"
# The boot steps write the effective value: false on a native VM, an Upstash
# Box or a host that is not x86_64 (android_on in lib/steps/common.sh).
WITH_ANDROID="${WITH_ANDROID:-$(runtime_flag WITH_ANDROID)}"
# The slim toolset, for a box whose disk cannot hold the full one (an Upstash
# Box has 10G on /workspace for the toolset and the repos together). Read the
# same way as the keys above, so `devaloy update` from a shell keeps it.
DEVALOY_SLIM="${DEVALOY_SLIM:-$(runtime_flag DEVALOY_SLIM)}"

FORCE=0
SKIP_ANDROID=0
ANDROID_ONLY=0
case "${1:-}" in
  --force) FORCE=1 ;;
  --skip-android) SKIP_ANDROID=1 ;;
  --android-only) ANDROID_ONLY=1 ;;
  '') ;;
  *)
    echo "bootstrap-toolchain.sh: unknown argument: $1" >&2
    exit 2
    ;;
esac

# See entrypoint.sh, which exports this into every shell for the same reason.
# Repeated here because the boot path runs this script under `su -l -s /bin/sh`,
# which sources neither .zshenv nor .bashrc.
export MISE_MINIMUM_RELEASE_AGE=0s

# --- where the declared toolset comes from ------------------------------------
# Same order devaloy-update's config_src() uses, and for the same reason:
# /opt/devaloy/config is a build-time snapshot baked in by a Dockerfile COPY, so
# on a box that also has the repo cloned, the clone is the copy you are editing.
# DEVALOY_CONFIG_SRC overrides both.
config_src() {
  local candidate
  for candidate in \
    "${DEVALOY_CONFIG_SRC:-}" \
    "${HOME}/projects/devaloy/config" \
    /opt/devaloy/config; do
    if [ -n "${candidate}" ] && [ -f "${candidate}/mise/config.toml" ]; then
      printf '%s' "${candidate}"
      return 0
    fi
  done
  return 1
}

# --- the effective toolset, staged and hashed ---------------------------------
# Rendered into a temp directory BEFORE the install gate, because the gate is
# now the hash of what this run would install: config.toml with the two pin
# variables applied, plus whichever optional fragments the keys turned on.
#
# The hash replaces a hand-bumped TOOLSET_REVISION, and that is the point of the
# whole arrangement. The old number had to be remembered on every tool change,
# and forgetting it left an already-provisioned volume matching a stale marker,
# skipping the script, and never receiving the new tool — which is exactly how
# claude and codex once failed to arrive. A hash cannot forget. It also folds in
# the optional keys, so flipping WITH_PASEO invalidates the marker by itself.
#
# Re-running is close to free: the boot path runs `mise install`, never
# `mise upgrade`, so every tool already on the volume stays where it is.
#
# The agent skills at the end of this script sit behind the same marker. That
# stops an ordinary redeploy re-resolving them mid-session; it is NOT how a
# newly authored skill reaches the box. `devaloy-update` (or `skmi`) runs
# --force and skips the gate, so publishing a skill needs no edit here.
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
mkdir -p "${STAGE}/conf.d"

CONFIG_SRC="$(config_src || true)"
if [ -z "${CONFIG_SRC}" ]; then
  # An image built before config/mise/ existed, with no clone to read either.
  # The declared set is then whatever is already in the home volume: install it
  # rather than aborting, and say why the box is not tracking the repo.
  if [ ! -f "${MISE_CONFIG_DIR}/config.toml" ]; then
    echo "bootstrap-toolchain.sh: no mise config found in the image, the clone" >&2
    echo "bootstrap-toolchain.sh: or ${MISE_CONFIG_DIR}. Nothing to install." >&2
    exit 1
  fi
  echo "WARNING: no config/mise/config.toml to seed from — keeping the copy in" >&2
  echo "WARNING: ${MISE_CONFIG_DIR}. Pull the repo and run devaloy-update." >&2
  cp "${MISE_CONFIG_DIR}/config.toml" "${STAGE}/config.toml"
  SEED=0
else
  cp "${CONFIG_SRC}/mise/config.toml" "${STAGE}/config.toml"
  SEED=1
fi

# The pin variable from compose, applied to the staged copy rather than
# left in the environment. mise does read MISE_<TOOL>_VERSION as an override,
# but only in a process that HAS it — the boot path would install one version
# and every later shell would read another out of the config. Writing the pin
# into the file keeps one answer for the whole box.
#
# Only when set and non-empty. entrypoint.sh forwards these unconditionally, so
# an unset key arrives as the empty string, and `node = ""` is not a version.
#
# There is no equivalent for Paseo, and the reason is a name collision rather
# than a policy call: mise reads any MISE_<TOOL>_VERSION in its environment as
# "add tool <TOOL> at this version", so a MISE_PASEO_VERSION declared a tool
# literally named `paseo`. There is no `paseo` in mise's registry — the package
# is npm:@getpaseo/cli — so every mise call warned and exited 1, which under
# `set -e` killed this script before the marker and the skills. `node` is safe
# from that trap only because it IS a registry entry. To hold Paseo, edit the
# pin in optional/paseo.toml.
pin_tool() {
  local tool="$1" version="$2"
  [ -n "${version}" ] || return 0
  if ! grep -qE "^${tool} = " "${STAGE}/config.toml"; then
    echo "WARNING: no '${tool}' line in config.toml — pin ignored." >&2
    return 0
  fi
  sed -i "s|^${tool} = .*|${tool} = \"${version}\"|" "${STAGE}/config.toml"
  echo "pinned ${tool} to ${version} from the environment"
}
pin_tool node "${MISE_NODE_VERSION:-}"

# DEVALOY_SLIM=true drops the large tools a phone-first box can do without:
# the editor and its parser CLI, the two Cloudflare CLIs and the Infisical CLI.
# They are deleted from the staged copy, before the hash below, so turning the
# key on or off moves the marker and the next run installs the right set. The
# lines are matched by their exact key, so a comment that names a tool stays.
# The tools already on the volume stay until `devaloy prune --apply`.
if [ "${DEVALOY_SLIM}" = "true" ]; then
  sed -i -E '/^(neovim|"tree-sitter"|"npm:wrangler"|"npm:cf"|infisical) = /d' \
    "${STAGE}/config.toml"
  echo "slim toolset: neovim, tree-sitter, wrangler, cf and infisical left out"
fi

# A clone pulled before a fragment was added does not have it, while the image
# that turned the key on does. Fall back to the image snapshot for that one
# file, so a stale clone cannot stop the whole bootstrap under `set -e`.
stage_fragment() {
  local name="$1" src
  for src in "${CONFIG_SRC}" /opt/devaloy/config; do
    if [ -f "${src}/mise/optional/${name}" ]; then
      if [ "${src}" != "${CONFIG_SRC}" ]; then
        echo "WARNING: ${CONFIG_SRC}/mise/optional/${name} is missing; using" >&2
        echo "WARNING: the image copy. Pull the clone at ${CONFIG_SRC%/config}." >&2
      fi
      cp "${src}/mise/optional/${name}" "${STAGE}/conf.d/${name}"
      return 0
    fi
  done
  echo "WARNING: no mise/optional/${name} in the clone or the image — skipped." >&2
}

if [ "${SEED}" -eq 1 ]; then
  if [ "${WITH_PASEO}" = "true" ]; then
    stage_fragment paseo.toml
  fi
  if [ "${WITH_BROWSER}" = "true" ]; then
    stage_fragment browser.toml
  fi
  if [ "${WITH_T3CODE}" = "true" ]; then
    stage_fragment t3code.toml
  fi
  if [ "${WITH_ANDROID}" = "true" ]; then
    stage_fragment android.toml
  fi
fi

# --- the Android pins (only read when WITH_ANDROID=true) ----------------------
# The two downloads this script makes itself, each pinned to a build and its
# SHA-256, plus the SDK packages sdkmanager installs. sdkmanager checks the
# checksum of each package against Google's repository index, so those carry a
# package path and no hash here.
#
#   cmdline-tools  22.0, build 15859902. The SHA-1 in Google's index
#                  (repository2-3.xml) is 040d3996a65543d22ec4bf73e4c37aa37a8d4af4;
#                  the SHA-256 below was computed from that same file.
#                  NOT 23.0 or later: from 23.0 the sdkmanager script is a
#                  wrapper that downloads and updates a separate `android`
#                  CLI into ~/.android at run time and collects usage
#                  metrics, so the pin would no longer fix what runs.
#   Maestro        cli-2.14.0, the SHA-256 GitHub publishes for maestro.zip.
#
# The pins go into ANDROID_MARKER_VALUE, so a bumped pin reruns the install
# on the next boot. Each install step also checks what is on the volume, so a
# rerun only fetches what changed.
ANDROID_SDK_DIR="${HOME}/.local/share/android-sdk"
ANDROID_CMDLINE_TOOLS_BUILD=15859902
ANDROID_CMDLINE_TOOLS_REVISION=22.0
ANDROID_CMDLINE_TOOLS_SHA256=4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583
ANDROID_SYSTEM_IMAGE='system-images;android-35;google_apis;x86_64'
ANDROID_SDK_PACKAGES=(
  platform-tools
  emulator
  'platforms;android-36'
  'build-tools;36.0.0'
  "${ANDROID_SYSTEM_IMAGE}"
)
ANDROID_AVD=devaloy-35
ANDROID_AVD_DEVICE=pixel_6
MAESTRO_VERSION=2.14.0
MAESTRO_SHA256=8ec4d45b57d8fe1cabac5063fba93fe8badd1b0768a01918be2c192b28b96500
MAESTRO_DIR="${HOME}/.local/share/maestro"

ANDROID_MARKER_VALUE="$(printf '%s\n' "${ANDROID_CMDLINE_TOOLS_BUILD}" \
  "${ANDROID_CMDLINE_TOOLS_SHA256}" "${ANDROID_SDK_PACKAGES[@]}" "${ANDROID_AVD}" \
  "${ANDROID_AVD_DEVICE}" "${MAESTRO_VERSION}" "${MAESTRO_SHA256}" |
  sha256sum | cut -c1-12)"

# --- the Android SDK, the AVD and Maestro (only when WITH_ANDROID=true) -------
# See docs/wiki/run-an-android-emulator.md. Everything lands in the home
# volume, so a rebuild keeps it: the SDK in ~/.local/share/android-sdk (about
# 10 GB with the system image), the AVD in ~/.android/avd, Maestro in
# ~/.local/share/maestro. The JDK is the java line in optional/android.toml,
# which `mise install` below puts on the shims path.
#
# Each step looks at the volume first, so a rerun after a pin bump fetches only
# what changed. Fatal, like the Chromium download: a half-installed SDK must not
# write ANDROID_MARKER, and the next boot retries.
#
# The download takes about two minutes on a fast link, and T3 Code and Paseo
# need none of it. So the boot runs the rest of this script first, starts the
# servers, then runs this part in the background (step_android_install in
# lib/steps/toolchain.sh).
#
# Nothing here needs /dev/kvm. A box without it gets the SDK, and the emulator
# refuses to boot until the host passes the device in; `devaloy doctor` says so.

# fetch_verified URL SHA256 DEST — download URL to DEST, or fail on a checksum
# mismatch and leave no file behind.
fetch_verified() {
  curl -fsSL --retry 3 -o "$3" "$1"
  if ! printf '%s  %s\n' "$2" "$3" | sha256sum -c --quiet -; then
    rm -f "$3"
    echo "bootstrap-toolchain.sh: checksum mismatch for $1" >&2
    return 1
  fi
}

android_cmdline_tools() {
  local dest="${ANDROID_SDK_DIR}/cmdline-tools/latest" tmp have
  have="$(sed -n 's/^Pkg.Revision=//p' "${dest}/source.properties" 2>/dev/null || true)"
  if [ "${have}" = "${ANDROID_CMDLINE_TOOLS_REVISION}" ]; then
    echo "android: cmdline-tools ${have} present"
    return 0
  fi
  echo "android: installing cmdline-tools ${ANDROID_CMDLINE_TOOLS_REVISION}"
  mkdir -p "${ANDROID_SDK_DIR}/cmdline-tools"
  tmp="$(mktemp -d "${ANDROID_SDK_DIR}/cmdline-tools/.fetch.XXXXXX")"
  fetch_verified \
    "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip" \
    "${ANDROID_CMDLINE_TOOLS_SHA256}" "${tmp}/cmdline-tools.zip" || { rm -rf "${tmp}"; return 1; }
  unzip -q "${tmp}/cmdline-tools.zip" -d "${tmp}" || { rm -rf "${tmp}"; return 1; }
  rm -rf "${dest}"
  mv "${tmp}/cmdline-tools" "${dest}"
  rm -rf "${tmp}"
}

android_sdk_packages() {
  local sdkmanager="${ANDROID_SDK_DIR}/cmdline-tools/latest/bin/sdkmanager"
  # `yes` dies on SIGPIPE when sdkmanager stops reading, and pipefail would
  # count that as a failure. The group keeps its status at 0.
  { yes 2>/dev/null || true; } |
    "${sdkmanager}" --sdk_root="${ANDROID_SDK_DIR}" --licenses >/dev/null
  # --install skips a package that is already at the latest revision, so this
  # is the idempotent form. It prints a progress bar per package; keep the log
  # to the last lines.
  echo "android: installing ${ANDROID_SDK_PACKAGES[*]}"
  "${sdkmanager}" --sdk_root="${ANDROID_SDK_DIR}" --install "${ANDROID_SDK_PACKAGES[@]}" |
    tr '\r' '\n' | sed '/^\[/d' | tail -5
}

# The AVD is created once and recreated only when its system image is not the
# pinned one, so a hand-tuned config.ini survives an ordinary rerun.
android_avd() {
  local avdmanager="${ANDROID_SDK_DIR}/cmdline-tools/latest/bin/avdmanager"
  local ini="${ANDROID_USER_HOME}/avd/${ANDROID_AVD}.avd/config.ini"
  local want
  want="$(printf '%s' "${ANDROID_SYSTEM_IMAGE}" | tr ';' '/')/"
  if [ -f "${ini}" ] && grep -qxF "image.sysdir.1=${want}" "${ini}"; then
    echo "android: AVD ${ANDROID_AVD} present"
    return 0
  fi
  echo "android: creating AVD ${ANDROID_AVD} (${ANDROID_AVD_DEVICE}, ${ANDROID_SYSTEM_IMAGE})"
  # `no` answers the "custom hardware profile?" question.
  echo no | "${avdmanager}" create avd --force -n "${ANDROID_AVD}" \
    -k "${ANDROID_SYSTEM_IMAGE}" -d "${ANDROID_AVD_DEVICE}" >/dev/null
}

# Maestro is a zip of jars and a launcher script. It goes to its own directory,
# replaced whole on a version change, with a link in ~/.local/bin that
# link-shims mirrors into /usr/local/bin.
android_maestro() {
  local tmp
  if [ "$(cat "${MAESTRO_DIR}/.devaloy-version" 2>/dev/null)" != "${MAESTRO_VERSION}" ]; then
    echo "android: installing Maestro ${MAESTRO_VERSION}"
    mkdir -p "$(dirname "${MAESTRO_DIR}")"
    tmp="$(mktemp -d "${MAESTRO_DIR}.fetch.XXXXXX")"
    fetch_verified \
      "https://github.com/mobile-dev-inc/Maestro/releases/download/cli-${MAESTRO_VERSION}/maestro.zip" \
      "${MAESTRO_SHA256}" "${tmp}/maestro.zip" || { rm -rf "${tmp}"; return 1; }
    unzip -q "${tmp}/maestro.zip" -d "${tmp}" || { rm -rf "${tmp}"; return 1; }
    printf '%s\n' "${MAESTRO_VERSION}" > "${tmp}/maestro/.devaloy-version"
    rm -rf "${MAESTRO_DIR}"
    mv "${tmp}/maestro" "${MAESTRO_DIR}"
    rm -rf "${tmp}"
  else
    echo "android: Maestro ${MAESTRO_VERSION} present"
  fi
  mkdir -p "${HOME}/.local/bin"
  ln -sfn "${MAESTRO_DIR}/bin/maestro" "${HOME}/.local/bin/maestro"
}

# android_install — every step above, behind ANDROID_MARKER. Call it as a plain
# command: `set -e` is off inside a function called from an `if` or a `||`, and
# a failed step would then still write the marker.
android_install() {
  [ "${WITH_ANDROID}" = "true" ] || return 0
  if [ "$(uname -m)" != x86_64 ]; then
    echo "WARNING: WITH_ANDROID=true needs an x86_64 host; this is $(uname -m). Skipped." >&2
    return 0
  fi

  # The background install of a boot and a `devaloy update` can overlap. The
  # second one waits, then finds the work done.
  mkdir -p "$(dirname "${ANDROID_LOCK}")"
  exec 9>"${ANDROID_LOCK}"
  if ! flock -n 9; then
    echo "android: another install is running, waiting for it"
    flock 9
  fi

  if [ "${FORCE}" -eq 0 ] &&
    [ "$(cat "${ANDROID_MARKER}" 2>/dev/null)" = "${ANDROID_MARKER_VALUE}" ]; then
    echo "android: ${ANDROID_MARKER_VALUE} already installed, skipping"
    exec 9>&-
    return 0
  fi

  # sdkmanager and avdmanager find Java through JAVA_HOME, and the emulator
  # and avdmanager find the SDK through ANDROID_HOME. The boot path runs
  # under `su -l`, which has neither. ANDROID_USER_HOME is set because
  # avdmanager reads Java's user.home (from /etc/passwd), not HOME, to place
  # the AVD; the emulator reads HOME. Naming the directory keeps the two in
  # step.
  export PATH="${HOME}/.local/bin:${PATH}"
  JAVA_HOME="$(mise where java)"
  export JAVA_HOME ANDROID_HOME="${ANDROID_SDK_DIR}" ANDROID_SDK_ROOT="${ANDROID_SDK_DIR}"
  export ANDROID_USER_HOME="${HOME}/.android"
  export MAESTRO_CLI_NO_ANALYTICS=1 MAESTRO_CLI_ANALYSIS_NOTIFICATION_DISABLED=true
  android_cmdline_tools
  android_sdk_packages
  android_avd
  android_maestro
  printf '%s\n' "${ANDROID_MARKER_VALUE}" > "${ANDROID_MARKER}"
  exec 9>&-
}

if [ "${ANDROID_ONLY}" -eq 1 ]; then
  android_install
  exit 0
fi

# One hash over every staged file, names included, so a fragment appearing or
# disappearing moves the marker as surely as an edited pin does. The Android
# pins are not in it: they have ANDROID_MARKER_VALUE.
MARKER_VALUE="$(cd "${STAGE}" && find . -name '*.toml' -type f | sort |
  xargs sha256sum | sha256sum | cut -c1-12)"

if [ "${FORCE}" -eq 0 ] &&
  [ "$(cat "${MARKER}" 2>/dev/null)" = "${MARKER_VALUE}" ]; then
  echo "toolset ${MARKER_VALUE} already installed, skipping (run devaloy-update to refresh)"
  if [ "${SKIP_ANDROID}" -eq 0 ]; then
    android_install
  fi
  exit 0
fi

echo "installing toolset ${MARKER_VALUE} — several minutes on a cold volume"

if [ ! -x "${HOME}/.local/bin/mise" ]; then
  curl -fsSL https://mise.run | sh
fi
export PATH="${HOME}/.local/bin:${PATH}"

# --- seed the declared toolset ------------------------------------------------
# The staged copy from the top of this script, moved into place. A merge would
# be wrong here: ~/.config/mise/config.toml is the repo's file, and a `mise use`
# you ran on the box is meant to be overwritten by it. conf.d is pruned to the
# staged fragments for the same reason — that is what makes WITH_PASEO=false
# undeclare Paseo instead of leaving the last true value on the volume forever.
#
# Skipped entirely when there was nothing to seed from; the warning is already
# printed above and the config in the home volume is what gets installed.
if [ "${SEED}" -eq 1 ]; then
  mkdir -p "${MISE_CONFIG_DIR}/conf.d"
  cp "${STAGE}/config.toml" "${MISE_CONFIG_DIR}/config.toml"
  rm -f "${MISE_CONFIG_DIR}/conf.d/paseo.toml" \
    "${MISE_CONFIG_DIR}/conf.d/browser.toml" \
    "${MISE_CONFIG_DIR}/conf.d/t3code.toml" \
    "${MISE_CONFIG_DIR}/conf.d/android.toml"
  for fragment in "${STAGE}"/conf.d/*.toml; do
    [ -f "${fragment}" ] || continue
    cp "${fragment}" "${MISE_CONFIG_DIR}/conf.d/$(basename "${fragment}")"
  done
  echo "mise config seeded from ${CONFIG_SRC}/mise"
fi

# Parallel installs can race in aube's shared virtual store. mise's npm backend
# installs through aube, and aube links every hoisted dependency into one
# ~/.cache/aube/virtual-store/node_modules/. npm:wrangler and npm:cf both depend
# on miniflare, so when both land a new version in the same run, two jobs create
# the same node_modules/miniflare link and the loser fails with "File exists
# (os error 17)". Installed alone, either tool succeeds. So: run in parallel,
# and on a failure retry once with --jobs 1. The retry only redoes the tools
# the first pass left behind, so it costs seconds, not a full serial run.
mise_serial_retry() {
  if ! mise "$@"; then
    echo "mise $* failed; retrying with --jobs 1 (aube store race)" >&2
    mise "$@" --jobs 1
  fi
}

mise_serial_retry install

# `mise install` does NOT move a tool that is already installed, even one pinned
# to `latest` — it resolves `latest` against what is on disk, prints "all tools
# are installed" and stops. Every `latest` tool in the config was therefore
# frozen at whatever version first landed on the home volume, and devaloy-update
# upgraded nothing. `mise upgrade` is the command that actually re-resolves.
#
# Only on --force. The boot path must stay install-only: the toolset marker
# exists precisely so a redeploy cannot swap an agent CLI under a live session,
# and upgrading here would hand that back. No --bump — that would rewrite the
# pins in the seeded config to concrete versions, defeating `latest` and putting
# the copy in the home volume out of step with the repo's.
if [ "${FORCE}" -eq 1 ]; then
  echo "upgrading tools that track latest"
  mise_serial_retry upgrade
fi

# --- agent skills -----------------------------------------------------------
# Skills are NOT shipped in config/ like the rest of the agent setup. They live
# in their own repo and are installed from it by the skills.sh CLI, which is
# what keeps this box and a laptop on the same skills instead of forking a
# vendored copy the day after it landed.
#
# Everything in the repo, deliberately — `--skill '*'`, no curated list. Skill
# authoring is iterative, and a kit you are still shaping is exactly the one you
# want to reach from a phone. Curating would mean editing this file on every
# experiment, which is enough friction to stop it happening.
#
# `-a` is repeated per agent and the Claude target is `claude-code`, not
# `claude`. `--all` would be shorthand for `-a '*'`, but that also writes to
# ~/.cursor, ~/.gemini and other agents this box does not have.
#
# Allowed to be fatal, like every step above it. `set -e` aborts here, the
# marker below is never written, and the next boot retries — which is what you
# want from a network call to GitHub. Catching the failure instead would write
# the marker and leave a box that has every tool, no skills, and no intention of
# trying again. entrypoint.sh already treats a failed bootstrap as non-fatal for
# the box itself, so a skills outage costs you a retry, never your tailnet.
#
# mise's shims are what put `skills` on PATH, and this script has only ever
# exported ~/.local/bin. Without this line the command below is a silent
# "command not found" on every cold boot.
export PATH="${HOME}/.local/share/mise/shims:${PATH}"

echo "installing agent skills from mimukit/skills"
skills add mimukit/skills --global --skill '*' -a claude-code -a codex -y

# --- retired tools -----------------------------------------------------------
# The CodeRabbit CLI and herdr are gone from the toolset. herdr was a mise tool,
# so `devaloy prune --apply` reclaims its payload. These are the files mise does
# not own: the CodeRabbit binary, its alias and its stored credential, and the
# agent-state hook scripts herdr wrote. link-shims drops the dangling links in
# /usr/local/bin on its next run. Safe to delete once every box has run it.
rm -f "${HOME}/.local/bin/coderabbit" "${HOME}/.local/bin/cr" \
  "${HOME}/.claude/hooks/herdr-agent-state.sh" "${HOME}/.codex/herdr-agent-state.sh"
rm -rf "${HOME}/.coderabbit"

# --- LazyVim ----------------------------------------------------------------
# The LazyVim config in config/nvim/, copied into the home volume. It is a
# vendored copy of mimukit/dotfiles:dot_config/nvim, so a fresh box gives the
# same editor as the laptop instead of upstream's blank starter.
#
# The copy is SEED-ONCE, and that is the whole reason it lives here rather than
# in entrypoint.sh's seed_config(). That helper is a merge copy that runs on
# every boot, which would overwrite your own lua/config and lua/plugins each
# redeploy. This block is guarded on the directory instead, so --force cannot
# blow away a config you have changed. Once seeded, ~/.config/nvim is yours: edit
# it on the box and it survives every `docker compose up --build`.
#
# To pull the repo copy back over it later, run devaloy-nvim-sync — it backs the
# current directory up first. To start over completely, delete ~/.config/nvim
# (plus the ~/.local/share/nvim, ~/.local/state/nvim and ~/.cache/nvim state
# directories) and run devaloy-update.
#
# Non-fatal, unlike the skills install. A box
# with no editor config still has vim from the apt list, and it is not worth
# costing the volume its revision marker.
#
# Skipped on a slim box: neovim is not in its toolset, so there is nothing to
# seed a config for and no `nvim` to run the first sync.
NVIM_CONFIG_SRC="/opt/devaloy/config/nvim"
if [ "${DEVALOY_SLIM}" = "true" ]; then
  echo "slim toolset: no neovim, so no LazyVim seed"
elif [ ! -d "${HOME}/.config/nvim" ]; then
  nvim_seeded=""
  if [ -d "${NVIM_CONFIG_SRC}" ]; then
    echo "seeding ~/.config/nvim from ${NVIM_CONFIG_SRC}"
    # The trailing /. copies the directory's contents, dotfiles included —
    # .neoconf.json and .gitignore are both part of the config.
    if mkdir -p "${HOME}/.config/nvim" &&
      cp -R "${NVIM_CONFIG_SRC}/." "${HOME}/.config/nvim/"; then
      nvim_seeded="yes"
    else
      echo "WARNING: the nvim config copy failed. Re-run devaloy-update." >&2
    fi
  else
    # An image built before config/nvim/ existed, running a newer copy of this
    # script from the home volume. Upstream's starter still beats no editor.
    echo "${NVIM_CONFIG_SRC} is missing — falling back to the LazyVim starter"
    if git clone --depth 1 https://github.com/LazyVim/starter "${HOME}/.config/nvim"; then
      # The starter's own git history is the starter's, not yours. Upstream's
      # install steps delete it so the directory is free to become your repo.
      rm -rf "${HOME}/.config/nvim/.git"
      nvim_seeded="yes"
    else
      echo "WARNING: the LazyVim starter clone failed. Re-run devaloy-update." >&2
    fi
  fi
  if [ -n "${nvim_seeded}" ]; then
    # Resolve the plugins now instead of on your first `nvim`. Over a phone
    # tether, a cold Lazy sync in the foreground is a minute of a blank screen.
    if ! nvim --headless "+Lazy! sync" +qa 2>&1 | tail -5; then
      echo "WARNING: the first Lazy sync failed — run it again inside nvim." >&2
    fi
  fi
else
  # shellcheck disable=SC2088  # the tilde is text for the reader, not a path.
  echo "~/.config/nvim exists, leaving it alone"
fi

# --- the Chromium binary (only when WITH_BROWSER=true) -----------------------
# Here rather than in the WITH_BROWSER block above because it needs the CLI
# that `mise install` has only just put on the shims path. `install-browser` is
# Playwright's own `install` command under an alias, and its behaviour is why
# there is no guard around it and no prune after it:
#
#   - It returns at once when the build it wants is already on the volume, so
#     an ordinary redeploy costs nothing. A hand-written "skip if the directory
#     exists" would be wrong: each @playwright/cli release wants its own Chromium
#     revision, so after a devaloy-update the directory exists AND a download is
#     needed.
#   - It removes builds that no installed Playwright links to, so the volume
#     does not grow by one Chromium per update.
#
# `chromium` is both builds, Chrome for Testing and the headless shell, and
# both are needed: with PLAYWRIGHT_MCP_BROWSER=chromium (see entrypoint.sh)
# Playwright launches the full build even headless, so `--only-shell` would
# leave a browser that cannot start. Measured on arm64: 982 MB in
# ~/.cache/ms-playwright (642 MB Chromium, 337 MB headless shell, 3 MB
# Playwright's ffmpeg), 330 s on a cold volume, 1 s when already present. It is
# the home volume, so it survives a redeploy.
#
# Fatal, like the skills install above: a half-downloaded browser must not
# write the marker below, and the next boot retries.
if [ "${WITH_BROWSER}" = "true" ]; then
  echo "installing the Playwright Chromium build"
  playwright-cli install-browser chromium
fi

# Written last, and only on success: a bootstrap that died halfway through must
# leave the volume behind the declared toolset so the next boot retries it.
mkdir -p "$(dirname "${MARKER}")"
printf '%s\n' "${MARKER_VALUE}" > "${MARKER}"

# After the marker, so a failed Android download does not make the next boot
# repeat the whole toolset.
if [ "${SKIP_ANDROID}" -eq 0 ]; then
  android_install
fi
