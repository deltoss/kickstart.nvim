local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local sessions = require 'custom.agent-notes.sessions'
local acp = require 'custom.agent-notes.acp'
local completion = require 'custom.agent-notes.completion'
local turn = require 'custom.agent-notes.turn'
local questions = require 'custom.agent-notes.questions'
local review = require 'custom.agent-notes.changes'
local util = require 'custom.agent-notes.util'

local guarded, warn = util.guarded, util.warn
local marks = api.nvim_create_namespace 'agent-notes'
local decorations = api.nvim_create_namespace 'agent-notes-display'
local active, queued, refreshing = {}, {}, {}

local function line_at(buf, row)
  return api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
end

-- Active and queued turns use extmarks to track their source section.
local function in_section(work, buf, sec)
  if not work or work.buf ~= buf or not work.mark then return false end
  local pos = api.nvim_buf_get_extmark_by_id(buf, marks, work.mark, { details = true })
  return #pos > 0 and not pos[3].invalid and pos[1] >= sec.head and pos[1] < sec.last
end

local function work_in_section(items, buf, sec)
  for _, work in pairs(items) do
    if in_section(work, buf, sec) then return work end
  end
end

local function refresh(buf)
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].filetype ~= 'markdown' then return end
  api.nvim_buf_clear_namespace(buf, decorations, 0, -1)
  local found
  for _, sec in ipairs(doc.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    local ref = doc.reference(sec)
    if sec.meta or ref then
      local id = sec.meta and sec.meta.id
      local state = id and active[id] or work_in_section(active, buf, sec)
      local waiting = id and queued[id] or work_in_section(queued, buf, sec)
      local status = doc.status(sec)
      if state then
        status = state.status
      elseif waiting then
        status = 'Queued'
      elseif doc.is_pending(sec) then
        status = 'Pending'
      end
      local hl = state and 'DiagnosticInfo' or status == 'Done' and 'DiagnosticOk'
        or (status == 'Pending' or status == 'Stopped' or status == 'Interrupted') and 'DiagnosticWarn' or 'Comment'
      api.nvim_buf_set_extmark(buf, decorations, sec.head, 0, {
        virt_text = { { ' [' .. status .. '] ', hl }, { ref and 'Linked idea' or vim.fn.fnamemodify(sec.meta.cwd, ':~'), 'Comment' } },
        virt_text_pos = 'eol',
      })
      if sec.meta then found = true end
      if sec.meta and vim.g.agent_notes_conceal_metadata ~= false then
        api.nvim_buf_set_extmark(buf, decorations, sec.head + 1, 0, {
          end_row = sec.head + 2, end_col = 0, conceal_lines = '', priority = 200,
        })
      end
    end
  end
  if found and vim.g.agent_notes_conceal_metadata ~= false then
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      if vim.wo[win].conceallevel < 2 then vim.wo[win].conceallevel = 2 end
    end
  end
end

local function refresh_later(buf)
  if refreshing[buf] then return end
  refreshing[buf] = true
  vim.defer_fn(function()
    refreshing[buf] = nil
    refresh(buf)
  end, 150)
end

function M.statusline()
  local running, waiting = vim.tbl_count(active) + vim.tbl_count(queued), questions.count()
  if running == 0 and waiting == 0 then return '' end
  return ('AI: %d%s'):format(running, waiting > 0 and (' | ? ' .. waiting) or '')
end

-- The bridge only has access to the turn-specific, live section tools.
function M.note_tool(token, name, args)
  assert(type(token) == 'string' and token ~= '', 'Missing turn token')
  for _, state in pairs(active) do
    if state.token == token and state.note_tool then
      return state.note_tool(name, args or {})
    end
  end
  error 'This agent turn is no longer active'
end

local start
local function dispatch(buf, sec, expected_id)
  local prompts, resume = doc.prompts(sec)
  if not prompts[1] then return end
  local root_buf, root = doc.resolve(buf, sec)
  local id = root.meta.id
  assert(not expected_id or id == expected_id, 'Queued idea session changed')
  if active[id] or queued[id] then
    local work = active[id] or queued[id]
    if in_section(work, buf, sec) then
      vim.notify 'Agent is running or queued; pending prompts will follow automatically'
    else
      vim.notify 'This idea is running in another section; submit here when it finishes'
    end
    return
  end
  start(buf, sec, prompts[1], root_buf, root, resume or doc.reference(sec) ~= nil)
end

local function clear_queue(id)
  local work = queued[id]
  queued[id] = nil
  if work and api.nvim_buf_is_valid(work.buf) then
    api.nvim_buf_del_extmark(work.buf, marks, work.mark)
  end
end

local function drain_queue()
  if not next(queued) or api.nvim_get_mode().mode ~= 'n'
    or api.nvim_win_get_config(api.nvim_get_current_win()).relative ~= '' then
    return
  end
  for id, work in pairs(queued) do
    local buf = work.buf
    local pos = api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_extmark_by_id(buf, marks, work.mark, { details = true }) or {}
    clear_queue(id)
    if #pos > 0 and not pos[3].invalid and vim.bo[buf].modifiable then
      guarded(function()
        local sec = doc.at(buf, pos[1])
        assert(sec and sec.head == pos[1] and doc.reference(sec) == work.ref, 'Queued idea changed')
        dispatch(buf, sec, id)
      end)()
      refresh_later(buf)
    end
  end
end

local function continue_queue(buf, sec, id)
  if not sec or #doc.prompts(sec) == 0 then return end
  local mark = api.nvim_buf_set_extmark(buf, marks, sec.head, 0, {
    end_row = sec.head, end_col = #line_at(buf, sec.head), invalidate = true, undo_restore = false,
  })
  queued[id] = { buf = buf, mark = mark, ref = doc.reference(sec) }
  vim.schedule(drain_queue)
end

start = function(buf, sec, item, root_buf, root, resume)
  local meta = root.meta
  local id = meta.id
  local command = acp.command()
  local function refresh_idea()
    refresh_later(buf)
    if root_buf ~= buf then refresh_later(root_buf) end
  end
  local state = turn.new {
    buf = buf, section = sec, item = item, root_buf = root_buf, root = root,
    resume = resume, command = command, namespace = marks,
    on_change = refresh_idea,
    on_warning = warn,
    on_commands = function(commands) completion.cache(meta.cwd, command, commands) end,
    on_done = function(err, latest, status)
      active[id] = nil
      refresh_idea()
      if err then return warn(err) end
      vim.notify('Agent notes: ' .. (latest and latest.title or sec.title) .. ' ' .. status:lower())
      continue_queue(buf, latest, id)
    end,
  }
  active[id] = state
  state.run()
end

function M.send()
  local buf, sec = doc.current()
  assert(doc.prompts(sec)[1], 'Write an @ai: prompt first (_ar)')
  if sec.meta or doc.reference(sec) then
    return dispatch(buf, sec)
  end
  sessions.bind_directory(buf, sec, function(target, section)
    refresh_later(target)
    dispatch(target, section)
  end)
end

function M.reply()
  local buf, sec, row = doc.current()
  local at, indent = doc.reply_row(sec, row)
  api.nvim_buf_set_lines(buf, at, at, false, { '', indent .. '@ai: ', '' })
  api.nvim_win_set_cursor(0, { at + 2, 0 })
  pcall(vim.cmd, 'normal! zv')
  vim.cmd 'startinsert!'
end

function M.abort()
  local buf, sec = doc.current()
  local root_buf, root = doc.resolve(buf, sec)
  local id = root.meta.id
  assert(active[id] or queued[id], 'No running or queued turn here')
  local work = active[id] or queued[id]
  clear_queue(id)
  if active[id] and active[id].abort then
    active[id].abort()
  end
  refresh_later(work.buf)
  refresh_later(root_buf)
end

function M.changes()
  local buf, sec, row = doc.current()
  local _, root = doc.resolve(buf, sec)
  local id = root.meta.id
  local run = doc.entry_at(sec, row, buf)
  assert(run, 'No conversation entry here')
  local state = active[id]
  local diff
  if state and state.run_key == run.key then
    diff = table.concat(state.diffs(), '\n\n')
  else
    diff = review.read_diff(id, run.key)
  end
  assert(diff ~= '', 'No changes recorded for this turn')
  review.show(diff)
end

M.refresh = refresh_later

function M.setup(group)
  api.nvim_create_autocmd({ 'BufWinEnter', 'TextChanged', 'InsertLeave', 'FileChangedShellPost' }, {
    group = group, pattern = '*.md',
    callback = function(event) refresh_later(event.buf) end,
  })
  api.nvim_create_autocmd({ 'ModeChanged', 'WinEnter', 'CursorHold' }, {
    group = group,
    callback = function()
      if next(queued) or questions.count() > 0 then
        vim.schedule(function()
          drain_queue()
          questions.maybe_present()
        end)
      end
    end,
  })
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    callback = function(event)
      for id, work in pairs(queued) do
        if work.buf == event.buf then clear_queue(id) end
      end
      for _, state in pairs(active) do
        if (state.buf == event.buf or state.root_buf == event.buf) and state.abort then state.abort() end
      end
    end,
  })
end

return M
