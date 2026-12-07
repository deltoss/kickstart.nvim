# Agent Notes

AI conversations and live note editing within Markdown H2 sections, inspired by [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest).

## Setup

Install [pi-acp](https://github.com/svkozak/pi-acp) and apply the companion Pi extension from [AI-Data](https://github.com/deltoss/AI-Data). Both are managed by AI-Data.

## Usage

```markdown
## My idea

@ai: Help me explore this idea.
```

Run `:AgentNoteSend` within the section. `:AgentNoteNew` selects a working directory up front; for a handwritten H2, `:AgentNoteDirectory` selects it before the first prompt. Discover other commands with `:command AgentNote`.

To continue an earlier daily note, put its heading link on the first nonblank line under a new H2:

```markdown
## My idea

[[2026-12-06-Sunday#My idea]]

@ai: Continue from yesterday.
```

Links resolve relative to the current note and can chain across days. Replies stay in the current note; note-editing tools target the original idea. Keep referenced headings stable. Use `:wall` to save both notes after an edit.

Use `:AgentNoteContinue` to select an earlier idea and insert the link automatically. Use `:AgentNoteImport [session-id]` in a new H2 to attach a native Pi session without copying history.

Type `@ai: /` for advertised ACP commands, including skills. Completion uses the idea's working directory and a disk cache under `stdpath('cache')/agent-notes/commands`. On a cache miss, a short-lived ACP session discovers commands without sending a prompt; the adapter may leave an empty session if it cannot delete sessions. Normal turns refresh the cache. Close the original terminal session before continuing an imported session.

Save the note normally. Agent sessions are stored separately from Markdown; syncing the note does not sync its session.
