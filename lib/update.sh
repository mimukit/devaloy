#!/usr/bin/env bash
# devaloy: re-seed the managed dotfiles, then re-run the toolchain bootstrap.
#
# Boot-time bootstrap is gated on the toolset revision recorded in the home
# volume, so redeploys are predictable and never re-resolve versions under a
# live session. --force is what makes this the deliberate way to pick up changed
# pins or newer releases of the tools that track latest.
#
# The config seed in entrypoint.sh runs at container start only, so editing a
# file under config/ used to need a redeploy to test. This runs the same seed on
# a live box, which is what --config-only is for: the toolchain half takes
# minutes, and testing a one-line change to config/bin/usage should not.
#
# The seed also reinstalls the CLI itself when a clone is present, because
# devaloy and lib/ arrive through their own Dockerfile COPY rather than through
# config/. Without that, pulling a commit that changes lib/update.sh leaves the
# box answering with the old module and no way to fix it short of a rebuild.
#
# On a native VM (RUNTIME=native) it first pulls /opt/devaloy and reinstalls
# the CLI from it, which is that box's rebuild. See native_pull. On an Upstash
# Box (RUNTIME=upstash) it pulls /workspace/devaloy the same way, and restarts
# the T3 Code serve loop at the end. See upstash_pull and restart_upstash_t3.
#
# Usage:
#   devaloy update                 seed the config, then re-run the bootstrap
#   devaloy update --config-only   seed the config and stop, seconds not minutes
#   devaloy update --no-config     the old behaviour, toolchain only
#
# The toolchain half takes minutes and prints a lot, which is why the TUI exits
# before running it rather than paging it: a resolve that is still working looks
# identical to one that has hung when you cannot see it move.

UPDATE_DO_CONFIG=1
UPDATE_DO_TOOLCHAIN=1

update_args() {
  local arg
  for arg in "$@"; do
    case "${arg}" in
      --config-only) UPDATE_DO_TOOLCHAIN=0 ;;
      --no-config) UPDATE_DO_CONFIG=0 ;;
      -h | --help)
        sed -n '/^# Usage:/,/^$/p' "${DEVALOY_LIB}/update.sh" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
      *) die "update: unknown argument '${arg}'." ;;
    esac
  done
  [ "${UPDATE_DO_CONFIG}" -eq 1 ] || [ "${UPDATE_DO_TOOLCHAIN}" -eq 1 ] ||
    die "update: --config-only and --no-config together leave nothing to do."
}

# config_src — where the managed dotfiles are read from.
#
# /opt/devaloy/config is baked into the image by a Dockerfile COPY, so on a box
# where the repo is also cloned it is a snapshot of whatever was committed at
# build time. Prefer the clone, because the only reason to run this by hand is
# to test an edit that lives there. DEVALOY_CONFIG_SRC overrides both, for a
# clone somewhere other than the usual path.
config_src() {
  local candidate
  for candidate in \
    "${DEVALOY_CONFIG_SRC:-}" \
    "${HOME}/projects/devaloy/config" \
    /opt/devaloy/config; do
    [ -n "${candidate}" ] && [ -d "${candidate}" ] && printf '%s' "${candidate}" && return 0
  done
  return 1
}

# do_config_seed — the same copy entrypoint.sh runs at boot, on a live box.
#
# Keep this in step with the "managed dotfiles" block of entrypoint.sh. The copy
# MERGES rather than replaces, so files the repo does not ship are left alone:
# ~/.zshrc.local, credentials, session history, skills added by hand. config/nvim
# is not seeded here on purpose — it is seeded once and `devaloy nvim-sync` is
# the deliberate way to overwrite it. config/paseo and config/docker do not
# belong in /home/dev at all.
#
# config/mise is not here either: bootstrap-toolchain.sh seeds it, because the
# copy is not a plain copy — it applies the MISE_NODE_VERSION pin and prunes
# conf.d to the optional keys that are on.
# So `--config-only` leaves ~/.config/mise alone, and a changed tool list needs
# the toolchain half, which is the half that would install it anyway.
do_config_seed() {
  local src dest sub
  src="$(config_src)" || die "update: no config directory found to seed from."

  bash "${DEVALOY_LIB}/seed-agent-instructions.sh" "${src}" "${HOME}" ||
    die "update: could not seed shared agent instructions."
  cp -f "${src}/zsh/zshrc" "${HOME}/.zshrc"
  for sub in claude:.claude codex:.codex bin:.local/bin \
    claude/skills/devaloy-box:.codex/skills/devaloy-box; do
    dest="${HOME}/${sub#*:}"
    [ -d "${src}/${sub%%:*}" ] || continue
    mkdir -p "${dest}"
    cp -R "${src}/${sub%%:*}/." "${dest}/"
  done

  # Same removal entrypoint.sh makes: the delete guard is gone, and a merge copy
  # would otherwise leave the old scripts on the persistent volume forever,
  # unwired but on PATH.
  rm -f "${HOME}/.local/bin/agent-hook" "${HOME}/.local/bin/rm-guard"

  echo "devaloy: config seeded from ${src}"

  # The CLI itself is not under config/. A stale /usr/local/lib/devaloy is what
  # answers "update: takes no arguments" on a box that has pulled this commit,
  # so seeding config/ without this leaves half the box behind the clone.
  self_install "${src%/config}"
}

# self_install SRC_ROOT — reinstall the CLI, its modules and the two boot
# scripts from a clone, matching the Dockerfile COPY at lines 367 and 371.
#
# Only a clone has these; /opt/devaloy holds config/ alone, so a box without the
# repo skips this and keeps the image copy. The verb symlinks are left as they
# are, because they point at /usr/local/bin/devaloy by name and do not move.
#
# Non-fatal on failure: the config seed has already landed by this point, and
# reporting a working half is better than aborting over the other one.
self_install() {
  local root="$1"
  [ -f "${root}/devaloy" ] && [ -d "${root}/lib" ] || return 0

  if ! sudo -n true 2>/dev/null; then
    warn "update: cannot sudo, so /usr/local/bin/devaloy is unchanged."
    warn "update: run 'sudo cp ${root}/devaloy /usr/local/bin/devaloy' by hand."
    return 0
  fi

  # install_bin, not cp: this very script is /usr/local/bin/devaloy when the
  # installed copy is the one running, and bash reads a script as it goes. A cp
  # truncates the file under the running interpreter and it resumes into
  # whatever the new bytes say at that offset. A mv swaps the directory entry
  # instead, so the running process keeps reading the inode it started on.
  local script ok=1
  for script in devaloy bootstrap-toolchain.sh link-shims; do
    [ -f "${root}/${script}" ] || continue
    install_bin "${root}/${script}" "/usr/local/bin/${script}" || ok=0
  done
  for script in "${root}"/lib/*.sh; do
    [ -f "${script}" ] || continue
    install_bin "${script}" "/usr/local/lib/devaloy/$(basename "${script}")" 644 || ok=0
  done

  if [ "${ok}" -eq 1 ]; then
    echo "devaloy: cli reinstalled from ${root}"
  else
    warn "update: the cli reinstall failed, so /usr/local still holds the image copy."
  fi
}

# install_bin SRC DEST [MODE] — copy to a temp beside DEST, then rename over it.
install_bin() {
  local src="$1" dest="$2" mode="${3:-755}" tmp="$2.devaloy-new"
  sudo -n cp "${src}" "${tmp}" 2>/dev/null &&
    sudo -n chmod "${mode}" "${tmp}" 2>/dev/null &&
    sudo -n mv -f "${tmp}" "${dest}" 2>/dev/null && return 0
  sudo -n rm -f "${tmp}" 2>/dev/null
  return 1
}

# native_pull — on a native VM, move /opt/devaloy forward and reinstall the
# CLI from it, before the seed and the bootstrap.
#
# In the container the image is the release: /opt/devaloy holds config/ only,
# and a newer devaloy arrives with a rebuild. A native VM has no rebuild. The
# installer cloned the repo to /opt/devaloy, root-owned, so this is the
# rebuild's place: pull the branch the installer checked out, then let the
# installer's --cli-only mode copy devaloy, the two boot scripts and all of
# lib/ (steps included) to the paths it installed them to. One copy routine,
# owned by the installer, so the two cannot disagree on what goes where.
#
# dev has passwordless sudo, and `devaloy update` already runs as dev. A tag
# checks out detached, and a detached HEAD has nothing to pull from, so that
# case says so and moves on; re-running the installer with another
# DEVALOY_REF is how a tag install moves. A failed pull is a warning: the
# seed and the bootstrap below are still worth running on what is there.
native_pull() {
  local repo=/opt/devaloy
  if ! sudo -n true 2>/dev/null; then
    warn "update: cannot sudo, so ${repo} was not pulled."
    return 0
  fi
  if ! sudo -n git -C "${repo}" symbolic-ref -q HEAD >/dev/null 2>&1; then
    echo "devaloy: ${repo} is on a detached ref ($(sudo -n git -C "${repo}" describe --tags --always 2>/dev/null || echo unknown)),"
    echo "devaloy: most likely a tag, so there is nothing to pull. Re-run the native"
    echo "devaloy: installer with DEVALOY_REF=<branch or tag> to move it."
  elif ! sudo -n git -C "${repo}" pull --ff-only; then
    warn "update: 'git pull --ff-only' in ${repo} failed; installing the cli from what is there."
  fi
  sudo -n "${repo}/scripts/install-native.sh" --cli-only ||
    warn "update: the cli reinstall from ${repo} failed."
}

# upstash_pull — the Upstash twin of native_pull.
#
# The clone is /workspace/devaloy, owned by boxuser (who runs this), so git
# needs no sudo. The installer's --cli-only mode copies the CLI and lib/ to
# /usr/local, with its own `sudo -n`. That copy is on the overlay a reset
# throws away, and the next boot makes it again from the clone, so the clone
# is the thing this has to move.
upstash_pull() {
  local repo="${UPSTASH_REPO}"
  if ! git -C "${repo}" symbolic-ref -q HEAD >/dev/null 2>&1; then
    echo "devaloy: ${repo} is on a detached ref ($(git -C "${repo}" describe --tags --always 2>/dev/null || echo unknown)),"
    echo "devaloy: most likely a tag, so there is nothing to pull. Re-run the Upstash"
    echo "devaloy: installer with DEVALOY_REF=<branch or tag> to move it."
  elif ! git -C "${repo}" pull --ff-only; then
    warn "update: 'git pull --ff-only' in ${repo} failed; installing the cli from what is there."
  fi
  bash "${repo}/scripts/install-upstash.sh" --cli-only ||
    warn "update: the cli reinstall from ${repo} failed."
}

do_update() {
  update_args "$@"
  refuse_root update

  # Native and Upstash only, and not with --no-config, which keeps its promise
  # of the toolchain alone.
  if on_native && [ "${UPDATE_DO_CONFIG}" -eq 1 ]; then
    native_pull
  fi
  if on_upstash && [ "${UPDATE_DO_CONFIG}" -eq 1 ]; then
    upstash_pull
  fi

  if [ "${UPDATE_DO_CONFIG}" -eq 1 ]; then
    do_config_seed
  fi

  if [ "${UPDATE_DO_TOOLCHAIN}" -eq 0 ]; then
    echo "devaloy: config updated (~/.config/mise needs the toolchain half)."
    return 0
  fi

  # --force skips the toolset gate, so this re-runs the skills install too.
  # That is deliberate and it is the publish loop: push a skill to
  # mimukit/skills, run this, and it is on the box. It has to be `skills add`,
  # which the bootstrap runs — `skills update` only refreshes what is already
  # installed, so it would never notice a skill you authored yesterday.
  /usr/local/bin/bootstrap-toolchain.sh --force

  # `mise upgrade` installs the new version beside the old one and leaves the
  # old directory on the home volume forever. Prune drops every version no
  # tracked config asks for, which is the only thing reclaiming that disk. It
  # also drops a tool deleted from config.toml, and the reshim drops its shim.
  # Non-fatal: a failed prune costs disk, not a working toolchain.
  #
  # Before link-shims, so the mirror sees the pruned shim set and removes the
  # link of a tool that is gone.
  if ! "${HOME}/.local/bin/mise" prune --yes; then
    warn "update: mise prune failed, so old tool versions still hold disk."
  fi
  "${HOME}/.local/bin/mise" reshim || warn "update: mise reshim failed."

  # Refresh the /usr/local/bin mirror so anything newly installed (including
  # `npm i -g` tools) resolves for non-interactive sessions too — scp, rsync,
  # git-over-ssh and `ssh devaloy '<cmd>'`. This also picks up Claude Code and
  # Codex, which mise installs into the home volume like any other tool — so
  # upgrading them here persists across a redeploy.
  sudo DEV_HOME="${HOME}" /usr/local/bin/link-shims

  # An upgrade of gh breaks `git push` over HTTPS unless this runs. `gh auth
  # setup-git` records the helper as the absolute path of the gh binary it ran
  # as, which is the versioned mise install directory — and `mise prune` above
  # deletes exactly that directory once the new version lands. git then reports
  # "gh: not found" and falls back to asking for a username, which an
  # unattended agent cannot answer.
  #
  # Point every gh helper at /usr/local/bin/gh instead, the link-shims mirror
  # refreshed a line above: no version in the name, resolved at exec time. Only
  # entries that already hold a gh helper are rewritten, so the empty
  # `helper =` reset line setup-git writes first survives. entrypoint.sh does
  # the same after its setup-git call; this covers the gh upgrades that happen
  # between two boots.
  # shellcheck disable=SC2016  # $key belongs to the subshell, not to this one.
  if ! sh -c 'git config --global --get-regexp "^credential\..*\.helper$" 2>/dev/null |
    awk "/gh auth git-credential/ {print \$1}" | sort -u |
    while read -r key; do
      git config --global --replace-all "$key" \
        "!/usr/local/bin/gh auth git-credential" "git-credential"
    done'; then
    warn "update: could not repoint gh's git credential helper — 'git push'"
    warn "update: over HTTPS may now ask for a username. Run 'gh auth setup-git'."
  fi

  echo "devaloy: toolchain updated."

  # Last, because it can end this very session: a terminal or an agent turn
  # inside T3 Code is a child of the server, and the restart takes it down.
  if on_upstash; then
    restart_upstash_t3
  else
    restart_stale_t3
  fi
}

# restart_upstash_t3 — restart the T3 Code serve loop on an Upstash Box.
#
# Always, not only when t3 is stale as restart_stale_t3 does: the loop runs
# the copy of upstash-serve.sh that was on disk when it started, and the pull
# above can change that script as well as t3. A restart is the only way the
# box runs what it pulled.
#
# The restart runs detached, under setsid. On an Upstash Box `devaloy update`
# is most often typed in a T3 Code terminal, which is a child of the server.
# The stop closes that terminal, and the hangup would kill a restart that ran
# in the foreground between its stop and its start, which leaves no server.
# Detached, the restart finishes whatever happens to this session. Then this
# waits for a listener on the port, so a run that survives reports the result.
restart_upstash_t3() {
  local log="${UPSTASH_DIR}/logs/t3-restart.log" waited=0
  [ -r "${UPSTASH_SERVE}" ] || {
    warn "update: ${UPSTASH_SERVE} is missing, so the T3 Code server was not restarted."
    return 0
  }
  echo
  echo "devaloy update: restarting the T3 Code serve loop — every running turn is cancelled"
  mkdir -p "${UPSTASH_DIR}/logs"
  setsid nohup bash "${UPSTASH_SERVE}" t3 restart >>"${log}" 2>&1 </dev/null &
  # The stop waits up to 10s for the old server to let go of the port, so a
  # listener seen at once is most likely the old one. Wait for the loop's
  # pidfile to change first, then for the port.
  local old new
  old="$(cat "${UPSTASH_DIR}/run/t3.pid" 2>/dev/null || true)"
  while [ "${waited}" -lt 60 ]; do
    sleep 2
    waited=$((waited + 2))
    new="$(cat "${UPSTASH_DIR}/run/t3.pid" 2>/dev/null || true)"
    if [ -n "${new}" ] && [ "${new}" != "${old}" ] &&
      [ -n "$(ss -ltnH "sport = :${UPSTASH_T3_PORT}" 2>/dev/null)" ]; then
      echo "devaloy update: T3 Code server back up after ${waited}s (serve loop pid ${new})"
      return 0
    fi
  done
  warn "update: the T3 Code server has not come back after ${waited}s."
  warn "update: read ${log} and ${UPSTASH_DIR}/logs/t3.log."
  return 0
}

# restart_stale_t3 — restart the T3 Code server when it runs an older t3 than
# the one now on PATH.
#
# `mise upgrade` swaps the files, not the process. The server keeps the binary
# it started from, so without this the apps go on talking to the old version
# until the next container restart, and refuse it once they update themselves.
#
# /proc/<pid>/exe still runs after the prune above deletes the old version's
# directory, because it names the inode the process holds open. So
# `--version` on it reports the version the server is actually running, and
# a same-version update restarts nothing and cancels no turn.
restart_stale_t3() {
  local pid running installed
  pid="$(t3_pids | head -1)"
  [ -n "${pid}" ] || return 0
  installed="$(t3 --version 2>/dev/null)" || return 0
  running="$("/proc/${pid}/exe" --version 2>/dev/null || true)"
  [ "${running}" = "${installed}" ] && return 0

  echo
  echo "devaloy: the T3 Code server runs ${running:-an unknown version}, and PATH has ${installed}."
  restart_t3 update || warn "update: the T3 Code server still runs ${running:-the old version}."
}

# --- the toolchain view ---------------------------------------------------
#
# Two commands that both take minutes and both overwrite something, so they
# share a view and the `a` key routes on the row rather than the view. This is
# the one place a row's value field carries meaning. `do_nvim_sync` lives in
# nvim.sh; the view calls it from here because "update the toolchain" and
# "re-seed the editor config" are the same errand to the person typing it.
rows_tools() {
  emit_head 'toolchain' "toolset $(toolset_revision)"
  emit "$(printf '  🔼  %-22s %s%s%s' 'update the toolchain' "${DIM}" 'seed the config, re-resolve every pin, refresh the shims' "${RESET}")" 'update'
  emit "$(printf '  ⚡  %-22s %s%s%s' 'seed the config only' "${DIM}" 'copy config/ over ~ and reinstall the cli, no resolve' "${RESET}")" 'config'
  emit "$(printf '  📝  %-22s %s%s%s' 'sync the nvim config' "${DIM}" 'copy config/nvim over ~/.config/nvim, backed up' "${RESET}")" 'nvim'
  emit_hint "${DIM}the first and last take minutes and stream on the terminal${RESET}"
}

tools_apply() { # tools_apply <row value>
  case "$1" in
    update)
      if ! confirm \
        "devaloy update seeds config/ over your dotfiles, then re-runs" \
        "bootstrap-toolchain.sh --force. It re-resolves every pin, so tools" \
        "tracking latest may move. A T3 Code server on an older t3 restarts at" \
        "the end, which cancels its running turns. It takes several minutes" \
        "and prints as it goes."; then
        printf '\n  cancelled\n'
        sleep 1
        return 0
      fi
      run_raw do_update
      ;;
    config)
      if ! confirm \
        "devaloy update --config-only copies config/ over the matching files" \
        "in your home directory: .zshrc, ~/.claude, ~/.codex, ~/.local/bin," \
        "and reinstalls the devaloy CLI from the clone." \
        "It merges, so files the repo does not ship are left alone."; then
        printf '\n  cancelled\n'
        sleep 1
        return 0
      fi
      run_raw do_update --config-only
      ;;
    nvim)
      if ! confirm \
        "devaloy nvim-sync overwrites ~/.config/nvim with the repo copy." \
        "The current directory is moved to a timestamped .bak- first, so any" \
        "edits you made on this box are recoverable."; then
        printf '\n  cancelled\n'
        sleep 1
        return 0
      fi
      run_raw do_nvim_sync
      ;;
    *)
      printf '\n  that row does nothing\n'
      sleep 1
      ;;
  esac
}
