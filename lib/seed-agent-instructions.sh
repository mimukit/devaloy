#!/usr/bin/env bash
# Run as the account that owns the destination home.
set -euo pipefail

src="$1"
home="$2"
shared="${home}/.config/agents/AGENTS.md"
codex="${home}/.codex/AGENTS.md"
claude="${home}/.claude/CLAUDE.md"

fail() {
  printf 'devaloy: %s\n' "$1" >&2
  exit 1
}

[ -s "${src}/agents/AGENTS.md" ] || fail "Missing shared instructions in ${src}."
printf '%s\n' '@~/.config/agents/AGENTS.md' | cmp -s - "${src}/claude/CLAUDE.md" ||
  fail "Invalid Claude instruction import in ${src}."
[ ! -s "${home}/.codex/AGENTS.override.md" ] ||
  fail "A Codex override masks the shared instructions in ${home}."

codex_linked=0
if [ -L "${codex}" ]; then
  [ "$(readlink "${codex}")" = "${shared}" ] || fail "Unexpected link at ${codex}."
  codex_linked=1
fi
for target in "${shared}" "${claude}"; do
  [ ! -L "${target}" ] || fail "Unexpected link at ${target}."
done
for target in "${shared}" "${codex}" "${claude}"; do
  [ ! -e "${target}" ] || [ -f "${target}" ] || fail "Expected a file at ${target}."
done
if [ "${codex_linked}" -eq 0 ] && [ -f "${shared}" ]; then
  cmp -s "${src}/agents/AGENTS.md" "${shared}" || fail "Existing shared instructions differ at ${shared}."
fi

backup() {
  local target="$1" saved="$1.pre-devaloy-shared"
  [ -f "${target}" ] || return 0
  if [ -e "${saved}" ] || [ -L "${saved}" ]; then
    if [ -L "${saved}" ] || ! cmp -s "${target}" "${saved}"; then
      fail "Existing backup differs at ${saved}."
    fi
  else
    # Both destination files are replaced by rename. The backup keeps the old inode.
    ln "${target}" "${saved}"
  fi
}

install_file() (
  local source="$1" target="$2" stage
  cmp -s "${source}" "${target}" && return 0
  stage="$(mktemp -d "${target%/*}/.devaloy-agents.XXXXXX")"
  trap 'rm -f "${stage}/file"; rmdir "${stage}"' EXIT
  cp -p "${source}" "${stage}/file"
  mv -f "${stage}/file" "${target}"
)

mkdir -p "${shared%/*}" "${codex%/*}" "${claude%/*}"
[ "${codex_linked}" -eq 1 ] || backup "${codex}"
cmp -s "${src}/claude/CLAUDE.md" "${claude}" || backup "${claude}"
install_file "${src}/agents/AGENTS.md" "${shared}"
if [ "${codex_linked}" -eq 0 ]; then
  (
    stage="$(mktemp -d "${codex%/*}/.devaloy-agents.XXXXXX")"
    trap 'rm -f "${stage}/link"; rmdir "${stage}"' EXIT
    ln -s "${shared}" "${stage}/link"
    mv -f "${stage}/link" "${codex}"
  )
fi
install_file "${src}/claude/CLAUDE.md" "${claude}"
