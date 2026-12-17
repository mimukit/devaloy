#!/usr/bin/env bash
# devaloy boot steps: TCP congestion control (DEVALOY_TCP_CC).
#
# Sourced by entrypoint.sh and native-boot.sh after common.sh, never executed.
#
# Cubic, the kernel default, treats every lost packet as congestion and halves
# its window. On a long route with real loss that keeps the window near zero:
# T3 Code served from OVH to a client in Bangladesh, at about 207 ms RTT and 1
# to 9% loss on the server-to-client direction, moved 20 to 100 KB/s, and a
# 3 MB static asset did not finish in 60 s. BBR paces from measured bandwidth
# and RTT instead, and the same asset on the same network at the same moment
# took 3.3 to 4.1 s. The loss is on the route, which changes with the client's
# network, so the fix has to be on the sending side: this container.
#
# net.ipv4.tcp_congestion_control is per network namespace, and a new namespace
# copies the host's default when it is created. A host that already defaults
# to bbr gives this container bbr with no help. This step makes the box
# independent of that default, so it keeps bbr when it moves to a host that
# does not set it. Under sysbox-runc /proc/sys is sysboxfs and the key is
# writable; under DEVALOY_PRIVILEGED=true it is writable as well.
#
# What no container can do is load a kernel module. BBR is the tcp_bbr module
# on stock Ubuntu kernels, and until the host loads it, bbr is missing from
# tcp_available_congestion_control and the write fails. The step then warns
# with the host-side fix and leaves the current algorithm in place. A slow
# link is not a reason to stop the boot.
#
# A native VM is the host itself. The boot runs as root in the VM's own
# network namespace, so the write sets the VM's default, and the step loads
# the module with modprobe when it is missing. That default reaches every
# namespace created after it, the containers of a nested project stack
# included. The step runs on every boot, so the VM needs no /etc/sysctl.d or
# /etc/modules-load.d entry, and a value there is overwritten unless the key
# is off.
#
# The algorithm is fixed when a socket is created, so the step must run before
# any long-lived server opens its listener. See the calls in entrypoint.sh and
# native-boot.sh.

# The sysctl directory the step reads and writes.
TCP_SYSCTL_DIR="/proc/sys/net/ipv4"

# tcp_cc_available <name> <list> — true when <name> is a word of <list>.
tcp_cc_available() {
  case " $2 " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Sets net.ipv4.tcp_congestion_control to DEVALOY_TCP_CC (bbr when unset).
# An empty value or `off` leaves the kernel's choice alone. Every failure warns
# and returns 0.
step_tcp_congestion() {
  # `-`, not `:-`: unset means the default, empty means off.
  local want="${DEVALOY_TCP_CC-bbr}" current available
  local key="${TCP_SYSCTL_DIR}/tcp_congestion_control"
  local avail_key="${TCP_SYSCTL_DIR}/tcp_available_congestion_control"

  current="$(cat "${key}" 2>/dev/null || true)"

  if [ -z "${want}" ] || [ "${want}" = "off" ]; then
    log "DEVALOY_TCP_CC is off; TCP congestion control stays ${current:-unknown}."
    return 0
  fi

  # The value names a kernel module and lands in a sysctl, so only a plain
  # name passes.
  case "${want}" in
    *[!a-z0-9_]*)
      log "WARNING: DEVALOY_TCP_CC='${want}' is not an algorithm name; TCP congestion control stays ${current:-unknown}."
      return 0
      ;;
  esac

  if [ -z "${current}" ]; then
    log "WARNING: cannot read ${key}; TCP congestion control is not set."
    return 0
  fi

  if [ "${current}" = "${want}" ]; then
    log "TCP congestion control: ${want} (already set)"
    return 0
  fi

  available="$(cat "${avail_key}" 2>/dev/null || true)"
  # Only a native VM may load a module: there the boot is root on the host.
  if ! tcp_cc_available "${want}" "${available}" && on_native; then
    modprobe "tcp_${want}" >/dev/null 2>&1 || true
    available="$(cat "${avail_key}" 2>/dev/null || true)"
  fi
  if ! tcp_cc_available "${want}" "${available}"; then
    if on_native; then
      log "WARNING: TCP congestion control '${want}' is not available (have: ${available:-none}) and 'modprobe tcp_${want}' failed; staying on ${current}. This VM's kernel has no tcp_${want} module."
    else
      log "WARNING: TCP congestion control '${want}' is not available (have: ${available:-none}); staying on ${current}. The host must load tcp_${want}: put tcp_${want} in /etc/modules-load.d/tcp-${want}.conf on the host, run 'modprobe tcp_${want}', then restart this container."
    fi
    return 0
  fi

  # The braces put the redirection error, if any, under the 2>/dev/null too.
  if { printf '%s\n' "${want}" > "${key}"; } 2>/dev/null; then
    log "TCP congestion control: ${want} (was ${current})"
  else
    log "WARNING: could not write ${want} to ${key}; staying on ${current}. This runtime does not let the boot change the sysctl."
  fi
}
