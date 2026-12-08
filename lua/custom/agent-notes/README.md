# Agent Notes

AI conversations and live note editing within Markdown ideas, inspired by [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest).

## Setup

Install [pi-acp](https://github.com/svkozak/pi-acp) and apply the companion Pi extension from [AI-Data](https://github.com/deltoss/AI-Data). Both are managed by AI-Data.

## Usage

```markdown
## AI

### My idea

@ai Help me explore this idea.
```

`:AgentNoteNew` asks for an idea name, then adds it to `## AI` or creates that section below the current section. It then asks for a working directory. For a handwritten idea, use `:AgentNoteDirectory` to choose one. Run `:AgentNoteSend` within the idea.

To continue an earlier daily note, put its heading link on the first nonblank line of a new idea:

```markdown
## AI

### My idea

[[2026-12-06-Sunday#My idea]]

@ai Continue from yesterday.
```

Links resolve relative to the current note and can chain across days. Replies stay in the current note; note-editing tools target the original idea. Keep referenced headings stable. Use `:wall` to save both notes after an edit.

Use `:AgentNoteContinue` to select an earlier idea and insert the link automatically. Use `:AgentNoteImport [session-id]` in an unbound idea to attach a native Pi session without copying history.

Type `@ai /` for advertised ACP commands, including skills. Completion uses the idea's working directory and a disk cache under `stdpath('cache')/agent-notes/commands`. On a cache miss, a short-lived ACP session discovers commands without sending a prompt; the adapter may leave an empty session if it cannot delete sessions. Normal turns refresh the cache. Close the original terminal session before continuing an imported session.

Save the note normally. Agent sessions are stored separately from Markdown; syncing the note does not sync its session.
