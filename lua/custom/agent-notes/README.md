# Agent notes

Pi-powered conversations inside Markdown notes, inspired by [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest).

## Usage

Requires `pi` on PATH and an already configured model. No additional Neovim plugins, terminal integration, or Python.

```markdown
## Home automation

@ai: What are my options for bed occupancy sensors?
```

Place the cursor on the prompt and run `:AgentNoteSend`. Choose the working directory on the first turn. Pi streams its response into a Markdown blockquote below the prompt. Add another `@ai:` line under the same H2 and send it to continue the conversation.

Use `:AgentNoteAbort` from the heading to cancel a running turn. Separate headings have separate sessions and can run concurrently. Save the note normally to retain the session reference and responses.

## Design

- A hidden JSON comment directly below the H2 holds the backend, session key and working directory.
- Each session has an isolated Pi JSONL directory under `stdpath('state')/agent-notes/pi/`. A new RPC process starts for each turn and explicitly resumes the existing session file.
- Only the selected single-line prompt is submitted; surrounding note text is not sent automatically. Pi's existing model, skills, tools and extensions are used, including its normal ability to modify files in the chosen working directory.
- Responses are streamed to the live buffer using extmarks, not written directly to disk. Keep the response block in place until the turn finishes.
- `pi.lua` owns the RPC protocol; `init.lua` owns note parsing, metadata, and the UI. Additional backends can implement the same `run(opts, callbacks) -> abort` interface.

## Initial limitations

- No default keymaps (use commands or add your own mappings).
- Only one running turn per heading; no queued prompts, automatic dispatch, or live agent-driven section editing.
- Pi's select, confirm and input extension dialogs use `vim.ui`; multiline editor dialogs are cancelled. Ordinary conversational prompts are supported; extension slash commands without an agent turn are not supported.
- Sessions are local to this Neovim state directory. Synchronising Markdown alone does not synchronise Pi history. Do not run the same session simultaneously from two Neovim instances.
- Claude Code and Codex adapters are not implemented yet.

## Smoke test

1. Open a scratch Markdown file, add two H2 headings and an `@ai:` prompt under each.
2. Send the first prompt, check that text streams into its own section, then ask a follow-up.
3. Send a prompt under the second heading and check that it has independent context.
4. Save, restart Neovim and submit another follow-up under the first heading to verify session resume.
5. Cancel a running prompt and confirm that normal editing still works.

RPC reference: https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/rpc.md
