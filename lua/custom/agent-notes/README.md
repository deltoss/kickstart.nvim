# Agent notes

Pi-powered conversations in Markdown, inspired by [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest).

## Usage

Requires a recent Pi version with the `agent_settled` RPC event, `pi` on PATH and a configured model. Trust project directories in Pi normally before using them here. No extra Neovim plugins, terminal integration or Python.

```markdown
## Home automation

@ai: Research bed occupancy sensors.
- Zigbee support
- Budget options
```

| Key (Markdown only) | Command | Action |
| --- | --- | --- |
| `_aa` | `:AgentNoteSend` | Send the pending prompt under the cursor, or the first pending prompt in the current H2. |
| `_ar` | `:AgentNoteReply` | Insert a new prompt at the end of the current H2 and enter insert mode. |
| `_ax` | `:AgentNoteAbort` | Cancel the active turn in the current H2. |

The keys use this config's local leader (`_`). Existing mappings are not replaced. Choose a working directory on the first turn; follow-ups reuse it. Press Esc then `_aa` to send. Indented bullets after a prompt are included until a blank line, heading, quote, code fence or another prompt. `- @ai:` works too.

Responses stream below the prompt in a Markdown blockquote. A response heading marks a prompt as submitted, including stopped runs, so pressing `_aa` again cannot accidentally resend it. To retry a stopped run, explicitly write a new prompt. Separate headings can run concurrently; a heading accepts one turn at a time. Save the note normally to retain the session reference and responses.

## Design

- Hidden JSON metadata immediately after the H2 stores the backend, session key and working directory. Keep this line when moving a section.
- Pi JSONL sessions live under `stdpath('state')/agent-notes/pi/`. The adapter resumes the existing file and refuses to silently start over when an answered heading has lost its history.
- Only the submitted prompt block is sent automatically. Pi's existing models, skills, tools and extensions are used, including the ability to modify files in its working directory.
- Extmarks anchor writes in the live buffer; updates are batched. Editing elsewhere is fine, but keep the response block and heading metadata in place while streaming.
- `pi.lua` owns the protocol; `init.lua` owns note parsing and UI. Other backends can implement `run(opts, callbacks) -> abort`.

## Limitations

- Pending prompts are sent explicitly, one at a time. No automatic queue dispatch, session picker, images or live agent-driven note editing yet.
- Standard Pi select, confirm and input dialogs use `vim.ui`; multiline extension editors are cancelled. Custom TUI components are unsupported. Ordinary conversational prompts are the supported workflow.
- Sessions are local to Neovim state. Syncing Markdown alone does not sync conversation history. Do not run the same session simultaneously in two Neovim instances.
- Claude Code and Codex adapters are not implemented yet.

## Smoke test

1. Create a Markdown note with two H2 headings, each containing an `@ai:` prompt. From the first heading, press `_aa`, select a working directory and check that streaming stays in the first section.
2. Press `_ar`, write a multiline follow-up with bullets and submit it. Verify that `_aa` does not resend answered prompts.
3. Send under the second heading and check that its context is independent. Edit the first section while the second streams.
4. Save, restart Neovim and ask a follow-up under the first heading. Verify that Pi remembers the previous conversation.
5. Cancel a turn with `_ax`. Verify that the stopped status is visible and the next prompt can be sent.
6. Delete a response block during streaming or close the note. Verify that the agent stops instead of writing into an unrelated section.

References: [Pi RPC](https://docs.pi.dev/latest/rpc), [RPC commands](https://docs.pi.dev/latest/rpc-commands), [extension UI](https://docs.pi.dev/latest/rpc-extension-ui).
