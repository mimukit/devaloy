#!/usr/bin/env bash
# devaloy android: a small pool of headless emulators that worktrees lease.
#
#   devaloy android run [--wait S] -- CMD...   lease a device, run CMD, release
#   devaloy android lease [--wait S] [--ttl S] print `export ANDROID_SERIAL=...`
#   devaloy android release [SERIAL]           end a lease (default $ANDROID_SERIAL)
#   devaloy android build -- CMD...            run CMD under the box's build lock
#   devaloy android status                     the pool: each slot, its owner
#   devaloy android stop                       stop every emulator nobody leases
#   devaloy android reap [--loop]              stop idle emulators, prune output
#
# WHY A POOL AND NOT ONE EMULATOR PER WORKTREE. A browser costs a few hundred
# MB; an emulator costs about 3.4 GB of RAM and about two cores (measured on
# devaloy-metal, 2026-12-24, AVD devaloy-35 with 2 GB guest RAM and 4 vCPUs).
# Five worktrees with one each would take half the box before the first Gradle
# build, which alone peaks at about 12.5 GB. So the box runs at most
# DEVALOY_ANDROID_POOL emulators (default 2), and a worktree leases one, waits
# for one, or gets a warm one that the last lease left running.
#
# ONE AVD, MANY EMULATORS. Every slot boots the same AVD with -read-only, which
# is what lets two instances run at once. The price is that no instance saves
# a snapshot, so a cold slot boots in 33 s alone and about 57 s when two boot
# together. A warm slot skips that, which is why a released emulator stays up
# for DEVALOY_ANDROID_IDLE seconds (default 900) before the reaper stops it.
#
# A LEASE IS A flock ON slot-N.lock. The kernel drops the lock when the holder
# dies, so a crashed agent or a killed shell never leaves a slot leased. `run`
# holds the lock in this process for the life of CMD. `lease` hands its lock to
# a detached `sleep TTL` that inherits the open file, so the lease survives the
# shell call that made it and ends at `release` or when the TTL runs out. Every
# child that outlives its parent (the emulator, the reaper, CMD itself) starts
# with the lock descriptor closed, or a Metro or Gradle daemon would hold the
# slot forever.
#
# WHAT A LEASE RESETS. At the start of each lease: the adb reverse rules, night
# mode, the logcat buffer, and the screen (woken and at home). It does not
# clear any app's data, because only the project knows its package name; the
# project's runner does that with `adb shell pm clear <package>`.
#
# WHAT A LEASE GIVES CMD. ANDROID_SERIAL, which adb reads, so plain `adb`
# talks to the leased device. Maestro does not read it, so pass
# `--device "$ANDROID_SERIAL"`. Every slot runs the same AVD name, so
# `expo run:android --device <name>` cannot tell two slots apart: build the APK
# under `devaloy android build`, then `adb install -r`. Each project keeps its
# own ports; inside the device, `adb reverse tcp:8081 tcp:<its Metro port>`
# lets every project's app keep calling localhost:8081 and localhost:4000.
#
# DEVALOY_ANDROID_APK_CACHE (default ~/.cache/devaloy/android-apk) is where a
# project keeps debug APKs, one folder per application id and one file per
# native fingerprint, so worktrees on the same native code share one build. The
# reaper keeps the newest DEVALOY_ANDROID_APK_KEEP (default 3) per folder.
#
# Settings, all read from the environment when the command runs:
#   DEVALOY_ANDROID_POOL (2), DEVALOY_ANDROID_IDLE (900), DEVALOY_ANDROID_AVD
#   (devaloy-35), DEVALOY_ANDROID_BASE_PORT (5600; slot N uses 5600+2N, away
#   from the 5554 a hand-started emulator takes), DEVALOY_ANDROID_MIN_FREE_MB
#   (4096; a new slot does not boot below it), DEVALOY_ANDROID_BOOT_TIMEOUT
#   (300), DEVALOY_ANDROID_TTL (3600, for `lease`).

android_settings() {
  AND_POOL="${DEVALOY_ANDROID_POOL:-2}"
  AND_IDLE="${DEVALOY_ANDROID_IDLE:-900}"
  AND_AVD="${DEVALOY_ANDROID_AVD:-devaloy-35}"
  AND_BASE="${DEVALOY_ANDROID_BASE_PORT:-5600}"
  AND_MIN_FREE="${DEVALOY_ANDROID_MIN_FREE_MB:-4096}"
  AND_BOOT_TIMEOUT="${DEVALOY_ANDROID_BOOT_TIMEOUT:-300}"
  AND_STATE="${XDG_STATE_HOME:-${HOME}/.local/state}/devaloy/android"
  AND_APK_CACHE="${DEVALOY_ANDROID_APK_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/devaloy/android-apk}"
  AND_SDK="${ANDROID_HOME:-${HOME}/.local/share/android-sdk}"
  AND_ADB="${AND_SDK}/platform-tools/adb"
  AND_EMULATOR="${AND_SDK}/emulator/emulator"
  case "${AND_POOL}" in '' | *[!0-9]* | 0) die "android: DEVALOY_ANDROID_POOL must be a whole number of 1 or more" ;; esac
  mkdir -p "${AND_STATE}" "${AND_APK_CACHE}"
}

android_port() { printf '%s' $((AND_BASE + 2 * $1)); }
android_serial() { printf 'emulator-%s' "$(android_port "$1")"; }

android_preflight() {
  [ -x "${AND_ADB}" ] && [ -x "${AND_EMULATOR}" ] ||
    die "android: no Android SDK in ${AND_SDK}. Set WITH_ANDROID=true and run devaloy doctor."
  [ -r /dev/kvm ] && [ -w /dev/kvm ] ||
    die "android: cannot open /dev/kvm. Run devaloy doctor for the fix."
  "${AND_ADB}" start-server >/dev/null 2>&1 || die "android: adb start-server failed"
}

# The emulator process of slot N, from its pid file, checked against the
# command line so a reused pid never counts.
android_pid() {
  local pid f="${AND_STATE}/slot-$1.pid"
  [ -r "${f}" ] || return 1
  pid="$(cat "${f}")"
  [ -n "${pid}" ] && [ -r "/proc/${pid}/cmdline" ] || return 1
  tr '\0' ' ' <"/proc/${pid}/cmdline" | grep -q -- "-port $(android_port "$1") " || return 1
  printf '%s' "${pid}"
}

android_booted() {
  [ "$("${AND_ADB}" -s "$(android_serial "$1")" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]
}

android_mem_free_mb() { printf '%s' $(($(meminfo_kb MemAvailable) / 1024)); }

# android_try_lock SLOT. Opens slot-N.lock on AND_FD and takes the lock
# without waiting. On failure the descriptor is closed again.
android_try_lock() {
  exec {AND_FD}>"${AND_STATE}/slot-$1.lock"
  if flock -n "${AND_FD}"; then
    return 0
  fi
  exec {AND_FD}>&-
  return 1
}

android_slot_free() { # true when nobody holds slot N; takes no lock
  local fd rc=1
  exec {fd}>"${AND_STATE}/slot-$1.lock"
  if flock -n "${fd}"; then rc=0; fi
  exec {fd}>&-
  return "${rc}"
}

android_boot() { # android_boot SLOT, with the slot's lock held
  local slot="$1" port serial pid waited=0
  port="$(android_port "${slot}")"
  serial="$(android_serial "${slot}")"
  warn "android: booting ${serial} (slot ${slot}, AVD ${AND_AVD})"
  # setsid puts the emulator in its own session, so a Ctrl-C in the caller's
  # terminal does not reach it. The lock descriptor is closed for it.
  setsid nohup "${AND_EMULATOR}" -avd "${AND_AVD}" -read-only -port "${port}" \
    -no-window -gpu swiftshader_indirect -no-audio -no-boot-anim -no-snapshot \
    >"${AND_STATE}/slot-${slot}.log" 2>&1 {AND_FD}>&- </dev/null &
  pid=$!
  printf '%s' "${pid}" >"${AND_STATE}/slot-${slot}.pid"
  until android_booted "${slot}"; do
    if ! kill -0 "${pid}" 2>/dev/null; then
      die "android: the emulator for ${serial} exited during boot; read ${AND_STATE}/slot-${slot}.log"
    fi
    if [ "${waited}" -ge "${AND_BOOT_TIMEOUT}" ]; then
      kill "${pid}" 2>/dev/null || true
      die "android: ${serial} did not boot in ${AND_BOOT_TIMEOUT} s; read ${AND_STATE}/slot-${slot}.log"
    fi
    sleep 2
    waited=$((waited + 2))
  done
  warn "android: ${serial} booted in ${waited} s"
  android_start_reaper
}

android_start_reaper() {
  local self
  self="$(readlink -f "$0")"
  DEVALOY_LIB="${DEVALOY_LIB}" setsid nohup "${self}" android reap --loop \
    >>"${AND_STATE}/reaper.log" 2>&1 {AND_FD}>&- </dev/null &
}

android_reset() { # android_reset SLOT: the per-lease reset, best effort
  local s p
  s="$(android_serial "$1")"
  # The order matters. Expo CLI 58 dies on an unhandled ECONNRESET when an app
  # is killed while its adb reverse connection to Metro is open, and that Metro
  # can belong to the worktree that held the lease before. Removing the reverse
  # rules first closes those connections cleanly; only then are the apps
  # stopped, so the next project's `pm clear` cannot reach an old Metro.
  "${AND_ADB}" -s "${s}" reverse --remove-all >/dev/null 2>&1 || true
  sleep 1
  for p in $("${AND_ADB}" -s "${s}" shell pm list packages -3 2>/dev/null | tr -d '\r' | sed -n 's/^package://p'); do
    "${AND_ADB}" -s "${s}" shell am force-stop "${p}" >/dev/null 2>&1 || true
  done
  "${AND_ADB}" -s "${s}" shell cmd uimode night no >/dev/null 2>&1 || true
  "${AND_ADB}" -s "${s}" logcat -c >/dev/null 2>&1 || true
  "${AND_ADB}" -s "${s}" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  "${AND_ADB}" -s "${s}" shell wm dismiss-keyguard >/dev/null 2>&1 || true
  "${AND_ADB}" -s "${s}" shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
}

# android_acquire WAIT. Takes a slot and leaves its lock on AND_FD and its
# number in AND_SLOT. A warm free slot wins over a cold one, so a lease boots
# only when no running emulator is free.
android_acquire() {
  local wait="$1" deadline i said=0 pid
  deadline=$(($(date +%s) + wait))
  while :; do
    for ((i = 0; i < AND_POOL; i++)); do
      android_pid "${i}" >/dev/null || continue
      android_try_lock "${i}" || continue
      if android_booted "${i}"; then
        AND_SLOT="${i}"
        return 0
      fi
      # A process with no booted Android behind it is a wedged instance.
      pid="$(android_pid "${i}" || true)"
      [ -z "${pid}" ] || kill "${pid}" 2>/dev/null || true
      exec {AND_FD}>&-
    done
    for ((i = 0; i < AND_POOL; i++)); do
      android_pid "${i}" >/dev/null && continue
      if [ "$(android_mem_free_mb)" -lt "${AND_MIN_FREE}" ]; then
        [ "${said}" = 1 ] || warn "android: only $(android_mem_free_mb) MB available, below ${AND_MIN_FREE} MB, so no new emulator boots; waiting for a running one"
        said=1
        break
      fi
      android_try_lock "${i}" || continue
      AND_SLOT="${i}"
      android_boot "${i}"
      return 0
    done
    if [ "$(date +%s)" -ge "${deadline}" ]; then
      die "android: no free device after ${wait} s; see devaloy android status"
    fi
    if [ "${said}" = 0 ]; then
      warn "android: all ${AND_POOL} devices are leased; waiting up to ${wait} s"
      said=1
    fi
    sleep 3
  done
}

android_mark_owner() { # android_mark_owner SLOT PID WHAT
  printf '%s\t%s\t%s\t%s\n' "$2" "$(date +%s)" "${PWD}" "$3" >"${AND_STATE}/slot-$1.owner"
}

android_mark_idle() { # android_mark_idle SLOT
  rm -f "${AND_STATE}/slot-$1.owner"
  date +%s >"${AND_STATE}/slot-$1.last"
}

android_parse_wait() { # sets AND_WAIT and AND_TTL, and AND_REST to the rest
  AND_WAIT=600
  AND_TTL="${DEVALOY_ANDROID_TTL:-3600}"
  AND_REST=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --wait) AND_WAIT="${2:?--wait needs seconds}"; shift 2 ;;
      --ttl) AND_TTL="${2:?--ttl needs seconds}"; shift 2 ;;
      --) shift; AND_REST=("$@"); return 0 ;;
      *) AND_REST=("$@"); return 0 ;;
    esac
  done
}

android_run() {
  android_parse_wait "$@"
  [ "${#AND_REST[@]}" -gt 0 ] || die "android run: give a command after --"
  android_preflight
  android_acquire "${AND_WAIT}"
  local serial rc=0
  serial="$(android_serial "${AND_SLOT}")"
  android_reset "${AND_SLOT}"
  android_mark_owner "${AND_SLOT}" "$$" "run ${AND_REST[*]}"
  warn "android: leased ${serial} (slot ${AND_SLOT})"
  # shellcheck disable=SC2064
  trap "android_reset ${AND_SLOT}; android_mark_idle ${AND_SLOT}" EXIT
  ANDROID_SERIAL="${serial}" DEVALOY_ANDROID_SLOT="${AND_SLOT}" \
    DEVALOY_ANDROID_APK_CACHE="${AND_APK_CACHE}" \
    "${AND_REST[@]}" {AND_FD}>&- || rc=$?
  return "${rc}"
}

android_lease() {
  android_parse_wait "$@"
  android_preflight
  android_acquire "${AND_WAIT}"
  local serial holder
  serial="$(android_serial "${AND_SLOT}")"
  android_reset "${AND_SLOT}"
  # The holder inherits AND_FD on purpose: it keeps the lock after this shell
  # call ends, and the kernel drops it when the sleep exits or is killed.
  setsid nohup sleep "${AND_TTL}" >/dev/null 2>&1 </dev/null &
  holder=$!
  printf '%s' "${holder}" >"${AND_STATE}/slot-${AND_SLOT}.holder"
  android_mark_owner "${AND_SLOT}" "${holder}" "lease (ttl ${AND_TTL} s)"
  exec {AND_FD}>&-
  warn "android: leased ${serial} (slot ${AND_SLOT}) until devaloy android release or ${AND_TTL} s"
  printf 'export ANDROID_SERIAL=%s DEVALOY_ANDROID_SLOT=%s DEVALOY_ANDROID_APK_CACHE=%q\n' \
    "${serial}" "${AND_SLOT}" "${AND_APK_CACHE}"
}

android_release() {
  local serial="${1:-${ANDROID_SERIAL:-}}" i slot='' holder
  [ -n "${serial}" ] || die "android release: give a serial, or set ANDROID_SERIAL"
  for ((i = 0; i < AND_POOL; i++)); do
    [ "$(android_serial "${i}")" = "${serial}" ] && slot="${i}"
  done
  [ -n "${slot}" ] || die "android release: ${serial} is not a pool device"
  holder="$(cat "${AND_STATE}/slot-${slot}.holder" 2>/dev/null || true)"
  if [ -n "${holder}" ] && [ "$(cat "/proc/${holder}/comm" 2>/dev/null)" = sleep ]; then
    android_reset "${slot}"
    kill "${holder}" 2>/dev/null || true
  elif android_slot_free "${slot}"; then
    warn "android release: ${serial} was not leased"
  else
    die "android release: ${serial} is held by a devaloy android run, which releases it when its command ends"
  fi
  rm -f "${AND_STATE}/slot-${slot}.holder"
  android_mark_idle "${slot}"
  warn "android: released ${serial}"
}

android_build() {
  [ "${1:-}" != "--" ] || shift
  [ $# -gt 0 ] || die "android build: give a command after --"
  local fd owner
  exec {fd}>"${AND_STATE}/build.lock"
  if ! flock -n "${fd}"; then
    owner="$(cat "${AND_STATE}/build.owner" 2>/dev/null || true)"
    warn "android: another build holds the build lock (${owner:-unknown}); waiting"
    flock "${fd}"
  fi
  printf 'pid %s in %s\n' "$$" "${PWD}" >"${AND_STATE}/build.owner"
  local rc=0
  "$@" {fd}>&- || rc=$?
  rm -f "${AND_STATE}/build.owner"
  return "${rc}"
}

android_stop_slot() { # android_stop_slot SLOT
  local pid
  pid="$(android_pid "$1" || true)"
  [ -n "${pid}" ] || return 0
  "${AND_ADB}" -s "$(android_serial "$1")" emu kill >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "${pid}" 2>/dev/null || break
    sleep 1
  done
  kill "${pid}" 2>/dev/null || true
  rm -f "${AND_STATE}/slot-$1.pid"
}

android_stop() {
  local i stopped=0 kept=0
  for ((i = 0; i < AND_POOL; i++)); do
    android_pid "${i}" >/dev/null || continue
    if android_slot_free "${i}"; then
      android_stop_slot "${i}"
      stopped=$((stopped + 1))
    else
      kept=$((kept + 1))
    fi
  done
  printf 'stopped %s emulator(s); %s leased one(s) left running\n' "${stopped}" "${kept}"
}

android_prune() {
  local d
  # The newest DEVALOY_ANDROID_APK_KEEP APKs per application id stay.
  for d in "${AND_APK_CACHE}"/*/; do
    [ -d "${d}" ] || continue
    find "${d}" -maxdepth 1 -name '*.apk' -printf '%T@ %p\n' | sort -rn |
      tail -n +"$((${DEVALOY_ANDROID_APK_KEEP:-3} + 1))" | cut -d' ' -f2- |
      while IFS= read -r f; do rm -f -- "${f}"; done
  done
  # Maestro writes a debug folder per run here and never deletes one.
  [ -d "${HOME}/.maestro/tests" ] &&
    find "${HOME}/.maestro/tests" -mindepth 1 -maxdepth 1 -type d -mtime +1 -exec rm -rf -- {} + 2>/dev/null
  return 0
}

android_reap_once() { # stops idle unleased emulators; prints how many still run
  local i now last running=0
  now="$(date +%s)"
  for ((i = 0; i < AND_POOL; i++)); do
    android_pid "${i}" >/dev/null || continue
    last="$(cat "${AND_STATE}/slot-${i}.last" 2>/dev/null || echo "${now}")"
    if android_slot_free "${i}" && [ $((now - last)) -ge "${AND_IDLE}" ]; then
      printf '%s reaper: stopping %s, idle %s s\n' "$(date -Is)" "$(android_serial "${i}")" $((now - last))
      android_stop_slot "${i}"
    else
      running=$((running + 1))
    fi
  done
  printf '%s' "${running}"
}

android_reap() {
  if [ "${1:-}" != "--loop" ]; then
    android_prune
    printf '%s emulator(s) still running\n' "$(android_reap_once)"
    return 0
  fi
  # One reaper per box: the lock makes a second start a no-op.
  local fd
  exec {fd}>"${AND_STATE}/reaper.lock"
  flock -n "${fd}" || return 0
  android_prune
  while [ "$(android_reap_once)" -gt 0 ]; do
    sleep 60
  done
}

android_status() {
  local i pid state owner who since now last rss
  now="$(date +%s)"
  printf 'pool %s, AVD %s, %s MB available\n' "${AND_POOL}" "${AND_AVD}" "$(android_mem_free_mb)"
  for ((i = 0; i < AND_POOL; i++)); do
    pid="$(android_pid "${i}" || true)"
    owner=''
    if [ -z "${pid}" ]; then
      state=off
    elif ! android_slot_free "${i}"; then
      state=leased
      if [ -r "${AND_STATE}/slot-${i}.owner" ]; then
        IFS=$'\t' read -r who since _ <"${AND_STATE}/slot-${i}.owner" || true
        owner="by pid ${who} in $(cut -f3 "${AND_STATE}/slot-${i}.owner"), $((now - since)) s"
      fi
    else
      last="$(cat "${AND_STATE}/slot-${i}.last" 2>/dev/null || echo "${now}")"
      state=idle
      owner="idle $((now - last)) s of ${AND_IDLE} s"
    fi
    rss=''
    [ -z "${pid}" ] || rss="$(($(awk '/^VmRSS/{print $2}' "/proc/${pid}/status" 2>/dev/null || echo 0) / 1024)) MB"
    printf 'slot %s  %-15s %-7s %-8s %s\n' "${i}" "$(android_serial "${i}")" "${state}" "${rss}" "${owner}"
  done
}

# For the doctor row: "N of POOL running".
android_pool_summary() {
  local i running=0
  android_settings
  for ((i = 0; i < AND_POOL; i++)); do
    android_pid "${i}" >/dev/null && running=$((running + 1))
  done
  printf '%s of %s emulators up' "${running}" "${AND_POOL}"
}

do_android() {
  android_settings
  local cmd="${1:-status}"
  [ $# -eq 0 ] || shift
  case "${cmd}" in
    run) android_run "$@" ;;
    lease) android_lease "$@" ;;
    release) android_release "$@" ;;
    build) android_build "$@" ;;
    status) android_status ;;
    stop) android_stop ;;
    reap) android_reap "$@" ;;
    -h | --help | help) sed -n '2,10p' "${DEVALOY_LIB}/android.sh" | sed 's/^# \{0,1\}//' ;;
    *) die "android: unknown command: ${cmd}; try devaloy android -h" ;;
  esac
}
