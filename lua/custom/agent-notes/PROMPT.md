# Reproduce Agent Notes

Implement a Neovim feature for having AI conversations directly inside Markdown notes, inspired by [Linkarzu's Claude Ideas](https://youtu.be/6hhzBRIdEKk).

## Idea

I use Obsidian daily notes and edit them in Neovim. I want to think, plan, investigate code and work with AI agents without leaving the note or maintaining a separate chat interface.

Each H2 heading represents an independent idea with its own agent conversation and project working directory. The note remains ordinary Markdown that I can read and edit in Obsidian. The agent should be able to answer in the note, edit the idea in place and work on the associated project.

## Workflow

- Create an idea or use an existing H2. Select its working directory from the current directory, note directory, Zoxide history or a manually entered path. Select it before writing the first prompt when creating an idea through the feature.
- Write a prompt using `@ai: ...` (also accept `@ai;` and prompts inside list items). Support multiline prompts and a command to insert a reply near the cursor.
- Submit the prompt explicitly. Stream the response into a foldable, timestamped AI log within that heading, newest exchange first. Preserve the original prompt in the log.
- Reuse the heading's conversation on subsequent prompts, including after saving and restarting Neovim. Keep different headings independent, even when they use the same project.
- Allow editing other parts of the note while the agent is running. Queue multiple prompts in the same idea and process them sequentially. Allow different ideas to run concurrently, but prevent overlapping turns on the same session.
- Show running, queued, completed, pending and stopped states unobtrusively. Integrate active and unanswered-question counts into the existing statusline. Notify on completion. Support cancellation without losing the submitted prompt.
- Allow the agent to suggest a meaningful title for a new placeholder heading.
- Keep session metadata unobtrusive in Markdown, for example concealed HTML comments. Keep the agent's native conversation history separate from the note.

## Continue ideas across days

Provide a history picker for browsing previous ideas and a pending-ideas picker. Provide a continuation picker that inserts a new H2, a reference to the previous idea and an empty prompt in today's note.

Support manually written Obsidian heading links as well:

```markdown
## Backend refactoring

[[2026-12-06-Sunday#Backend refactoring]]

@ai: Continue from yesterday.
```

Resolve links recursively to the original idea and reuse its session and working directory. Resolve relative paths in the daily-note directory, with an optional configured notes root for browsing. Read live buffers when available and load closed notes without switching windows. Detect missing or ambiguous targets and circular references.

Write new conversation logs in the current note, but direct live idea edits to the original heading. Keep referenced headings stable. Do not duplicate session metadata or copy old transcripts into today's note.

## Agent integration and session import

Use the Agent Client Protocol (ACP) as the agent interface. Prioritise Pi through the existing `svkozak/pi-acp` adapter, while keeping the core compatible with other ACP agents such as Claude Code and Codex. Make the adapter command configurable. Reuse existing dependencies instead of introducing a new agent framework.

Support attaching an existing agent session to a fresh H2, either by selecting from a native session picker or supplying a session ID. Use ACP session listing and loading/resumption where supported. Preserve the session's original working directory and history without copying the transcript into Markdown. Prevent accidental replacement of an existing session or duplicate attachment of the same session. Do not continue a session concurrently from its original terminal.

## Skills and slash commands

Support explicit native skill invocation, including skills that disable automatic model invocation. For Pi, this includes `@ai: /skill:implement`. Preserve native slash-command syntax and arguments.

Provide autocomplete for all commands advertised through ACP's `available_commands_update`, not just commands with Pi's `skill:` prefix. Reuse Blink completion.

- Discover commands using the working directory assigned to the idea, not Neovim's current directory or the notes directory. Linked ideas inherit the original working directory.
- Persist a disposable cache under Neovim's standard cache directory, keyed by adapter and working directory. Reuse it across ideas and Neovim restarts.
- On a cold cache, start a short-lived ACP session on demand, collect advertised commands without sending an LLM prompt, then close and delete only the temporary session when supported.
- Refresh the cache during normal turns. Avoid duplicate discovery processes for the same project.
- Keep discovery agent-agnostic. Do not scan skill files or depend on Pi-specific RPC/CLI discovery. No persistent background sessions solely for autocomplete.

## Live note editing and questions

Expose the current idea to the agent through a small MCP server connected to the live Neovim buffer.

- Read the heading, editable body and revision; support targeted edits, whole-body replacement and heading renaming.
- Apply changes directly to the buffer, respecting Neovim undo. Protect neighboring headings, pending prompts, session metadata and conversation logs. Reject stale revisions, ambiguous replacements and edits after the turn ends.
- Support clarifying questions with selectable options or free text. Handle ACP permission requests as well. Allow questions to be deferred and answered later without interrupting editing.
- Provide a per-turn diff viewer for note edits and agent-reported project changes.

Scope the MCP bridge to the active turn and intended section. Do not treat it as a sandbox for the agent's ordinary filesystem or shell tools.

The Pi adapter may not forward ACP MCP server descriptors. Verify the installed adapter's behavior. If needed, use a minimal Pi extension in the separate AI-Data configuration repo to register the note MCP server from the environment only during Agent Notes sessions. Preserve ordinary Pi behavior and standard ACP descriptors.

## Neovim integration

Use the existing configuration and picker integrations rather than building a new UI. Provide discoverable `:AgentNote...` commands with Markdown-local mappings, avoiding existing mapping conflicts.

| Mapping | Action |
| --- | --- |
| `_an` | New idea |
| `_aa` | Submit prompt |
| `_ar` | Insert reply |
| `_ac` | Continue earlier idea |
| `_ah` | Browse history |
| `_ap` | Browse pending ideas |
| `_aq` | Answer a question |
| `_ad` | Review changes |
| `_ax` | Cancel a turn |

Also expose `:AgentNoteDirectory` and `:AgentNoteImport [session-id]`.

## Implementation principles

- Use idiomatic, readable Lua and native Neovim APIs. Target Neovim 0.12+.
- Keep all feature implementation under `lua/custom/agent-notes/` in the existing Neovim config, with minimal integration changes elsewhere.
- Organise by cohesive features: conversations, ideas, sessions, questions, change review and completion. Isolate shared Markdown operations and ACP/MCP infrastructure. Keep the entry point thin.
- Prefer simple module interfaces, local state, clear ownership and explicit error handling. Reuse existing functionality. Avoid unnecessary abstractions, dependencies and configuration.
- Keep subprocesses asynchronous, time-bounded where appropriate and cleaned up on cancellation or buffer unload. Track live sections with extmarks so edits elsewhere cannot redirect streamed output or note edits.
- Store durable session mappings separately from disposable command caches. Work on Linux and Windows.
- Keep documentation minimal. No separate chat UI, transcript viewer, context-usage monitor, background scheduler or remote-control integration. Use normal note saving and existing Markdown folding.

## Verification

Inspect the existing config before implementing. Check the current ACP adapter and Pi extension APIs against their documentation/source.

Add focused headless Neovim tests for Markdown boundaries, prompt extraction, session isolation, recursive links, stale edits, streaming and cleanup, session import, command discovery and cache persistence. Provide a manual smoke test for the real agent integration, including live MCP edits, resuming yesterday's idea after restarting Neovim, skill autocomplete, native skill invocation, deferred questions and cancellation.

Implement the feature end to end. Report changed files, setup requirements, how to test and any unverified behavior. Do not claim tests passed unless they were actually executed.
