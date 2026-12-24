#!/usr/bin/env bash
# devaloy: what this box was built with, and what is broken.
#
# THE EXIT CODE IS THE POINT. An agent or a hook calling this needs to tell
# "you did not build Docker" from "dockerd died", and those are the same
# observation — `docker info` fails — with opposite meanings. So this reads
# /opt/devaloy/build-flags first and judges the probe against it:
#
#   built in + working   ok, exit 0
#   built in + failing   BROKEN, exit 1
#   not built in         off, exit 0. Not a fault. A minimal box is correct.
#
# That is the distinction CLAUDE.md keeps making in prose ("say so rather than
# trying to install Docker"), written down once where a script can branch on it.
#
# WITH_PASEO, WITH_T3CODE and the runtime half of WITH_DOCKER are not in the
# flags file on purpose. They are runtime variables that `docker compose up -d`
# can flip without a rebuild, so an image-baked answer would be wrong; they come
# from the runtime flags file entrypoint.sh writes.
#
# On a native VM (RUNTIME=native, see devaloy_runtime in common.sh) there is no
# entrypoint and no image. The daemons are systemd units there, so the docker,
# Paseo and T3 Code rows read the unit state instead, and two more rows check
# the units every native box has: tailscaled and the devaloy-boot oneshot.
#
# On an Upstash Box (RUNTIME=upstash) there is neither systemd nor Docker. The
# Upstash init command runs the boot, and the boot starts the serve loops, so
# the rows read what those leave on /workspace: the boot-status file, the
# loops' pidfiles and the listener on :3773.

DOCTOR_FAILURES=0

# Every row is one of ok / broken / off, and only `broken` moves the exit code.
# An Upstash Box adds warn, for a reading that is fine now and will not stay
# fine (free space on /workspace); it does not move the exit code either.
doctor_rows=()

doctor_row() { # doctor_row <state> <label> <detail>
  doctor_rows+=("$1"$'\t'"$2"$'\t'"$3")
  [ "$1" = "broken" ] && DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
  return 0
}

doctor_gated() { # doctor_gated <flag> <label> <probe command...>
  # A capability behind a build flag. Absent by flag is fine; absent despite the
  # flag is a fault.
  local flag="$1" label="$2"
  shift 2
  case "$(build_flag "${flag}")" in
    false) doctor_row off "${label}" "not built with ${flag}" ;;
    true)
      if "$@" >/dev/null 2>&1; then
        doctor_row ok "${label}" "up"
      else
        doctor_row broken "${label}" "${flag}=true but the probe failed"
      fi
      ;;
    *)
      # An image built before build-flags existed. Report the probe, but never
      # fail on it: there is no way to know what was asked for.
      if "$@" >/dev/null 2>&1; then
        doctor_row ok "${label}" "up (build flags unknown)"
      else
        doctor_row off "${label}" "absent (build flags unknown — rebuild to record them)"
      fi
      ;;
  esac
}

browser_up() {
  dpkg -s libnss3 >/dev/null 2>&1
}

# The Android emulator (WITH_ANDROID). Not doctor_gated: the key is read from
# runtime-flags, where the boot writes the applied value (false on a VM, an
# Upstash Box or a host that is not x86_64), and an image built before the key
# has no WITH_ANDROID line in build-flags. The detail names the first part that
# fails, because each has a different fix: a rebuild, the host's /dev/kvm, or a
# rerun of the bootstrap.
doctor_android() {
  local sdk="${ANDROID_HOME:-${HOME}/.local/share/android-sdk}" accel
  local lock="${HOME}/.local/share/mise/.devaloy-android.lock"
  if [ "$(runtime_flag WITH_ANDROID)" != "true" ]; then
    doctor_row off 'android emulator' 'WITH_ANDROID is off'
  elif [ "$(build_flag WITH_ANDROID)" != "true" ]; then
    doctor_row broken 'android emulator' 'WITH_ANDROID=true but the image has no emulator libraries, so rebuild with --build'
  elif [ ! -e /dev/kvm ]; then
    doctor_row broken 'android emulator' 'no /dev/kvm, so start the box with docker-compose.kvm.yml'
  elif [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
    doctor_row broken 'android emulator' "cannot open /dev/kvm ($(stat -c '%A %U:%G' /dev/kvm)), so set mode 0666 on the host"
  elif [ -e "${lock}" ] && ! flock -n "${lock}" true; then
    # bootstrap-toolchain.sh holds the lock while it installs.
    doctor_row broken 'android emulator' 'the SDK install is still running, so check again in a few minutes'
  elif ! "${sdk}/platform-tools/adb" version >/dev/null 2>&1 ||
    [ ! -x "${sdk}/emulator/emulator" ]; then
    doctor_row broken 'android emulator' "no SDK in ${sdk}, so run devaloy update"
  elif ! accel="$("${sdk}/emulator/emulator" -accel-check 2>&1)"; then
    # The output is `accel:`, a number, the reason, then `accel`.
    doctor_row broken 'android emulator' "emulator -accel-check failed: $(printf '%s\n' "${accel}" |
      grep -vE '^(accel:?|[0-9]+)$' | head -n 1)"
  elif ! maestro --version >/dev/null 2>&1; then
    doctor_row broken 'android emulator' 'maestro does not run, so run devaloy update'
  else
    doctor_row ok 'android emulator' "KVM ok, maestro $(maestro --version 2>/dev/null | tail -n 1), $(android_pool_summary)"
  fi
}

# --- native units -----------------------------------------------------------
#
# On a native VM the work the entrypoint does in a container belongs to systemd
# units, so the unit state is the thing to judge. A container has no systemd at
# all, which is why none of this runs there.
#
# One row per unit, and the detail names the unit and what is wrong with it
# (not installed, failed, inactive, never ran), so the fix is to read that
# unit's journal and not to guess which of five it was. A box with no systemd
# reachable (this check run with RUNTIME=native inside a container, or a VM
# booted without systemd) reports every unit as missing and says why, rather
# than failing on a container path.
DOCTOR_UNIT_TIMEOUT=5

unit_props() { # unit_props <unit> — prints Key=Value lines, or fails
  command -v systemctl >/dev/null 2>&1 || return 2
  timeout "${DOCTOR_UNIT_TIMEOUT}" systemctl show \
    -p LoadState -p ActiveState -p SubState -p Result \
    -p ExecMainStartTimestampMonotonic "$1" 2>/dev/null
}

unit_prop() { # unit_prop <props> <key>
  printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1
}

doctor_unit() { # doctor_unit <label> <unit> [oneshot]
  local label="$1" unit="$2" kind="${3:-service}" props rc=0
  local load active sub result started
  props="$(unit_props "${unit}")" || rc=$?
  if [ "${rc}" -eq 2 ]; then
    doctor_row broken "${label}" "${unit} missing: systemctl is not on PATH"
    return 0
  fi
  if [ "${rc}" -ne 0 ] || [ -z "${props}" ]; then
    doctor_row broken "${label}" "${unit} missing: systemd is not running on this box"
    return 0
  fi
  load="$(unit_prop "${props}" LoadState)"
  active="$(unit_prop "${props}" ActiveState)"
  sub="$(unit_prop "${props}" SubState)"
  result="$(unit_prop "${props}" Result)"
  started="$(unit_prop "${props}" ExecMainStartTimestampMonotonic)"

  if [ "${load}" != "loaded" ]; then
    doctor_row broken "${label}" "${unit} missing (LoadState=${load:-unknown})"
    return 0
  fi

  if [ "${kind}" = "oneshot" ]; then
    # devaloy-boot runs once per boot and exits. Success is "it ran, and its
    # last run exited 0"; whether it stays active afterwards depends on
    # RemainAfterExit, so ActiveState alone cannot judge it. A run in progress
    # is the cold-volume toolchain bootstrap, which takes minutes, and is not a
    # fault yet.
    if [ "${active}" = "activating" ]; then
      doctor_row off "${label}" "${unit} still running — journalctl -u ${unit}"
    elif [ "${result}" != "success" ]; then
      doctor_row broken "${label}" "${unit} failed (Result=${result:-unknown}) — journalctl -u ${unit}"
    elif [ "${started:-0}" = "0" ]; then
      doctor_row broken "${label}" "${unit} has not run since boot"
    else
      doctor_row ok "${label}" "${unit} ran and succeeded"
    fi
    return 0
  fi

  if [ "${active}" = "active" ]; then
    doctor_row ok "${label}" "${unit} active (${sub:-running})"
  elif [ "${active}" = "failed" ]; then
    doctor_row broken "${label}" "${unit} failed (Result=${result:-unknown}) — journalctl -u ${unit}"
  else
    doctor_row broken "${label}" "${unit} is ${active:-unknown} — journalctl -u ${unit}"
  fi
}

# The native half of doctor_collect: the units the installer puts on the VM.
# tailscaled and devaloy-boot are always there. Docker, Paseo and T3 Code are
# there only when their flag is on, and a flag that is off is a row marked off,
# exactly as in the container. The flags come from runtime-flags (written by
# devaloy-boot on every boot from /etc/devaloy/env), with the environment
# winning, the same rule the container rows use.
doctor_collect_native_units() {
  doctor_unit 'tailscaled' tailscaled.service
  doctor_unit 'devaloy-boot' devaloy-boot.service oneshot

  if [ "$(runtime_flag WITH_DOCKER)" = "true" ]; then
    doctor_unit 'docker daemon' docker.service
  else
    doctor_row off 'docker daemon' 'WITH_DOCKER is off'
  fi
  if [ "$(runtime_flag WITH_PASEO)" = "true" ]; then
    doctor_unit 'paseo daemon' devaloy-paseo.service
  else
    doctor_row off 'paseo daemon' 'WITH_PASEO is off'
  fi
  if [ "$(runtime_flag WITH_T3CODE)" = "true" ]; then
    doctor_unit 't3 server' devaloy-t3code.service
  else
    doctor_row off 't3 server' 'WITH_T3CODE is off'
  fi
}

# --- the Upstash Box ------------------------------------------------------
#
# The boot writes ${UPSTASH_DIR}/boot-status from its EXIT trap, as
# `ok <time>` or `failed <step> <time>`, and holds a lock on run/boot.lock
# while it runs. The serve loops write their own PID to run/<name>.pid. A
# pause or a reset leaves a pidfile that names a dead PID or someone else's,
# so a PID counts only when its command line is the loop's, the same test
# upstash-serve.sh makes before it starts a second loop.
upstash_loop_pid() { # upstash_loop_pid <t3|tailscaled>
  local pid cmd
  pid="$(cat "${UPSTASH_DIR}/run/$1.pid" 2>/dev/null || true)"
  case "${pid}" in '' | *[!0-9]*) return 0 ;; esac
  cmd="$(tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null || true)"
  case "${cmd}" in
    *"upstash-serve.sh $1 loop"*) printf '%s' "${pid}" ;;
  esac
}

upstash_listening() { # upstash_listening <port>
  [ -n "$(ss -ltnH "sport = :$1" 2>/dev/null)" ]
}

# True while a boot holds the lock. A boot after a reset reinstalls the apt
# overlay and can take minutes, and its boot-status is the last boot's.
upstash_boot_running() {
  local lock="${UPSTASH_DIR}/run/boot.lock"
  [ -r "${lock}" ] || return 1
  ! flock -n "${lock}" true 2>/dev/null
}

# WITH_TAILSCALE is not in runtime-flags: the boot reads it from the env file
# and it decides only what the boot does. The environment wins, as in
# runtime_flag. The file values are written in double quotes.
upstash_flag() { # upstash_flag <key> [default]
  local v
  v="$(printenv "$1" 2>/dev/null || true)"
  [ -n "${v}" ] || v="$(sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" \
    "${UPSTASH_DIR}/env" 2>/dev/null | tail -1 | tr -d "\"'")"
  printf '%s' "${v:-${2-false}}"
}

# Tailscale on this runtime: on, off, or nokey. It defaults to on (Part 2 of
# plan 0016). nokey is the boot's own rule (ts_node_known in upstash-boot.sh):
# on, with no TS_AUTHKEY and a node that never logged in, so the boot left it
# off for this start. The state file is root's, hence sudo -n.
upstash_tailscale() {
  if [ "$(upstash_flag WITH_TAILSCALE true)" != "true" ]; then
    printf 'off'
  elif [ -z "$(upstash_flag TS_AUTHKEY '')" ] &&
       ! sudo -n grep -qs '"_current-profile"' "${UPSTASH_DIR}/tailscale/tailscaled.state"; then
    printf 'nokey'
  else
    printf 'on'
  fi
}

doctor_collect_upstash() {
  local status state step pid avail
  status="$(head -1 "${UPSTASH_DIR}/boot-status" 2>/dev/null || true)"
  if upstash_boot_running; then
    doctor_row off 'devaloy boot' "still running, log in ${UPSTASH_DIR}/logs/boot.log"
  else
    state="${status%% *}"
    case "${state}" in
      ok) doctor_row ok 'devaloy boot' "ran and succeeded (${status#ok })" ;;
      failed)
        step="$(printf '%s' "${status}" | awk '{print $2}')"
        doctor_row broken 'devaloy boot' "failed at step ${step}, read ${UPSTASH_DIR}/logs/boot.log"
        ;;
      *) doctor_row broken 'devaloy boot' "has not run: no ${UPSTASH_DIR}/boot-status" ;;
    esac
  fi

  # The init command lives in the Upstash console or the SDK, and the box
  # cannot read it back without the API key. What the box can check is that
  # the path it names is there, since a reset keeps only /workspace.
  if [ -r "${UPSTASH_REPO}/lib/steps/upstash-boot.sh" ]; then
    doctor_row ok 'init command' "${UPSTASH_REPO}/lib/steps/upstash-boot.sh is present"
  else
    doctor_row broken 'init command' "${UPSTASH_REPO}/lib/steps/upstash-boot.sh is missing, so the next start runs no boot"
  fi

  # Both halves: the loop is what restarts the server, the listener is what
  # the preview URL reaches. A listener with no loop answers now and stays
  # down after its next crash.
  pid="$(upstash_loop_pid t3)"
  if upstash_listening "${UPSTASH_T3_PORT}"; then
    if [ -n "${pid}" ]; then
      doctor_row ok 't3 server' "listening on :${UPSTASH_T3_PORT}, serve loop pid ${pid}"
    else
      doctor_row broken 't3 server' "listening on :${UPSTASH_T3_PORT}, but no serve loop restarts it (upstash-serve.sh t3 restart)"
    fi
  elif [ -n "${pid}" ]; then
    doctor_row broken 't3 server' "serve loop pid ${pid} runs, but nothing listens on :${UPSTASH_T3_PORT}, read ${UPSTASH_DIR}/logs/t3.log"
  else
    doctor_row broken 't3 server' "no serve loop and nothing on :${UPSTASH_T3_PORT}, so run bash ${UPSTASH_SERVE} t3 start"
  fi

  case "$(upstash_tailscale)" in
    on)
      pid="$(upstash_loop_pid tailscaled)"
      if [ -n "${pid}" ]; then
        doctor_row ok 'tailscaled' "userspace networking, loop pid ${pid}"
      else
        doctor_row broken 'tailscaled' "Tailscale is on but no loop runs, read ${UPSTASH_DIR}/logs/tailscaled.log"
      fi
      ;;
    nokey)
      doctor_row warn 'tailscaled' "off: no TS_AUTHKEY; add TS_AUTHKEY=\"tskey-auth-...\" to ${UPSTASH_DIR}/env and run bash ${UPSTASH_REPO}/lib/steps/upstash-boot.sh"
      ;;
    *)
      doctor_row off 'tailscaled' 'WITH_TAILSCALE is false, so the preview URL is the way in'
      ;;
  esac

  # 1G, the floor the plan's Disk rule names. Under it a mise upgrade or a
  # clone can fill the disk, and /workspace is the one that holds the home.
  avail="$(df -Pk "${UPSTASH_WORKSPACE}" 2>/dev/null | awk 'NR == 2 {print $4}')"
  if [ -z "${avail}" ]; then
    doctor_row broken 'workspace disk' "${UPSTASH_WORKSPACE} is not readable"
  elif [ "${avail}" -lt $((1024 * 1024)) ]; then
    doctor_row warn 'workspace disk' "$((avail / 1024)) MiB free on ${UPSTASH_WORKSPACE}, under 1G, so run devaloy clean"
  else
    doctor_row ok 'workspace disk' "$((avail / 1024 / 1024)) GiB free on ${UPSTASH_WORKSPACE}"
  fi
}

doctor_t3_push() {
  # Phone push for T3 Code goes through the T3 Connect relay only. Pairing over
  # the tailnet does not register the box with it, and the link needs a human
  # sign-in, so the boot cannot make it. This row reads the server's secret
  # files directly, the same files `t3 connect status` reads, because that
  # command takes about three seconds. Not linked is off: push is opt-in. Asked
  # for and not provisioned is broken, since the phone then stays silent.
  local dir="${T3CODE_HOME:-${HOME}/.t3}/userdata/secrets"
  if [ -f "${dir}/cloud-link-revoked.bin" ]; then
    doctor_row broken 't3 push' 'T3 Connect revoked the link, so run t3 connect link --publish-only --headless'
  elif [ ! -f "${dir}/cloud-linked-user-id.bin" ]; then
    if [ -f "${dir}/cloud-cli-desired-link.bin" ]; then
      doctor_row broken 't3 push' 'link authorized but not provisioned, so restart with devaloy ram --t3 --apply'
    else
      doctor_row off 't3 push' 'no T3 Connect link, so phones get no push (t3 connect link --publish-only --headless)'
    fi
  elif [ "$(cat "${dir}/cloud-publish-agent-activity.bin" 2>/dev/null)" != "true" ]; then
    doctor_row off 't3 push' 'publishing is off, so run t3 connect publish'
  else
    doctor_row ok 't3 push' 'linked to T3 Connect, publishing agent activity'
  fi
}

modules_present() {
  # The other half of the loader's hard fail: the loader proves the modules were
  # there at start, and this reports it as a row so a partial COPY is visible
  # rather than inferred from a missing verb.
  local m missing=0
  for m in ${DEVALOY_MODULES}; do
    [ -r "${DEVALOY_LIB}/${m}" ] || missing=$((missing + 1))
  done
  [ "${missing}" -eq 0 ]
}

doctor_db_forward() {
  # The development database forward (DEVALOY_DB_UPSTREAM). Two probes, because
  # socat accepts a client on the loopback even while the upstream is down: the
  # listener alone would report a dead database as up.
  local upstream port host uport
  upstream="$(runtime_flag DEVALOY_DB_UPSTREAM)"
  if [ "${upstream}" = "false" ]; then
    doctor_row off 'db forward' 'DEVALOY_DB_UPSTREAM is not set'
    return 0
  fi
  port="$(runtime_flag DEVALOY_DB_PORT)"
  [ "${port}" != "false" ] || port=5435
  host="${upstream%:*}"
  uport="${upstream##*:}"
  if ! timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/${port}" 2>/dev/null; then
    doctor_row broken 'db forward' "nothing listens on 127.0.0.1:${port}; see /var/log/devaloy-db-forward.log"
  elif ! timeout 3 bash -c "exec 3<>/dev/tcp/${host}/${uport}" 2>/dev/null; then
    doctor_row broken 'db forward' "127.0.0.1:${port} is up, but ${upstream} does not answer"
  else
    doctor_row ok 'db forward' "127.0.0.1:${port} -> ${upstream}"
  fi
}

doctor_claude_usage() {
  # The Claude usage proxy (WITH_T3CODE_PROXY_CLAUDE_USAGE). A listener is not
  # enough: T3 blanks its Claude group on any answer it cannot read, and says
  # nothing. So this makes the two calls T3 makes, with the key T3 holds, and
  # judges the shapes. Then the T3 side: the settings entry that points T3 at
  # the hub. The warnings ask for a look: a T3 version the contract was not
  # checked against, and a T3 that called a path the hub does not know.
  local reason port base file key log entry out code body tested v warns=()
  reason="$(claude_usage_off_reason)"
  if [ -n "${reason}" ]; then
    doctor_row off 'claude usage' "${reason}"
    return 0
  fi
  port="$(claude_usage_port)"
  base="http://127.0.0.1:${port}/v0/management"
  log="$(claude_usage_log)"
  if ! claude_usage_listening; then
    doctor_row broken 'claude usage' "nothing listens on 127.0.0.1:${port}; see ${log}"
    return 0
  fi

  # shellcheck disable=SC2016  # $id is a jq variable.
  entry="$(jq -r --arg id "$(claude_usage_const T3_CLAUDE_USAGE_ID devaloy-claude-usage)" --arg url "http://127.0.0.1:${port}" '
    .usageLimitSources[$id]? as $e
    | if $e == null then "is missing"
      elif $e.kind != "cliproxy" then "has kind \($e.kind), not cliproxy"
      elif $e.enabled != true then "is disabled"
      elif $e.url != $url then "has url \($e.url), not \($url)"
      else "ok" end' \
    "${T3CODE_HOME:-${HOME}/.t3}/userdata/settings.json" 2>/dev/null || true)"
  if [ "${entry}" != "ok" ]; then
    doctor_row broken 'claude usage' "T3 entry devaloy-claude-usage ${entry:-is unreadable}; restart the container to rewrite it"
    return 0
  fi

  # The key goes to curl on stdin (-H @-), so it never shows in a process list.
  file="$(claude_usage_const T3_CLAUDE_USAGE_KEY "${HOME}/.config/t3-claude-usage-proxy/key")"
  key="$(cat -- "${file}" 2>/dev/null || true)"
  if [ -z "${key}" ]; then
    doctor_row broken 'claude usage' "no key in ${file}; restart the container to create it"
    return 0
  fi
  out="$(printf 'Authorization: Bearer %s\n' "${key}" |
    curl -sS --max-time 5 -H @- -w '\n%{http_code}' "${base}/auth-files" 2>/dev/null || true)"
  code="${out##*$'\n'}"
  body="${out%$'\n'*}"
  if [ "${code}" != "200" ] ||
     ! printf '%s' "${body}" | jq -e '.files | any(.provider == "claude")' >/dev/null 2>&1; then
    doctor_row broken 'claude usage' "GET auth-files failed (HTTP ${code:-none}, or no claude file); see ${log}"
    return 0
  fi
  out="$(printf 'Authorization: Bearer %s\n' "${key}" |
    curl -sS --max-time 5 -H @- -H 'Content-Type: application/json' -w '\n%{http_code}' \
      --data '{"auth_index":"0","method":"GET","url":"https://api.anthropic.com/api/oauth/usage","header":{}}' \
      "${base}/api-call" 2>/dev/null || true)"
  code="${out##*$'\n'}"
  body="${out%$'\n'*}"
  code="$(printf '%s' "${body}" | jq -r --arg http "${code}" '
    if $http != "200" then "HTTP \($http)"
    elif .status_code != 200 then "status_code \(.status_code)"
    elif ((.body | fromjson? // {}) | [.five_hour.utilization?, .seven_day.utilization?]
          | any(type == "number")) then "ok"
    else "a body with no utilization" end' 2>/dev/null || true)"
  if [ "${code}" != "ok" ]; then
    doctor_row broken 'claude usage' "POST api-call answered ${code:-no JSON}; see ${log}"
    return 0
  fi

  tested="$(claude_usage_const T3_CLAUDE_USAGE_TESTED 0.1.13)"
  v="$(timeout 5 t3 --version 2>/dev/null | head -1 || true)"
  v="${v#t3 }"
  v="${v#v}"
  if [ -n "${v}" ] && [ "${v}" != "${tested}" ]; then
    warns+=("T3 ${v} is untested with the usage proxy (tested ${tested}); check the Limits modal")
  fi
  # A 404 since the hub last started: T3 asked for a path the hub does not
  # answer. doctor's own calls above never 404.
  if [ -r "${log}" ] && [ "$(awk '/ listening on /{n=0} / 404 /{n++} END{print n+0}' "${log}")" -gt 0 ]; then
    warns+=("T3 called unknown proxy paths; the cliproxy contract may have changed")
  fi
  if [ "${#warns[@]}" -gt 0 ]; then
    v="$(printf '%s; ' "${warns[@]}")"
    doctor_row warn 'claude usage' "${v%; }"
    return 0
  fi
  doctor_row ok 'claude usage' "$(claude_usage_reading)"
}

doctor_collect() {
  DOCTOR_FAILURES=0
  doctor_rows=()

  if on_native; then
    doctor_collect_native_units
  elif on_upstash; then
    doctor_collect_upstash
  else
    doctor_gated WITH_DOCKER 'docker daemon' docker info
  fi
  doctor_gated WITH_BROWSER 'browser capture' browser_up
  doctor_android
  # Rex, from the runtime flags. Only the package is checked: a client that
  # finds no server starts one, so a missing server is not a fault.
  if [ "$(runtime_flag WITH_REX)" != "true" ]; then
    doctor_row off 'rex' 'WITH_REX is off'
  elif [ -x /usr/bin/rex ]; then
    doctor_row ok 'rex' "$(/usr/bin/rex version 2>/dev/null | head -n 1)"
  else
    doctor_row broken 'rex' 'WITH_REX=true but rex is not installed, so rebuild or re-run the installer'
  fi
  # A native VM and an Upstash Box run no forward; see lib/steps/db-forward.sh.
  if ! on_native && ! on_upstash; then
    doctor_db_forward
  fi

  # Paseo, from the runtime flags rather than the build flags, and the running
  # daemon outranks the key. An old container with no runtime flags file reads
  # the key as false, and reporting a daemon that is plainly up as "off" would
  # be a lie the missing file happens to tell. On a VM the unit row above has
  # already judged the daemon, so only the CLI row below is added there. An
  # Upstash Box has WITH_PASEO fixed off, so it gets no Paseo row at all.
  if on_native || on_upstash; then
    :
  elif [ -n "$(paseo_pids)" ]; then
    doctor_row ok 'paseo daemon' 'up'
  elif [ "$(runtime_flag WITH_PASEO)" = "true" ]; then
    doctor_row broken 'paseo daemon' 'WITH_PASEO=true but no daemon is running'
  else
    doctor_row off 'paseo daemon' 'not running, and WITH_PASEO is off'
  fi

  # The CLI, on its own row, because it fails apart from the daemon. A pruned
  # install leaves the running daemon untouched, since node holds the deleted
  # files open, while every `paseo` command on the box reports it is not
  # installed. One row for the pair would report that box as healthy.
  if [ "$(runtime_flag WITH_PASEO)" = "true" ] || [ -n "$(paseo_pids)" ]; then
    if command -v paseo >/dev/null 2>&1; then
      doctor_row ok 'paseo cli' "$(command -v paseo)"
    else
      doctor_row broken 'paseo cli' 'missing from PATH, so run devaloy update'
    fi
  fi

  # The T3 Code server, by the same rules as the Paseo rows above: a running
  # server outranks the key, and the CLI gets its own row because a pruned
  # install leaves a running server untouched. On a VM the unit row has
  # already judged the server, and on an Upstash Box the serve loop row has.
  if on_native || on_upstash; then
    :
  elif [ -n "$(t3_pids)" ]; then
    doctor_row ok 't3 server' 'up'
  elif [ "$(runtime_flag WITH_T3CODE)" = "true" ]; then
    doctor_row broken 't3 server' 'WITH_T3CODE=true but no server is running'
  else
    doctor_row off 't3 server' 'not running, and WITH_T3CODE is off'
  fi
  if [ "$(runtime_flag WITH_T3CODE)" = "true" ] || [ -n "$(t3_pids)" ]; then
    if command -v t3 >/dev/null 2>&1; then
      doctor_row ok 't3 cli' "$(command -v t3)"
    else
      doctor_row broken 't3 cli' 'missing from PATH, so run devaloy update'
    fi
    doctor_t3_push
  fi
  # Container only: no native or Upstash boot starts the proxy yet.
  if ! on_native && ! on_upstash; then
    doctor_claude_usage
  fi

  # Things that are always meant to be here, so absent is always a fault.
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    doctor_row ok 'github auth' 'GITHUB_TOKEN is set — do not run gh auth login'
  else
    doctor_row off 'github auth' 'GITHUB_TOKEN is unset; gh may need its own login'
  fi

  # On an Upstash Box with Tailscale off or waiting for a key, the preview URL
  # is the way in, and the tailscaled row above already says why.
  if on_upstash && [ "$(upstash_tailscale)" != "on" ]; then
    :
  elif tailscale status >/dev/null 2>&1; then
    doctor_row ok 'tailscale' "$(tailscale status 2>/dev/null | head -1 | awk '{print $2}')"
  elif on_upstash; then
    doctor_row broken 'tailscale' 'Tailscale is on but the node is not on the tailnet'
  else
    doctor_row broken 'tailscale' 'not reachable — this is the only way into the box'
  fi

  if [ -d "${HOME}/.local/share/mise/shims" ]; then
    local linked
    linked="$(find /usr/local/bin -maxdepth 1 -type l 2>/dev/null | wc -l | tr -d ' ')"
    doctor_row ok 'mise shims' "${linked} tool(s) mirrored into /usr/local/bin"
  else
    doctor_row broken 'mise shims' 'no shim directory — run devaloy update'
  fi

  if fzf_version_ok; then
    doctor_row ok 'fzf' "$(fzf --version 2>/dev/null | awk '{print $1}') — the TUI runs"
  else
    doctor_row broken 'fzf' "$(fzf --version 2>/dev/null | awk '{print $1}' || echo absent), below 0.${FZF_FLOOR_MINOR} — run devaloy update"
  fi

  local count
  # Unquoted on purpose: one line per module name.
  # shellcheck disable=SC2086
  count="$(printf '%s\n' ${DEVALOY_MODULES} | wc -l | tr -d ' ')"
  if modules_present; then
    doctor_row ok 'devaloy modules' "${count} of ${count} present in ${DEVALOY_LIB}"
  else
    doctor_row broken 'devaloy modules' "a module is missing from ${DEVALOY_LIB}"
  fi
}

doctor_icon() {
  case "$1" in
    ok) printf '%s✓%s' "${GREEN}" "${RESET}" ;;
    broken) printf '%s✗%s' "${RED}" "${RESET}" ;;
    warn) printf '%s!%s' "${YELLOW}" "${RESET}" ;;
    *) printf '%s·%s' "${DIM}" "${RESET}" ;;
  esac
}

rows_doctor() {
  doctor_collect
  local r state label detail
  emit_head 'capabilities' "$(devaloy_runtime), checked at $(now_stamp)"
  for r in "${doctor_rows[@]}"; do
    state="${r%%$'\t'*}"
    label="$(printf '%s' "${r}" | cut -f2)"
    detail="$(printf '%s' "${r}" | cut -f3)"
    emit_row "$(doctor_icon "${state}")" "${label}" "${detail}"
  done
  if [ "${DOCTOR_FAILURES}" -eq 0 ]; then
    emit_hint "${GREEN}nothing broken${RESET}${DIM} — a row marked · is off by design${RESET}"
  else
    emit_hint "${RED}${DOCTOR_FAILURES} broken${RESET}${DIM} — built in, but not working${RESET}"
  fi
}

doctor_report() {
  do_doctor || true
}

do_doctor() {
  doctor_collect
  local r state label detail
  printf 'devaloy doctor: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
  # The runtime decides which checks ran (entrypoint processes or systemd
  # units), so it heads the report: a reader comparing two boxes sees first
  # whether the rows below can be compared at all.
  printf 'runtime: %s\n\n' "$(devaloy_runtime)"
  for r in "${doctor_rows[@]}"; do
    state="${r%%$'\t'*}"
    label="$(printf '%s' "${r}" | cut -f2)"
    detail="$(printf '%s' "${r}" | cut -f3)"
    printf '  %s  %-18s %s\n' "$(doctor_icon "${state}")" "${label}" "${detail}"
  done
  printf '\n'
  if [ "${DOCTOR_FAILURES}" -eq 0 ]; then
    printf 'devaloy doctor: nothing broken. A row marked · is off by design.\n'
    return 0
  fi
  printf 'devaloy doctor: %s capability(ies) built in but not working.\n' "${DOCTOR_FAILURES}"
  return 1
}

# --- health ---------------------------------------------------------------
#
# The Docker HEALTHCHECK in the Dockerfile runs this, and it answers one
# question: can you get into the box? Doctor answers a wider one, and that is
# why this is not `doctor`. A healthcheck exec runs as root with HOME=/root, so
# doctor's mise-shims row would fail on every box, and a failed toolchain
# bootstrap leaves the box reachable and repairable with `devaloy update`.
# Paseo and T3 Code stay out for the same reason: either can die while SSH
# still works, and doctor reports them.
#
# Two probes, each bounded, because a hung probe should fail by name rather
# than as an anonymous healthcheck timeout:
#
#   tailscale   BackendState is Running. Not .Health or .Self.Online, which
#               flap during a DERP or control-plane outage while existing
#               connections keep working.
#   docker      `docker info` answers, but only where the entrypoint starts
#               dockerd: the runtime key is on and the binary is in the image.
#               Everywhere else the probe is skipped, not failed.
#
# Quiet on success, one line per failure on stderr, exit 0 or 1. Docker keeps
# that output in .State.Health.Log, so the line has to name the fault.
#
# On a native VM nothing runs this as a healthcheck, but the question is the
# same and so is the tailscale probe. What changes is who keeps the daemons up:
# systemd, not the entrypoint. So the native path asks systemd whether the
# units are active (tailscaled always, docker when WITH_DOCKER=true) instead of
# looking for /usr/bin/dockerd, which the container check uses to tell an image
# with Docker from one without.
HEALTH_TIMEOUT=5

health_tailscale() {
  timeout "${HEALTH_TIMEOUT}" tailscale status --json 2>/dev/null |
    jq -e '.BackendState == "Running"' >/dev/null 2>&1
}

health_docker_expected() {
  [ "$(runtime_flag WITH_DOCKER)" = "true" ] && [ -x /usr/bin/dockerd ]
}

health_unit_active() { # health_unit_active <unit>
  timeout "${HEALTH_TIMEOUT}" systemctl is-active --quiet "$1" 2>/dev/null
}

do_health_native() {
  local failures=0
  if ! health_unit_active tailscaled.service; then
    printf 'devaloy health: tailscaled.service is not active\n' >&2
    failures=$((failures + 1))
  fi
  if ! health_tailscale; then
    printf 'devaloy health: tailscale backend is not Running\n' >&2
    failures=$((failures + 1))
  fi
  if [ "$(runtime_flag WITH_DOCKER)" = "true" ] &&
    ! health_unit_active docker.service; then
    printf 'devaloy health: docker.service is not active\n' >&2
    failures=$((failures + 1))
  fi
  [ "${failures}" -eq 0 ]
}

# On an Upstash Box the way in is the preview URL to the T3 Code server, not
# the tailnet, so the core question becomes: did the last boot finish, and does
# the server listen on :3773? Tailscale is optional there and doctor reports it.
do_health_upstash() {
  local failures=0 status
  status="$(head -1 "${UPSTASH_DIR}/boot-status" 2>/dev/null || true)"
  if [ "${status%% *}" != "ok" ]; then
    printf 'devaloy health: the last boot did not succeed (%s)\n' "${status:-no boot-status}" >&2
    failures=$((failures + 1))
  fi
  if ! upstash_listening "${UPSTASH_T3_PORT}"; then
    printf 'devaloy health: nothing listens on :%s\n' "${UPSTASH_T3_PORT}" >&2
    failures=$((failures + 1))
  fi
  [ "${failures}" -eq 0 ]
}

do_health() {
  if on_native; then
    do_health_native
    return
  fi
  if on_upstash; then
    do_health_upstash
    return
  fi
  local failures=0
  if ! health_tailscale; then
    printf 'devaloy health: tailscale backend is not Running\n' >&2
    failures=$((failures + 1))
  fi
  if health_docker_expected &&
    ! timeout "${HEALTH_TIMEOUT}" docker info >/dev/null 2>&1; then
    printf 'devaloy health: docker daemon is not answering\n' >&2
    failures=$((failures + 1))
  fi
  [ "${failures}" -eq 0 ]
}
