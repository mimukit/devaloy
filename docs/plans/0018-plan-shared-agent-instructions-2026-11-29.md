# Plan: Share global agent instructions across MacBooks and Devaloy boxes
Grilled: 2026-11-29

## Context

The owner maintains global instructions for Codex and Claude Code on MacBooks and Ubuntu development boxes. Devaloy ships two files that differ on two of 27 lines. ChezMoi also stores two instruction files for the MacBook. Those files contain rules that the Devaloy copies omit, including the MacBook hook instructions and one image per requested variation.

The goal is one editable global instruction file in this repository. Each enrolled machine installs that file as `~/.config/agents/AGENTS.md`. Its Claude Code entry imports that file. Its Codex entry links to the same file. At the end of rollout, every enrolled machine must load the shared rules in both agents and match the approved Devaloy revision byte for byte.

## Design decisions (settled)

| Decision | Resolution |
| --- | --- |
| Owner and source | Devaloy owns the instruction text in `config/agents/AGENTS.md`. Each machine installs it at `~/.config/agents/AGENTS.md`. ChezMoi owns installation on macOS. The Devaloy config seed owns installation on Ubuntu. |
| Claude entry point | Store `@~/.config/agents/AGENTS.md` as one line in `config/claude/CLAUDE.md`. Claude Code resolves [home directory imports](https://code.claude.com/docs/en/memory#import-additional-files). |
| Codex entry point | Link `AGENTS.md` in the existing Codex home to `~/.config/agents/AGENTS.md`. Codex [discovers global rules in its own home](https://learn.chatgpt.com/docs/agent-configuration/agents-md#how-codex-discovers-guidance). Keep its application data in place. |
| Rule scope | Put shared rules first. Label the rules that apply to macOS, to a Devaloy host, or to one agent in the same file. Install identical instruction text on both operating systems. |
| Revision policy | Approve a Devaloy commit for each rollout. MacBooks share one revision pin in ChezMoi. Check the config source and installed hashes on every Ubuntu box against that same commit. |
| Pilot scope | Use this MacBook and `devaloy-ovh`. Stop after they pass. The owner decides when to add more machines. |
| Install order | Install the shared file before changing either agent entry. |
| Local overrides | Preserve local edits. Stop migration on a machine if an override masks the shared file. |
| Image generation | Use the built-in Codex image tool where available. Record availability during the pilot. |
| Verification | Use Bash and temporary home directories for install and rollback tests. Check file parity with `cmp` and SHA-256. Use fresh Codex and Claude Code sessions outside the Devaloy checkout to check global loading. |
| MacBook delivery | Test the pinned ChezMoi downloads first. Use authenticated Git if ChezMoi cannot retrieve them. |
| Live pilot approval | Ask the owner to approve both live applies and the Ubuntu restart after the isolated tests pass. |
| Plan publication | Keep the reviewed plan local until the owner asks to publish it. |

## Approach

Add the shared instruction path to the existing Devaloy seed. Install the shared file before either agent entry. Use ChezMoi to retrieve approved files on MacBooks. A direct link to a Devaloy checkout would require the checkout at a stable path on each laptop. A separate instruction repository would add a release source to both update paths.

### Phase 1: Merge the rules (built 2026-11-29)

Attended: The owner reviews the merged rule text before implementation proceeds to the install paths.

- Compare the Devaloy files and the ChezMoi sources at `private_dot_codex/AGENTS.md` and `private_dot_claude/CLAUDE.md`. Check any enrolled MacBook for local rules before replacing its files.
- Keep the ASD-STE100 rules and the detailed prose limits. Keep the Markdown line rules and the `humankit` reference.
- Keep the image-only mockup rule, the general HTML restriction, and one image per requested variation. Tell Codex to use its built-in image tool when available. Tell Claude Code to route image requests to Codex through the existing T3 or CLI workflow. Report when the selected Codex session lacks the image tool. Keep the `uikit` publishing workflow.
- Keep the commit and push restrictions. Keep the exception for background processes that the owner asks to keep running.
- Scope `rm-guard`, `agent-hook`, Orca, and Paseo guidance to macOS. Scope headless tools, `devaloy-box`, and the `/home/dev` Docker limits to Devaloy hosts. Retain the Claude-specific guidance for usage and permissions on those hosts.
- Move the shared rules to `config/agents/AGENTS.md`. Replace the Devaloy global `CLAUDE.md` content with the one-line import. Leave the repository root files in their project role.

Done when: The review accounts for each distinct rule from the four inputs. The Devaloy global `CLAUDE.md` contains exactly the import and a final newline.

### Phase 2: Connect the installation paths (built 2026-11-29)

- On macOS, use the existing `.chezmoiexternal.toml` mechanism if ChezMoi can retrieve the approved files. Use one full commit pin for the shared file and the Claude import. Set the expected checksums and match the file modes that ChezMoi declares. Replace the old local copies with the two managed files and a ChezMoi-managed Codex link. [ChezMoi external file reference](https://www.chezmoi.io/reference/special-files/chezmoiexternal-format/)
- If the raw files require access that ChezMoi cannot use, retrieve the same two files from a Git checkout that uses existing authentication. Check the commit and file contents before ChezMoi applies the targets. Keep the revision pin and retrieval configuration in ChezMoi.
- On Ubuntu, reuse `step_seed_config` in `lib/steps/env.sh` at boot and `do_config_seed` in `lib/update.sh` for `devaloy update --config-only`. Install the shared file first. Replace the old Codex file with the link. Install the Claude import last. Remove the old source path from the generic Codex copy so it cannot write through the link. Check for an unexpected link or a global `AGENTS.override.md` before migration.
- Use `/opt/devaloy` for a branch-based native install and the installer ref for a tag-based install. Check for a config source override or a home checkout because `config_src` can select either ahead of `/opt/devaloy/config`. For containers, deploy an image built from the approved revision. A live config update from a checkout can revert on the next boot if the image contains older files. Apply the same revision check to Upstash if the inventory includes it.

Done when: Clean and existing test homes on macOS and Ubuntu resolve both entries to the approved `AGENTS.md`. No custom image skill is required. A second install produces no content changes. An unavailable revision leaves the last working files in place. The rollback restores the prior instruction files.

### Phase 3: Run and verify the pilot (built 2026-11-29)

Attended: The owner approves both live applies and the `devaloy-ovh` restart after the isolated tests pass.

- Check the deployment type, configured ref, and config source on `devaloy-ovh`. Apply the pinned ChezMoi change on this MacBook. Apply the approved Devaloy revision on `devaloy-ovh`.
- Compare the deployed file hashes with the approved revision. Start both agents outside the Devaloy checkout. Check that Codex loads the global file and that Claude loads it through the import. Use `/context all` in Claude Code to inspect loaded memory files.
- Check that the target Codex sessions expose built-in image generation. Check that Ubuntu keeps the instructions after the next boot. Compare the local hook settings before and after the MacBook apply.
- Record the intended revision, the installed hash, and the session check for each pilot machine. Stop after the pilot and record which deployment types still need tests before expansion.
- For later edits, change `config/agents/AGENTS.md` in Devaloy. Advance the ChezMoi pin after review. Apply it through the usual MacBook update and advance each Ubuntu deployment to the same revision.

Done when: Both pilot machines have matching hashes for the approved instruction file and import. Both agents load the shared rules on each pilot machine. The Ubuntu pilot retains the rules across boot.

## Pilot results

- Revision `c7507d31f0419fa53f52d17ac539b15e48fb305a` matches both live files on both machines. The shared file SHA-256 is `6b855e7414ec1ae4a398311bd4c8f404536fefef58a8ef7ed0bb54e588ae4cb1`. The import SHA-256 is `7db5c3b611a90f85de8b87fb4b33959be13db92da31acde1f4bcdda1b3561b99`.
- ChezMoi installed the MacBook files and verified all three targets. Both hook settings files kept their prior checksums. Dotfiles commit `646d041` publishes the ChezMoi pin and install configuration.
- `devaloy-ovh` booted healthy from image `sha256:ee1251a59f496a7c474942750391feac526e877305fb4335d78cf29090854aac`. The replacement kept the same volumes, network, and runtime. Both backup files match the instructions present before migration.
- A fresh MacBook Codex session quoted two rules from the shared file. On Ubuntu, `codex debug prompt-input` included the full file. Ubuntu Codex failed its response check because its refresh token was revoked.
- Claude Code's `/memory` view listed the shared import on both machines. The MacBook Claude account reached its usage limit during the response check.
- Both Codex CLI clients report `image_generation` enabled. This pilot covers the two machines and their CLI clients. Native Ubuntu, Upstash, remote T3 sessions, and the remaining machines await verification.

## Migration and rollback

Record the current ChezMoi commit and the Devaloy revision on each box. Save any local rule changes before the first apply. On MacBooks, apply only the shared file, the Codex link, and the Claude import for this rollout. On Ubuntu, review the config seed diff because `--config-only` also copies other managed settings from the selected revision.

On both systems, restore the old Claude file and remove the managed Codex link before any old seed writes the Codex file. On MacBooks, use the previous ChezMoi revision for the restore. On Ubuntu, follow the rollback order before booting the prior native ref or container image. Check both agent files after rollback and after the next boot.

## Preflight checks

- Test pinned file access from a fresh MacBook test home. The local GitHub API check could not reach `api.github.com` during planning.
- Verify the Claude config directory and `CODEX_HOME` in each pilot client. Include T3 sessions in the check.
- Check built-in image tool availability in T3 and CLI sessions separately during the pilot.

## Non-goals

- Move local hook settings, credentials, MCP settings, or unrelated dotfiles into Devaloy.
- Change repository-level agent instructions or add background update jobs.
- Move the Codex home directory or install the custom `codex-images` skill on MacBooks.
