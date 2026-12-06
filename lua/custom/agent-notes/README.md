# Agent Notes

Linkarzu-inspired AI sessions in Markdown notes. Uses Pi via ACP v1 and a local MCP bridge for live note edits.

## Setup

Use [pi-acp](https://github.com/svkozak/pi-acp) alongside a recent Pi release with `registerMcpServer` and Node.js 22+. The `pi-acp` command must be on PATH.

```sh
npm install -g pi-acp
```

Uses existing Snacks UI, Zoxide, ripgrep, Lualine and Markdown folding. No additional Neovim plugins. Install the companion Pi extension in `~/.pi/agent/extensions/agent-notes.ts` (managed by the AI configuration). It registers the note MCP server from `AGENT_NOTES_MCP` only for note sessions, because pi-acp does not forward ACP MCP descriptors. Regular Pi sessions are unaffected.

## Workflow

```markdown
## Home automation

- Install MQTT broker
- Configure Zigbee2MQTT

@ai: Prioritise the tasks above.
- Explain dependencies
```

Press `_aa` anywhere in the H2 and choose a working directory. Each heading starts its own resumable ACP session. Submitted prompts and answers move into a foldable, newest-first `### AI log`. Write another prompt during a run; pending prompts are submitted in order after a successful turn, when you are back in normal mode. Errors stop the queue.

| Key | Action |
| --- | --- |
| `_aa` | Submit pending prompts |
| `_ar` | Insert a reply at the cursor |
| `_an` | Start a new idea in this note |
| `_ax` | Cancel an active or queued turn |
| `_aq` | Answer a pending question |
| `_ad` | Review the selected or latest turn's changes |
| `_ah` | Browse ideas in the note directory |
| `_ap` | Browse pending ideas |

`@ai;` and `- @ai:` also work. All actions have `:AgentNote...` commands. Questions can be dismissed and answered later with `_aq`. The note and Lualine show activity; completion uses a notification, not an automatic popup. Save your notes normally.

## Live editing

The agent receives `read_section`, `edit_section`, `replace_section`, `rename_section`, and `ask_user`. The document module checks revisions and preserves pending prompts, logs, metadata and neighboring headings. Changes stay in the live buffer and are undoable. Per-turn diffs include note edits and any project diffs reported by ACP.

Use only trusted agents: MCP section limits do not sandbox their filesystem or shell tools.

## Design

- `document.lua`: Markdown parsing, prompt/log operations, revision checks and edit boundaries.
- `init.lua`: commands, session coordination, queue and streaming.
- `acp.lua`: agent transport and session persistence.
- `mcp.lua`: agent-independent stdio tool bridge.
- `ui.lua`: existing picker integration, questions, diff and history views.

ACP is the only backend. The draft previously used a different ACP adapter; start with a fresh test note if you tested that version. ACP session IDs are adapter-specific. Sessions and diffs live under `stdpath('state')/agent-notes/`; diffs can contain sensitive project content. Syncing Markdown alone does not sync sessions. Avoid opening the same session in multiple editors. Other ACP agents must support client-provided MCP and session restoration; Claude Code and Codex remain untested.

Optional settings:

```lua
vim.g.agent_notes_acp_command = { 'pi-acp' }
-- vim.g.agent_notes_root = '~/Documents/Note Taking/Work-Zettelkasten/Dailies'
-- vim.g.agent_notes_conceal_metadata = false
```

## Deliberately omitted

Native RPC compatibility, importing terminal conversations, automatic image embedding, duplicate tool transcripts, automatic completion dialogs, daily pending reminders, task conversion, automatic cross-day moves and archive/restore. Use existing Pi history, Obsidian, normal Markdown folds and manual note editing instead. This is a draft; the old native RPC and inline-chat formats were never released.

## Verification

```sh
nvim --headless -u NONE -l lua/custom/agent-notes/tests.lua
```

Tests cover Markdown boundaries, prompts, logs, revision checks and edit isolation. Run manually with Neovim; the implementation environment cannot execute Neovim or reach GitHub from its shell. Also verify real ACP session resumption, live edits, queues, permissions, cancellation and history on your setup.

Reference: [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest/blob/main/neovim/neobean/lua/config/modules/claude_ideas.lua).
