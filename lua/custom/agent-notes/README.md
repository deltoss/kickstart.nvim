# Agent Notes

Linkarzu-style AI ideas in your Markdown daily notes. Pi is the default agent, using ACP v1 for sessions and standard MCP tools for live edits. No custom Pi extension, Python, Kitty, or macOS dependency.

## Setup

Install [openma-pi-acp](https://github.com/openma-ai/pi-acp) alongside your existing Pi installation (Pi >=1.3, <2; Node.js >=22.19). The adapter must be on PATH.

```sh
npm install -g @openma/pi-acp
```

Uses the config's existing Neovim 0.12+, Snacks UI, Zoxide, ripgrep, Lualine, Obsidian daily notes and Markdown folding. No additional Neovim plugins. Trust the projects you use in Pi first.

## Workflow

```markdown
## Home automation

- Install MQTT broker
- Configure Zigbee2MQTT

@ai: Prioritise the tasks above.
- Explain dependencies
- Keep the plan short
```

Press `_aa` anywhere in the heading. Choose the working directory, then a new or existing conversation if available. Prompts move into a newest-first `### AI log`, which can be folded normally. The editable note content stays above it. Write another prompt while Pi works; it runs automatically after a successful turn once you leave insert mode. Use `_ax` to stop the current turn or queue. Errors stop automatic dispatch; pending prompts remain in the note.

| Key | Action |
| --- | --- |
| `_aa` | Summon the agent / submit pending prompts |
| `_ar` | Insert a context-aware reply at the cursor |
| `_ax` | Cancel the current or queued turn |
| `_aq` | Answer a deferred question, even from a code buffer |
| `_an` | New idea / convert the current checklist item |
| `_av` | Conversation and recorded tool activity |
| `_ad` | Review changes for the selected or latest turn |
| `_ah` | Browse ideas across daily notes |
| `_ap` | Browse pending ideas |
| `_au` | Archive / restore the current idea |
| `_aA` | Archive completed ideas in the current note |

All actions also have `:AgentNote...` commands. The `_an` action uses your existing `:Obsidian today` when invoked from an older daily note. `@ai;` and `- @ai:` also work. Pasted local Markdown images and Obsidian image embeds in prompt blocks are attached via ACP when the agent supports images. The adapter keeps its own conversation history; the hidden note comment contains the session key and directory.

Completed runs and questions appear when you are not typing or using a picker. Dismiss a question to answer it later with `_aq`. Tool diffs and bounded tool input/output are stored per turn in local Neovim state and can be viewed after restarting. Lualine reports active turns and waiting questions. The note heading shows the current directory and status; metadata is concealed.

History searches the current note's directory by default, rather than indexing the entire vault. Today's dated daily note warns once per day about pending ideas in older notes. Archive moves save both Markdown files (destination first) and create an index in the original note. Archive files sit beside the original, preserving relative attachment paths.

## Live note tools

| Tool | Purpose |
| --- | --- |
| `read_section` | Read unsaved body and revision; optional conversation log |
| `read_note` | Read the current note when broader context is needed |
| `edit_section` | Replace an exact unique substring |
| `replace_section` | Rewrite the editable body |
| `append_section` | Append content or insert newest-first H3 reports |
| `rename_section` | Rename the active idea; automatically name placeholders |
| `ask_user` | Clarification with optional choices and free-text reply |

Edits require a current revision and preserve pending prompt blocks, transcript, metadata and adjacent headings. They are normal undoable buffer edits, not disk writes. Agent sessions receive the MCP tools automatically. Only trusted agents should be used: section-scoped MCP tools do not sandbox the agent's ordinary filesystem or shell tools.

## Configuration

```lua
vim.g.agent_notes_acp_command = { 'openma-pi-acp' }
-- Optional: specify the daily notes directory instead of the current note's directory
-- vim.g.agent_notes_root = '~/Documents/Note Taking/Work-Zettelkasten/Dailies'
-- vim.g.agent_notes_result_popup = false
-- vim.g.agent_notes_conceal_metadata = false
```

Other ACP v1 agents that support client-provided stdio MCP and session restoration can use the same interface. Claude Code and Codex are not tested. Existing native Pi RPC metadata is still recognized, but new ideas use ACP. The Pi ACP adapter uses the MCP descriptors supplied by the client; external MCP servers from Pi's mcp.json are not automatically inherited.

Session IDs, per-turn diffs and bounded tool activity live under `stdpath('state')/agent-notes/`. They may contain sensitive project information, like the agent's own session logs. Markdown sync alone does not sync this state. Avoid opening the same session in multiple editor instances. The note UI saves both files during an archive/restore action; otherwise note edits stay in the buffer until you save.

## Parity status

The main idea workflow is implemented. Remaining differences from Linkarzu: no repository-wide write lock for simultaneous agent filesystem edits; the transcript is a floating Markdown view, not his live interactive sidebar; questions are answered individually rather than a multi-question form; a reply to an old log entry carries its context into a new entry rather than remaining visually nested beneath the original. ACP-native extension elicitation and exact Kitty/SketchyBar integrations are not implemented. Diff coverage depends on the agent's ACP tool-call content.

## Verification

```sh
nvim --headless -u NONE -l lua/custom/agent-notes/tests.lua
```

The headless test script checks module syntax, heading and fence parsing, prompt movement, stale revisions, prompt preservation and archive paths. Runtime execution was not available during implementation.

Manual integration checks: independent sessions in two headings; automatic queued follow-ups; session restoration after restarting; live note edits and concurrent user edits; image embeds; defer and answer a question; cancellation; per-turn changes; archive/restore and pending history.

References: [Claude Ideas](https://github.com/linkarzu/dotfiles-latest/blob/main/neovim/neobean/lua/config/modules/claude_ideas.lua), [ACP v1](https://agentclientprotocol.com/protocol/v1/session-setup), [MCP](https://modelcontextprotocol.io/), [Pi ACP](https://github.com/openma-ai/pi-acp).
