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

Save the note normally. Agent sessions are stored separately from Markdown; syncing the note does not sync its session.
