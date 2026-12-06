# Agent notes

Persistent AI conversations inside Markdown headings, with live section editing. Inspired by [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest).

## Setup

Install [openma-pi-acp](https://github.com/openma-ai/pi-acp) alongside Pi (Pi >=1.3, <2; Node.js >=22.19). Use your existing Pi model and credentials.

```sh
npm install -g @openma/pi-acp
```

The `openma-pi-acp` executable must be on PATH. No custom Pi extension, Python, Kitty, or separate MCP configuration is required.

## Usage

```markdown
## Home automation

- Install MQTT broker
- Configure Zigbee2MQTT
- Research bed sensors

@ai: Turn the checklist above into a prioritised plan.
```

| Markdown key | Action |
| --- | --- |
| `_aa` | Send the pending prompt under the cursor, or the first pending prompt in the current H2. |
| `_ar` | Insert a follow-up at the end of the current H2. |
| `_ax` | Cancel the active turn. |

Choose the working directory on the first turn. Follow-ups reuse the same ACP session. Responses stream into the note. Prompts can include multiple lines and bullets until a blank line, heading, quote, code fence or another prompt. `- @ai:` also works. Save the note normally.

## Live edits

Agents receive two MCP tools automatically:

- `read_section`: reads the live, unsaved body of the active H2, above its first prompt.
- `replace_section`: replaces that body using the revision returned by `read_section`. If the user changes the body in the meantime, the edit is rejected and the agent must read again.

Edits preserve the H2, metadata, prompts, replies and other sections. H3 and lower headings can be added inside the body. Changes are normal Neovim buffer edits with undo history; they are not automatically saved to disk.

The tools are scoped to the current turn. Cancellation and completion revoke access. The MCP tools are not a sandbox for the agent's ordinary filesystem or shell tools. Only use trusted agents and working directories. The bridge uses a local Neovim socket, not an HTTP listener.

## Architecture

- `init.lua`: Markdown parsing, extmark-based streaming, revision checks and UI.
- `acp.lua`: ACP v1 session lifecycle, streaming, permissions and cancellation.
- `mcp.lua`: stdio MCP bridge to the live Neovim buffer, using a separate clean Neovim process.
- `pi.lua`: legacy native Pi RPC adapter for existing notes created before ACP was introduced; no live-editing tools.

New headings default to ACP. The session ID is persisted under `stdpath('state')/agent-notes/acp/`; the hidden metadata links a heading to its local session. The configured ACP executable can be overridden before setup:

```lua
vim.g.agent_notes_acp_command = { 'openma-pi-acp' }
```

Other ACP agents can be configured with their own command if they support stdio MCP and session loading. Claude Code and Codex interoperability is not yet tested. Do not change the adapter for an existing session and expect its history to transfer.

## Limitations

- The editable region is the body above the first `@ai:` prompt. Renaming H2 headings and editing transcripts are intentionally unsupported.
- ACP v1 only. MCP tools are standard and independent of the ACP version.
- ACP permission requests are supported; extension-specific interactive UI and ACP elicitation are not implemented.
- One active turn per heading, explicit submissions only. No automatic prompt queues.
- Session history is local. Syncing the note alone does not sync the agent session.

## Smoke test

1. Create two H2 headings with independent prompts; run `_aa` from the first and check streaming.
2. Ask Pi to reorder a checklist above the first prompt. Confirm the unsaved buffer changes while the second heading and transcript remain untouched.
3. Edit the same body between read and replace; verify a stale revision is rejected. Verify ordinary undo works.
4. Run `_ar`, write a follow-up, submit, and verify the original context is retained. Confirm answered prompts cannot be submitted again accidentally.
5. Save and restart Neovim; ask a follow-up and verify session restoration without replaying old replies into the note.
6. Cancel or close the note during a turn; verify no further MCP edits are accepted.

References: [ACP v1](https://agentclientprotocol.com/protocol/v1/session-setup), [MCP](https://modelcontextprotocol.io/), [Pi ACP](https://github.com/openma-ai/pi-acp).
