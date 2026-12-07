-- Run from the config root: nvim --headless -u NONE -l lua/custom/agent-notes/tests.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local root = 'lua/custom/agent-notes/'
for _, file in ipairs { 'init.lua', 'document.lua', 'acp.lua', 'mcp.lua', 'completion.lua', 'conversation.lua', 'turn.lua', 'ideas.lua', 'sessions.lua', 'questions.lua', 'changes.lua', 'util.lua' } do
  assert(loadfile(root .. file))
end

local doc = require 'custom.agent-notes.document'
local api = vim.api
local function equal(expected, actual)
  assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

local id = string.rep('a', 64)
local meta = { id = id, backend = 'acp', cwd = vim.fn.getcwd() }
local fence = string.rep(string.char(96), 3)
local lines = {
  '# Daily Note',
  '## First idea',
  doc.meta_line(meta),
  '',
  '- Keep this task',
  fence .. 'markdown',
  '## Not a real heading',
  '@ai: Not a real prompt',
  fence,
  '',
  '@ai: First prompt',
  '- Include a detail',
  '',
  '@ai: Follow-up',
  '',
  '## Second idea',
  'Never change this',
}
local sections = doc.sections(lines)
equal(2, #sections)
equal('First idea', sections[1].title)
equal('Second idea', sections[2].title)
equal(id, sections[1].meta.id)
local prompts, resume = doc.prompts(sections[1])
equal(false, resume)
equal(2, #prompts)
equal('First prompt\n- Include a detail', prompts[1].text)
equal('Follow-up', prompts[2].text)
equal({ 10, 12 }, { prompts[1].first, prompts[1].last })

local buf = api.nvim_create_buf(false, true)
api.nvim_buf_set_lines(buf, 0, -1, false, lines)
equal('First idea 2', doc.unique_title(buf, 'First idea'))
equal('New idea', doc.unique_title(buf, 'New idea'))
local sec = assert(doc.find(buf, id))
local log = doc.begin_turn(buf, sec, prompts[1])
equal('> **AI**', api.nvim_buf_get_lines(buf, log.header, log.header + 1, false)[1])
equal('> ', api.nvim_buf_get_lines(buf, log.tail, log.tail + 1, false)[1])
sec = assert(doc.find(buf, id))
equal('Follow-up', doc.prompts(sec)[1].text)
equal(log.key, doc.entry_at(sec, log.tail).key)
equal('Interrupted', doc.status(sec))

-- A tool edit must preserve the pending prompt and neighboring sections.
local first, last, body = doc.body(sec)
local revision = doc.revision(sec)
local replacement = body:gsub('Keep this task', 'Updated task')
local updated = doc.validate_body(sec, replacement)
api.nvim_buf_set_lines(buf, first, last, false, updated)
sec = assert(doc.find(buf, id))
assert(doc.revision(sec) ~= revision)
equal('Follow-up', doc.prompts(sec)[1].text)
assert(not pcall(doc.validate_body, sec, (replacement:gsub('Follow-up', 'Changed prompt'))))
assert(not pcall(doc.validate_body, sec, replacement .. '\n## Escaped section'))
assert(not pcall(doc.validate_body, sec, replacement .. '\n' .. fence))
equal('Never change this', api.nvim_buf_get_lines(buf, -2, -1, false)[1])

-- A failed initial turn does not require nonexistent history.
local run = doc.entry_at(sec, sec.head)
local entry = api.nvim_buf_get_lines(buf, run.row, run.row + 1, false)[1]
api.nvim_buf_set_lines(buf, run.row, run.row + 1, false, { (entry:gsub('Running$', 'Stopped')) })
sec = assert(doc.find(buf, id))
local _, stopped_resume = doc.prompts(sec)
equal(false, stopped_resume)
assert(doc.is_pending(sec))
entry = api.nvim_buf_get_lines(buf, run.row, run.row + 1, false)[1]
api.nvim_buf_set_lines(buf, run.row, run.row + 1, false, { (entry:gsub('Stopped$', 'Done')) })
sec = assert(doc.find(buf, id))
local _, done_resume = doc.prompts(sec)
equal(true, done_resume)

-- A stale edit must fail without changing the buffer.
local snapshot = doc.read(sec)
assert(not pcall(doc.edit, buf, sec, 'replace_section', { revision = revision, text = 'oops' }))
equal(snapshot, doc.read(assert(doc.find(buf, id))))
doc.edit(buf, sec, 'edit_section', { revision = snapshot.revision, old_text = 'Updated task', new_text = 'New task' })
sec = assert(doc.find(buf, id))
assert(doc.read(sec).text:find('New task', 1, true))
assert(not doc.read(sec).text:find('Updated task', 1, true))
equal('Never change this', api.nvim_buf_get_lines(buf, -2, -1, false)[1])
api.nvim_buf_delete(buf, { force = true })
-- Linked daily notes resolve recursively, without copying session metadata.
local directory = vim.fn.tempname()
vim.fn.mkdir(directory, 'p')
local buffers = {}
local function note(name, content)
  local path = vim.fs.joinpath(directory, name .. '.md')
  local b = vim.fn.bufadd(path)
  vim.fn.bufload(b)
  api.nvim_buf_set_lines(b, 0, -1, false, content)
  buffers[#buffers + 1] = b
  return b
end
local original = note('2026-12-05-Saturday', {
  '## First idea', doc.meta_line(meta), '', 'Canonical text', '', '## Other idea', 'Keep me',
})
local yesterday = note('2026-12-06-Sunday', {
  '## Continued', '', '[[2026-12-05-Saturday#First idea]]', '', '@ai: Earlier follow-up', '',
})
local today = note('2026-12-07-Monday', {
  '## Continued again', '', '[[2026-12-06-Sunday#Continued|Yesterday]]', '', '@ai: Today', '',
})
local linked = assert(doc.at(today, 0))
local root_buf, root_sec = doc.resolve(today, linked)
equal(original, root_buf)
equal(id, root_sec.meta.id)
equal(nil, linked.meta)
local linked_log = doc.begin_turn(today, linked, doc.prompts(linked)[1])
linked = assert(doc.at(today, 0))
equal('2026-12-06-Sunday#Continued', doc.reference(linked))
equal(linked_log.key, doc.entry_at(linked, linked_log.tail, today).key)
equal('Canonical text', api.nvim_buf_get_lines(original, 3, 4, false)[1])
local snapshot = doc.read(root_sec)
local before_today = api.nvim_buf_get_lines(today, 0, -1, false)
doc.edit(root_buf, root_sec, 'edit_section', { revision = snapshot.revision, old_text = 'Canonical text', new_text = 'Updated canonical text' })
equal(before_today, api.nvim_buf_get_lines(today, 0, -1, false))
equal('Updated canonical text', api.nvim_buf_get_lines(original, 3, 4, false)[1])
equal('Keep me', api.nvim_buf_get_lines(original, -2, -1, false)[1])
equal(nil, linked.meta)
equal(0, #doc.prompts(linked))

-- Resolve a closed note from disk, without opening its window.
local original_path = api.nvim_buf_get_name(original)
vim.fn.writefile(api.nvim_buf_get_lines(original, 0, -1, false), original_path)
api.nvim_buf_delete(original, { force = true })
root_buf, root_sec = doc.resolve(today, linked)
original = root_buf
buffers[1] = original
equal(id, root_sec.meta.id)

-- Reject missing notes, missing headings, ambiguous headings and cycles.
local broken = note('broken', { '## Broken', '[[missing#Idea]]' })
assert(not pcall(doc.resolve, broken, doc.at(broken, 0)))
api.nvim_buf_set_lines(broken, 1, -1, false, { '[[2026-12-05-Saturday#Missing]]' })
assert(not pcall(doc.resolve, broken, doc.at(broken, 0)))
api.nvim_buf_set_lines(broken, 1, -1, false, { '[[2026-12-05-Saturday#First idea]]' })
api.nvim_buf_set_lines(original, -1, -1, false, { '## First idea' })
assert(not pcall(doc.resolve, broken, doc.at(broken, 0)))
api.nvim_buf_set_lines(broken, 1, -1, false, { '[[2026-12-07-Monday#Continued again]]' })
api.nvim_buf_set_lines(yesterday, 2, 3, false, { '[[broken#Broken]]' })
assert(not pcall(doc.resolve, today, doc.at(today, 0)))
for _, b in ipairs(buffers) do api.nvim_buf_delete(b, { force = true }) end
vim.fn.delete(directory, 'rf')
local acp = require 'custom.agent-notes.acp'
local completion = require 'custom.agent-notes.completion'
equal('/skill:implement args\n\nInstructions', acp.prompt_text('/skill:implement args', 'Instructions'))
equal('/skill:implement \n\nInstructions', acp.prompt_text('/skill:implement', 'Instructions'))
equal('Instructions\n\nHello', acp.prompt_text('Hello', 'Instructions'))
equal('/skill:implement args\n\nInstructions\n\nFollow up on this earlier exchange:\nEarlier',
  acp.prompt_text('/skill:implement args', 'Instructions', 'Earlier'))
equal('/skill:impl', completion.prefix('@ai: /skill:impl'))
equal('/skill:', completion.prefix('- @ai: /skill:'))
equal('/', completion.prefix('@ai: /'))
equal('/compact', completion.prefix('@ai: /compact'))
equal('/name New title', acp.prompt_text('/name New title', 'Instructions'))
equal(nil, completion.prefix('Some other /skill:'))
equal(nil, completion.prefix('@ai: /skill:implement args'))
local imported = vim.tbl_extend('force', meta, { imported = true })
local _, imported_resume = doc.prompts(doc.sections({ '## Imported', doc.meta_line(imported), '@ai: Continue' })[1])
equal(true, imported_resume)
equal('[[yesterday#Idea]]', doc.link(vim.fs.joinpath(directory, 'today.md'), vim.fs.joinpath(directory, 'yesterday.md'), 'Idea'))
-- Commands are scoped by adapter and project. No actual ACP processes in tests.
local skill_buf = api.nvim_create_buf(false, true)
local line = '@ai: /'
local cmd = { 'test-acp' }
local previous_command = vim.g.agent_notes_acp_command
vim.g.agent_notes_acp_command = cmd
local project = vim.fn.tempname()
local project_meta = vim.tbl_extend('force', meta, { cwd = project })
local real_run = acp.run
local requests = 0
local discovered
acp.run = function(opts, callbacks)
  requests = requests + 1
  equal(true, opts.discover)
  equal(project, opts.cwd)
  discovered = callbacks
end
api.nvim_buf_set_lines(skill_buf, 0, -1, false, { '## Idea', doc.meta_line(project_meta), line })
local results, second
local ctx = { bufnr = skill_buf, cursor = { 3, #line }, line = line }
completion.new():get_completions(ctx, function(result) results = result.items end)
completion.new():get_completions(ctx, function(result) second = result.items end)
equal(1, requests)
discovered.commands({
  { name = 'skill:implement', description = 'Implement a task' },
  { name = 'compact', description = 'Compact the session' },
})
discovered.done()
equal(2, #results)
equal(results, second)
equal('/skill:implement', results[1].label)
equal('/compact', results[2].label)
equal('/skill:implement ', results[1].textEdit.newText)
equal(5, results[1].textEdit.range.start.character)
-- Reload module to prove disk cache survives a fresh memory cache.
package.loaded['custom.agent-notes.completion'] = nil
local reloaded = require 'custom.agent-notes.completion'
reloaded.new():get_completions(ctx, function(result) results = result.items end)
equal(2, #results)
equal(1, requests)
local linked_dir = vim.fn.tempname()
vim.fn.mkdir(linked_dir, 'p')
local root_note = vim.fn.bufadd(vim.fs.joinpath(linked_dir, 'root.md'))
vim.fn.bufload(root_note)
api.nvim_buf_set_lines(root_note, 0, -1, false, { '## Original', doc.meta_line(project_meta) })
api.nvim_buf_set_name(skill_buf, vim.fs.joinpath(linked_dir, 'today.md'))
api.nvim_buf_set_lines(skill_buf, 0, -1, false, { '## Continued', '[[root#Original]]', line })
reloaded.new():get_completions(ctx, function(result) results = result.items end)
equal(2, #results)
equal(1, requests)
api.nvim_buf_delete(root_note, { force = true })
vim.fn.delete(linked_dir, 'rf')
api.nvim_buf_set_lines(skill_buf, 0, -1, false, { '## Idea', doc.meta_line(project_meta), line })
local other = vim.tbl_extend('force', project_meta, { cwd = project .. '-other' })
api.nvim_buf_set_lines(skill_buf, 1, 2, false, { doc.meta_line(other) })
acp.run = function(opts, callbacks)
  equal(other.cwd, opts.cwd)
  callbacks.done('No advertised commands')
end
reloaded.new():get_completions(ctx, function(result) results = result.items end)
equal(0, #results)
acp.run = real_run
vim.g.agent_notes_acp_command = previous_command
local cache_id = vim.fn.sha256(vim.fs.normalize(project) .. '\n' .. vim.json.encode(cmd))
vim.fn.delete(vim.fs.joinpath(vim.fn.stdpath 'cache', 'agent-notes', 'commands', cache_id .. '.json'))
api.nvim_buf_delete(skill_buf, { force = true })
-- Exercise turn lifecycle without invoking an LLM or adapter.
local turn = require 'custom.agent-notes.turn'
local review = require 'custom.agent-notes.changes'
local turn_buf = api.nvim_create_buf(false, true)
api.nvim_buf_set_lines(turn_buf, 0, -1, false, {
  '## Active idea', doc.meta_line(meta), '', '@ai: Test', '', '## Neighbor', 'Keep me',
})
local turn_section = doc.at(turn_buf, 0)
local finish_count, final_status = 0, nil
local callbacks
local real_save_diff = review.save_diff
review.save_diff = function() end
acp.run = function(_, handlers)
  callbacks = handlers
  return function() handlers.done('Cancelled') end
end
local namespace = api.nvim_create_namespace('agent-notes-test')
local state = turn.new {
  buf = turn_buf, section = turn_section, item = doc.prompts(turn_section)[1],
  root_buf = turn_buf, root = turn_section, namespace = namespace, command = { vim.v.progpath },
  on_change = function() end, on_commands = function() end, on_warning = error,
  on_done = function(err, _, status)
    assert(not err, err)
    finish_count = finish_count + 1
    final_status = status
  end,
}
state.run()
callbacks.text('Hello\nWorld')
callbacks.done()
callbacks.done()
equal(1, finish_count)
equal('Done', final_status)
equal(nil, state.token)
equal('Done', doc.status(doc.at(turn_buf, 0)))
assert(table.concat(api.nvim_buf_get_lines(turn_buf, 0, -1, false), '\n'):find('> Hello\n> World', 1, true))
equal(0, #api.nvim_buf_get_extmarks(turn_buf, namespace, 0, -1, {}))
equal('Keep me', api.nvim_buf_get_lines(turn_buf, -2, -1, false)[1])
api.nvim_buf_delete(turn_buf, { force = true })
acp.run = real_run
review.save_diff = real_save_diff
-- An async directory or import picker must follow a moved heading, not its old row.
local picker_buf = api.nvim_create_buf(false, true)
api.nvim_buf_set_lines(picker_buf, 0, -1, false, { '## Unbound', '@ai: Test' })
local choose = doc.track_unbound_heading(picker_buf, doc.at(picker_buf, 0))
api.nvim_buf_set_lines(picker_buf, 0, 0, false, { '# Daily Note', '' })
equal(2, choose(true).head)
local cancel = doc.track_unbound_heading(picker_buf, doc.at(picker_buf, 2))
equal(nil, cancel(false))
local stale = doc.track_unbound_heading(picker_buf, doc.at(picker_buf, 2))
api.nvim_buf_set_lines(picker_buf, 3, 3, false, { doc.meta_line(meta) })
assert(not pcall(stale, true))
api.nvim_buf_delete(picker_buf, { force = true })

-- Loading the entry point registers all feature commands without starting an agent.
local agent_notes = require 'custom.agent-notes'
agent_notes.setup()
for _, name in ipairs { 'Send', 'Reply', 'Abort', 'Question', 'Changes', 'History', 'Pending', 'New', 'Continue', 'Directory', 'Import' } do
  equal(2, vim.fn.exists(':AgentNote' .. name))
end
equal('function', type(agent_notes.note_tool))
equal('', agent_notes.statusline())
print('Agent Notes document smoke tests passed')
