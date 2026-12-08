# Agent Notes

Build a Neovim workflow for collaborating with AI agents directly inside Markdown notes, inspired by [Linkarzu's Claude Ideas](https://youtu.be/6hhzBRIdEKk).

I want to use my daily notes as a space for thinking, planning, learning and working with AI, without switching to a separate chat interface.

## Features

- Treat each H2 heading as an independent idea with its own conversation and project directory.
- Write prompts directly in the note and stream responses into a foldable conversation log.
- Let the agent edit the idea in place while I continue working elsewhere in the note.
- Support concurrent conversations, queued prompts, cancellation and unobtrusive status indicators.
- Resume ideas across days using links to earlier notes, retaining the original conversation and project context.
- Browse previous and pending ideas, and import existing agent sessions into notes.
- Support multiple AI agents through ACP, with Pi as the initial focus.
- Discover and autocomplete the skills and commands available to the agent in the idea's project.
- Let agents ask questions that I can answer immediately or defer until later.
- Allow me to review changes made by the agent.

Keep notes readable in Obsidian and usable as ordinary Markdown. Integrate naturally with the existing Neovim configuration.

Prioritise simplicity, readability and maintainability. Keep the feature self-contained, with code organised around features and minimal dependencies. Choose implementation details and keybindings that suit the target setup.
