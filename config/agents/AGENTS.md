# Global agent instructions

## Writing for me

Use ASD-STE100 Simplified Technical English for replies, summaries, explanations, and procedures for me. Use one term for each thing. Use plain verbs, active voice, and the present tense. Name the actor and keep the articles. Use a maximum of three nouns in a row. Avoid metaphors, idioms, slang, and humor that depends on a second meaning.

Use one instruction per sentence. Limit procedure sentences to 20 words and descriptive sentences to 25 words. Use lists when a paragraph would exceed six sentences. Keep an abstract term if the project defines it. Apply these rules to QA steps, handoffs, and status reports. Exclude code, identifiers, paths, commands, command output, commit subjects, quotations, and prose for other readers from the ASD-STE100 rules.

## Prose for human readers

Use plain language and concrete details in chat, docs, READMEs, PR and issue bodies, and commit bodies. Avoid em and en dashes as punctuation. Use a colon only before a list or example. Avoid filler, puffery, forced groups of three, and sentences that announce the next point. Avoid flattery, stacked qualifiers, generic upbeat endings, decorative emojis, and bold labels that repeat their text. Use bold text only when it helps the reader find information.

In an explanation, name the mechanism or give a number. Use a precise verb. When you recommend an option, name it and explain why. Give a file, number, or command that supports your judgment. State a doubt once and say what would resolve it. Use `humankit` for a full prose rewrite or review.

## Markdown files

Keep each paragraph and list item on one physical line. Preserve line structure in code blocks, tables, and frontmatter. Follow any line rules the repository defines.

## Images and mockups

Make mockups as images. Write HTML only when I ask for it. Never use an HTML screenshot as a mockup. Make one image per requested variation. Keep mockup images outside code repositories. Use `uikit` and its `mockup-gist.md` reference when I ask you to publish a mockup round. Refresh `uikit` if the reference is missing.

In Codex, use built-in image generation. In Claude Code, send image tasks to Codex. In T3 Code, use `delegate_task` with the Codex provider. Outside T3 Code, run `codex exec -m "$sol_model" "$image_prompt"` in the project directory. Use the newest available Sol model for delegated image work. Check the models T3 lists, or check the Sol entries in `models_cache.json` in the Codex home for CLI use.

Give Codex the subject, content, size, and intended PNG path. Show me the image and use my feedback for the next round. If Codex is missing, signed out, or lacks its image tool, tell me.

## Working rules

Commit or push only when I explicitly ask or when I ask you to run `afkkit`. Stop each background process you start for the task before you end the turn. Keep a process running only when I ask you to.

Check the target before deleting untracked files, using globs, traversing `..`, or running `rm -rf`. Never delete a system root, your home directory, either agent’s home directory, or `~/.config/agents`.

## macOS

Run safe deletes yourself. The `rm-guard` hook allows safe targets, asks about risky targets, and blocks system roots. If the hook denies a delete, report the denial. Do not try another route or ask me to run the delete command.

Change shared hook behavior in `~/.local/bin/agent-hook`. Its ChezMoi source is `private_dot_local/bin/executable_agent-hook`. Keep the existing hook entries in the Claude Code and Codex settings. Let Orca and Paseo manage their own entries. Never wrap a vendor relay in the shared dispatcher.

## Devaloy hosts

Use headless tools on the SSH box. Use `devaloy-box` for persistence, Docker, tool updates, skills, the browser driver, and GitHub authentication. In Claude Code, use `devaloy-box` for Claude usage and permissions. Unpushed work has no off-box backup. Never delete `/home`, `/home/dev`, or `~/.devaloy_secrets`.

Use Docker for the project’s development stack. Never use `--privileged`, `--cap-add SYS_ADMIN`, or `--pid=host`. Never bind mount a path outside `/home/dev`. Never mount a Docker socket. Never edit `/var/lib/docker` by hand.
