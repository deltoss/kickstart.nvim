# Agent Notes

AI conversations and live note editing within Markdown H2 sections, inspired by [Linkarzu's Claude Ideas](https://github.com/linkarzu/dotfiles-latest).

## Setup

Install [pi-acp](https://github.com/svkozak/pi-acp) and apply the companion Pi extension from [AI-Data](https://github.com/deltoss/AI-Data). Both are managed by AI-Data.

## Usage

```markdown
## My idea

@ai: Help me explore this idea.
```

Run `:AgentNoteSend` within the section. Discover other commands with `:command AgentNote`.

To continue an earlier daily note, put its heading link on the first nonblank line under a new H2:

```markdown
## My idea

[[2026-12-06-Sunday#My idea]]

@ai: Continue from yesterday.
```

Links resolve relative to the current note and can chain across days. Replies stay in the current note; note-editing tools target the original idea. Keep referenced headings stable. Use `:wall` to save both notes after an edit.

Use `:AgentNoteContinue` to select an earlier idea and insert the link automatically. Use `:AgentNoteImport [session-id]` in a new H2 to attach a native Pi session without copying history.

Invoke skills with `@ai: /skill:name`. Blink completion uses skill commands advertised during turns in the selected working directory. It is cached in memory for the current Neovim instance; no background agent is started. Close the original terminal session before continuing an imported session.

Save the note normally. Agent sessions are stored separately from Markdown; syncing the note does not sync its session.
