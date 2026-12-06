-- Run from the config root: nvim --headless -u NONE -l lua/custom/agent-notes/tests.lua
vim.opt.rtp:prepend(vim.fn.getcwd())
local root = 'lua/custom/agent-notes/'
for _, file in ipairs { 'init.lua', 'document.lua', 'ui.lua', 'acp.lua', 'mcp.lua', 'pi.lua' } do
  assert(loadfile(root .. file))
end

local doc = require 'custom.agent-notes.document'
local ui = require 'custom.agent-notes.ui'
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
assert(not pcall(doc.validate_body, sec, replacement:gsub('Follow-up', 'Changed prompt')))
assert(not pcall(doc.validate_body, sec, replacement .. '\n## Escaped section'))
assert(not pcall(doc.validate_body, sec, replacement .. '\n' .. fence))
equal('Never change this', api.nvim_buf_get_lines(buf, -2, -1, false)[1])

-- A stopped first turn can be retried without inventing missing history.
local run = doc.entry_at(sec, sec.head)
local entry = api.nvim_buf_get_lines(buf, run.row, run.row + 1, false)[1]
api.nvim_buf_set_lines(buf, run.row, run.row + 1, false, { (entry:gsub('Running)
sec = assert(doc.find(buf, id))
local _, stopped_resume = doc.prompts(sec)
equal(false, stopped_resume)
entry = api.nvim_buf_get_lines(buf, run.row, run.row + 1, false)[1]
api.nvim_buf_set_lines(buf, run.row, run.row + 1, false, { (entry:gsub('Stopped)
sec = assert(doc.find(buf, id))
local _, done_resume = doc.prompts(sec)
equal(true, done_resume)

equal('/notes/2026-12-06 - AI Archive.md', ui.archive_path('/notes/2026-12-06.md'))
equal('/notes/2026-12-06.md', ui.archive_path('/notes/2026-12-06 - AI Archive.md'))
api.nvim_buf_delete(buf, { force = true })
print('Agent Notes document smoke tests passed')
, 'Stopped')) })
sec = assert(doc.find(buf, id))
local _, stopped_resume = doc.prompts(sec)
equal(false, stopped_resume)
entry = api.nvim_buf_get_lines(buf, run.row, run.row + 1, false)[1]
api.nvim_buf_set_lines(buf, run.row, run.row + 1, false, { entry:gsub('Stopped$', 'Done') })
sec = assert(doc.find(buf, id))
local _, done_resume = doc.prompts(sec)
equal(true, done_resume)

equal('/notes/2026-12-06 - AI Archive.md', ui.archive_path('/notes/2026-12-06.md'))
equal('/notes/2026-12-06.md', ui.archive_path('/notes/2026-12-06 - AI Archive.md'))
api.nvim_buf_delete(buf, { force = true })
print('Agent Notes document smoke tests passed')
, 'Done')) })
sec = assert(doc.find(buf, id))
local _, done_resume = doc.prompts(sec)
equal(true, done_resume)

equal('/notes/2026-12-06 - AI Archive.md', ui.archive_path('/notes/2026-12-06.md'))
equal('/notes/2026-12-06.md', ui.archive_path('/notes/2026-12-06 - AI Archive.md'))
api.nvim_buf_delete(buf, { force = true })
print('Agent Notes document smoke tests passed')
, 'Stopped')) })
sec = assert(doc.find(buf, id))
local _, stopped_resume = doc.prompts(sec)
equal(false, stopped_resume)
entry = api.nvim_buf_get_lines(buf, run.row, run.row + 1, false)[1]
api.nvim_buf_set_lines(buf, run.row, run.row + 1, false, { entry:gsub('Stopped$', 'Done') })
sec = assert(doc.find(buf, id))
local _, done_resume = doc.prompts(sec)
equal(true, done_resume)

equal('/notes/2026-12-06 - AI Archive.md', ui.archive_path('/notes/2026-12-06.md'))
equal('/notes/2026-12-06.md', ui.archive_path('/notes/2026-12-06 - AI Archive.md'))
api.nvim_buf_delete(buf, { force = true })
print('Agent Notes document smoke tests passed')
