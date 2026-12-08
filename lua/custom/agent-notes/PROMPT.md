# Agent Notes

Build a Neovim workflow for collaborating with AI agents directly inside Markdown notes, inspired by [Linkarzu's Claude Ideas](https://youtu.be/6hhzBRIdEKk).

I want to use my daily notes as a space for thinking, planning, learning and working with AI, without switching to a separate chat interface.

## Requirements

- **Ideas** ⟶ Treat each H3 under `## AI` as a separate idea with its own conversation and project directory. Keep ordinary note sections separate.
- **New ideas** ⟶ Ask for a name and working directory. Reuse `## AI` if it exists. Otherwise, create it below the current section without splitting that section.
- **Prompts** ⟶ Write `@ai` prompts directly in the note, without a colon. Drafting and sending are separate actions. Offer completion for the agent's available commands and skills.
- **Conversation log** ⟶ Stream replies into a foldable log, oldest turn first. Let me fold `You` and `AI` separately. Leave one blank line before the log and between turns, plus room to type after the final quote.
- **Notifications** ⟶ Keep the startup banner. Show agent notifications separately so they don't interrupt a reply.
- **Live editing** ⟶ Let the agent edit the idea while I work elsewhere, without overwriting unrelated changes. Let me review what it changed.
- **In-flight work** ⟶ Support concurrent conversations, queued prompts, cancellation, and unobtrusive status. A finished turn marked pending should not run again on its own.
- **Continuations** ⟶ Link to an earlier idea to resume its conversation and project context. Keep new replies in the current note. Let me browse previous and pending ideas and attach existing sessions.
- **Questions** ⟶ Show the full question above the answer field or choices. Wrap long lines and let me scroll, answer, or defer until later.
- **Agent support** ⟶ Support multiple agents through ACP, starting with Pi. Support project and session paths with spaces, including on Windows.

Keep notes readable in Obsidian and usable as ordinary Markdown. Fit the existing Neovim setup and keep dependencies minimal.
