local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local ui = require 'custom.agent-notes.ui'
local marks = api.nvim_create_namespace 'agent-notes'
local decorations = api.nvim_create_namespace 'agent-notes-display'
local active, queued, refreshing = {}, {}, {}
local acp = require 'custom.agent-notes.acp'
local completion = require 'custom.agent-notes.completion'

local function warn(message)
  vim.notify('Agent notes: ' .. tostring(message), vim.log.levels.WARN)
end

local function guarded(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then warn(err) end
  end
end

local function line_at(buf, row)
  return api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
end

local function current()
  local buf = api.nvim_get_current_buf()
  assert(vim.bo[buf].filetype == 'markdown' and vim.bo[buf].buftype == '' and vim.bo[buf].modifiable,
    'Open an editable Markdown note')
  local row = api.nvim_win_get_cursor(0)[1] - 1
  local sec = doc.at(buf, row)
  assert(sec and sec.title ~= 'Daily Note', 'Place the cursor under an idea H2')
  assert(not sec.meta_error, sec.meta_error)
  return buf, sec, row
end

local function agent_command()
  return vim.g.agent_notes_acp_command or { 'pi-acp' }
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
  local running, waiting = vim.tbl_count(active) + vim.tbl_count(queued), ui.question_count()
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
  local ref = doc.reference(sec)
  assert(vim.bo[buf].modifiable and vim.bo[root_buf].modifiable, 'Idea notes must be editable')
  assert(vim.fn.isdirectory(meta.cwd) == 1, 'Working directory does not exist: ' .. meta.cwd)
  local command = agent_command()
  assert(type(command) == 'table' and type(command[1]) == 'string' and vim.fn.executable(command[1]) == 1,
    'Install the ACP adapter: npm install -g pi-acp')
  local address = vim.v.servername
  if address == '' or address:match(':%d+$') then
    address = vim.fn.serverstart()
  end
  local bridge = api.nvim_get_runtime_file('lua/custom/agent-notes/mcp.lua', false)[1]
  assert(bridge and address ~= '', 'Could not initialize the note bridge')

  local log = doc.begin_turn(buf, sec, item)
  local entry = api.nvim_buf_set_extmark(buf, marks, log.entry, 0, {
    end_row = log.entry, end_col = #(log.stamp .. 'Running'), invalidate = true, undo_restore = false,
  })
  local header = api.nvim_buf_set_extmark(buf, marks, log.header, 0, {
    end_row = log.header, end_col = #'> **AI**', invalidate = true, undo_restore = false,
  })
  local anchor = api.nvim_buf_set_extmark(buf, marks, log.tail, 2, { right_gravity = true, undo_restore = false })
  local state = {
    buf = buf, root_buf = root_buf, mark = entry, status = 'Running', changes = {}, answers = {}, tool_diffs = {}, run_key = log.key,
  }
  active[id] = state
  local expected_tail = '> '
  local pending, response = {}, {}
  local scheduled, closed, stream_error

  local function position()
    if not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, marks, anchor, {})
    local head = api.nvim_buf_get_extmark_by_id(buf, marks, header, { details = true })
    local run = api.nvim_buf_get_extmark_by_id(buf, marks, entry, { details = true })
    local section = #run > 0 and doc.at(buf, run[1])
    if not section or not section.log or doc.reference(section) ~= ref
      or (not ref and (not section.meta or section.meta.id ~= id))
      or #pos == 0 or #head == 0 or #run == 0 or head[3].invalid or run[3].invalid
      or run[1] <= section.log or run[1] >= head[1] or pos[1] <= head[1] or pos[1] >= section.last
      or line_at(buf, run[1]) ~= log.stamp .. 'Running' or line_at(buf, head[1]) ~= '> **AI**'
      or line_at(buf, pos[1]) ~= expected_tail or pos[2] ~= #expected_tail then
      return
    end
    return pos, section, run[1]
  end

  local function status(label)
    label = tostring(label):gsub('[\r\n]+', ' '):sub(1, 160)
    if state.status ~= label then
      state.status = label
      refresh_later(buf)
      if root_buf ~= buf then refresh_later(root_buf) end
    end
  end

  local function record_diff(label, before, after)
    local diff = ui.diff(label, before, after)
    if diff ~= '' then table.insert(state.changes, diff) end
  end

  state.token = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime()))
  state.note_tool = function(name, args)
    assert(position(), 'The active section changed or was closed')
    local section = assert(doc.find(root_buf, id), 'The original idea changed or was closed')
    if name == 'read_section' then
      return doc.read(section)
    elseif name == 'ask_user' then
      assert(type(args.question) == 'string' and #args.question <= 4000
        and vim.trim(args.question) ~= '', 'Invalid question')
      local options = args.options or {}
      assert(type(options) == 'table' and #options <= 12, 'Invalid question options')
      for _, option in ipairs(options) do
        assert(type(option) == 'string', 'Options must be strings')
      end
      status 'Awaiting answer'
      local question_id
      question_id = ui.ask(id, args.question, options, function(answer)
        state.answers[question_id] = answer
        status 'Running'
      end, true)
      state.answers[question_id] = false
      return { question_id = question_id }
    elseif name == 'poll_question' then
      local answer = state.answers[args.question_id]
      assert(answer ~= nil, 'Unknown question')
      if answer == false then return { pending = true } end
      state.answers[args.question_id] = nil
      return { answer = answer }
    end

    assert(not ref or name ~= 'rename_section', 'Rename the original heading manually and update its links')
    local label, before, after = doc.edit(root_buf, section, name, args)
    record_diff(label, before, after)
    refresh_later(root_buf)
    return { ok = true }
  end

  local function flush()
    if #pending == 0 then return end
    local pos = position()
    assert(pos, 'Response location changed; stopped agent to protect the note')
    local delta = table.concat(pending):gsub('\r\n', '\n')
    pending = {}
    local lines = vim.split(delta, '\n', { plain = true })
    for i = 2, #lines do lines[i] = '> ' .. lines[i] end
    api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
    expected_tail = #lines == 1 and expected_tail .. lines[1] or lines[#lines]
  end

  local function done(err)
    local ok, flush_err = pcall(flush)
    err = stream_error or (not ok and tostring(flush_err)) or err
    closed = true
    state.token = nil
    ui.clear_questions(id)
    active[id] = nil
    local result = table.concat(response)
    local final_status = err and 'Stopped' or (vim.trim(result):match('Result: Pending:[^\n]*$') and 'Pending' or 'Done')
    local latest
    if api.nvim_buf_is_loaded(buf) then
      local _, source, run_row = position()
      if run_row then
        api.nvim_buf_set_lines(buf, run_row, run_row + 1, false, { log.stamp .. final_status })
        if err then
          local tail = api.nvim_buf_get_extmark_by_id(buf, marks, anchor, {})[1]
          if tail then
            api.nvim_buf_set_lines(buf, tail + 1, tail + 1, false, { '> Stopped: ' .. tostring(err):gsub('[\r\n]+', ' ') })
          end
        end
        latest = doc.at(buf, source.head)
      end
      for _, mark in ipairs { entry, header, anchor } do api.nvim_buf_del_extmark(buf, marks, mark) end
      refresh_later(buf)
    end
    if root_buf ~= buf then refresh_later(root_buf) end
    for _, diff in pairs(state.tool_diffs) do table.insert(state.changes, diff) end
    local saved, save_err = pcall(ui.save_diff, id, log.key, state.changes)
    if not saved then warn(save_err) end
    if err then
      warn(err)
    else
      local title = latest and latest.title or sec.title
      vim.notify('Agent notes: ' .. title .. ' ' .. final_status:lower())
      continue_queue(buf, latest, id)
    end
  end

  local callbacks = {
    commands = function(commands) completion.cache(meta.cwd, command, commands) end,
    text = function(delta)
      if stream_error or type(delta) ~= 'string' or delta == '' then return end
      table.insert(pending, delta)
      table.insert(response, delta)
      status 'Writing'
      if not scheduled then
        scheduled = true
        vim.defer_fn(function()
          scheduled = false
          if closed then return end
          local ok, err = pcall(flush)
          if not ok then
            stream_error, pending = tostring(err), {}
            if state.abort then state.abort() end
          end
        end, 80)
      end
    end,
    status = status,
    permission = function(params, answer)
      status 'Awaiting permission'
      ui.ask(id, (params.toolCall or {}).title or 'Agent permission', params.options, function(choice)
        answer(choice)
        status 'Running'
      end, false)
    end,
    diff = function(key, path, before, after)
      if type(after) == 'string' then
        state.tool_diffs[key] = ui.diff(type(path) == 'string' and path or 'project file',
          type(before) == 'string' and before or '', after)
      end
    end,
    done = done,
  }
  local opts = {
    id = id, cwd = meta.cwd, prompt = item.text, context = item.context, resume = resume, command = command,
    mcp_servers = {
      { name = 'agent-notes', command = vim.v.progpath, args = { '-l', bridge, address, state.token }, env = {} },
    },
  }
  local ok, abort = pcall(acp.run, opts, callbacks)
  if ok then
    state.abort = function()
      state.token = nil
      ui.clear_questions(id)
      abort()
    end
    refresh_later(buf)
    if root_buf ~= buf then refresh_later(root_buf) end
  else
    done(tostring(abort))
  end
end

local function bind_directory(buf, sec, callback)
  local mark = api.nvim_buf_set_extmark(buf, marks, sec.head, 0, {
    end_row = sec.head, end_col = #line_at(buf, sec.head), invalidate = true, undo_restore = false,
  })
  ui.folder(buf, guarded(function(cwd)
    if not api.nvim_buf_is_loaded(buf) then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, marks, mark, { details = true })
    api.nvim_buf_del_extmark(buf, marks, mark)
    if not cwd then return end
    assert(#pos > 0 and not pos[3].invalid and vim.bo[buf].modifiable, 'Heading changed while choosing a folder')
    local current_sec = doc.at(buf, pos[1])
    assert(current_sec and current_sec.head == pos[1] and not current_sec.meta and not current_sec.meta_error
      and not doc.reference(current_sec), 'Heading changed')
    assert(not cwd:find('-->', 1, true) and not cwd:find('[\r\n]'), 'Invalid directory')
    local meta = { backend = 'acp', id = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime())), cwd = cwd }
    assert(vim.fn.executable(agent_command()[1]) == 1, 'Install the ACP adapter: npm install -g pi-acp')
    api.nvim_buf_set_lines(buf, current_sec.head + 1, current_sec.head + 1, false, { doc.meta_line(meta) })
    refresh_later(buf)
    callback(buf, assert(doc.find(buf, meta.id)))
  end))
end

function M.send()
  local buf, sec = current()
  assert(doc.prompts(sec)[1], 'Write an @ai: prompt first (_ar)')
  if sec.meta or doc.reference(sec) then
    return dispatch(buf, sec)
  end
  bind_directory(buf, sec, dispatch)
end

function M.directory()
  local buf, sec = current()
  assert(not sec.meta and not doc.reference(sec), 'This idea already has a working directory')
  bind_directory(buf, sec, function() vim.notify 'Idea working directory selected' end)
end

function M.reply()
  local buf, sec, row = current()
  local at, indent = doc.reply_row(sec, row)
  api.nvim_buf_set_lines(buf, at, at, false, { '', indent .. '@ai: ', '' })
  api.nvim_win_set_cursor(0, { at + 2, 0 })
  pcall(vim.cmd, 'normal! zv')
  vim.cmd 'startinsert!'
end

function M.abort()
  local buf, sec = current()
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
  local buf, sec, row = current()
  local _, root = doc.resolve(buf, sec)
  local id = root.meta.id
  local run = doc.entry_at(sec, row, buf)
  assert(run, 'No conversation entry here')
  local state = active[id]
  local changes
  if state and state.run_key == run.key then
    changes = vim.list_extend({}, state.changes)
    for _, value in pairs(state.tool_diffs) do table.insert(changes, value) end
  else
    local diff = ui.read_diff(id, run.key)
    assert(diff ~= '', 'No changes recorded for this turn')
    return ui.float('Agent changes', diff, 'diff')
  end
  local diff = table.concat(changes, '\n\n')
  assert(diff ~= '', 'No changes recorded for this turn')
  ui.float('Agent changes', diff, 'diff')
end

function M.history(pending_only)
  local buf = api.nvim_get_current_buf()
  ui.history(buf, pending_only, function(items)
    if #items == 0 then return vim.notify 'No matching agent notes' end
    vim.ui.select(items, {
      prompt = pending_only and 'Pending ideas' or 'Agent note history',
      format_item = function(item)
        return ('%s  |  %s  |  %s  |  %s'):format(item.title, vim.fs.basename(item.path), item.status, item.cwd and vim.fn.fnamemodify(item.cwd, ':~') or item.ref)
      end,
    }, guarded(function(item)
      if not item then return end
      local target = vim.fn.bufadd(item.path)
      vim.fn.bufload(target)
      local sec
      if item.id then
        sec = doc.find(target, item.id)
      else
        for _, candidate in ipairs(doc.sections(api.nvim_buf_get_lines(target, 0, -1, false))) do
          if candidate.title == item.title and doc.reference(candidate) == item.ref then
            assert(not sec, 'Ambiguous linked idea')
            sec = candidate
          end
        end
      end
      assert(sec, 'Idea moved or no longer exists')
      api.nvim_set_current_buf(target)
      api.nvim_win_set_cursor(0, { sec.head + 1, 0 })
      pcall(vim.cmd, 'normal! zv')
    end))
  end)
end

function M.import_session(session_id)
  local buf, sec = current()
  assert(not sec.meta and not doc.reference(sec) and not sec.log, 'Use a new idea without a session')
  local command = agent_command()
  assert(vim.fn.executable(command[1]) == 1, 'Install the ACP adapter')
  local mark = api.nvim_buf_set_extmark(buf, marks, sec.head, 0, {
    end_row = sec.head, end_col = #line_at(buf, sec.head), invalidate = true, undo_restore = false,
  })
  local items
  local function attach(item)
    if not api.nvim_buf_is_loaded(buf) then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, marks, mark, { details = true })
    api.nvim_buf_del_extmark(buf, marks, mark)
    if not item then return end
    assert(#pos > 0 and not pos[3].invalid and vim.bo[buf].modifiable, 'Heading changed while choosing a session')
    local target = doc.at(buf, pos[1])
    assert(target and target.head == pos[1] and not target.meta and not target.meta_error
      and not doc.reference(target) and not target.log, 'Heading changed')
    assert(vim.fn.isdirectory(item.cwd) == 1 and not item.cwd:find('-->', 1, true)
      and not item.cwd:find('[\r\n]'), 'Session working directory is invalid')
    local id = acp.attach(item.sessionId)
    local meta = { backend = 'acp', id = id, cwd = item.cwd, imported = true }
    api.nvim_buf_set_lines(buf, target.head + 1, target.head + 1, false, { doc.meta_line(meta) })
    refresh_later(buf)
    vim.notify 'Pi session attached; submit a prompt to continue'
  end
  local function done(err)
    if err or not items or #items == 0 then
      guarded(attach)(nil)
      return warn(err or 'No matching Pi sessions')
    end
    if session_id then return guarded(attach)(items[1]) end
    vim.ui.select(items, {
      prompt = 'Import Pi session',
      format_item = function(item)
        return ('%s | %s | %s'):format(type(item.title) == 'string' and item.title or item.sessionId,
          vim.fn.fnamemodify(item.cwd, ':~'), item.sessionId)
      end,
    }, guarded(attach))
  end
  local ok, err = pcall(acp.run, { command = command, cwd = vim.fn.getcwd(), list = true, session_id = session_id }, {
    sessions = function(result) items = result end,
    done = done,
  })
  if not ok then
    guarded(attach)(nil)
    warn(err)
  end
end

function M.continue_idea()
  local buf = api.nvim_get_current_buf()
  local path = api.nvim_buf_get_name(buf)
  assert(vim.bo[buf].filetype == 'markdown' and vim.bo[buf].modifiable and path ~= '', 'Open a saved Markdown note')
  ui.history(buf, false, function(items)
    local choices = {}
    for _, item in ipairs(items) do
      if item.path ~= path and (not item.id or acp.has_session(item.id))
        and pcall(doc.link, path, item.path, item.title) then
        table.insert(choices, item)
      end
    end
    if #choices == 0 then return vim.notify 'No earlier ideas to continue' end
    vim.ui.select(choices, {
      prompt = 'Continue an idea',
      format_item = function(item)
        return ('%s | %s | %s'):format(item.title, vim.fs.basename(item.path), item.status)
      end,
    }, guarded(function(item)
      if not item then return end
      assert(api.nvim_buf_is_loaded(buf) and vim.bo[buf].modifiable and api.nvim_buf_get_name(buf) == path,
        'Current note changed')
      local link = doc.link(path, item.path, item.title)
      local target = vim.fn.bufadd(item.path)
      assert(api.nvim_buf_is_loaded(target) or vim.fn.filereadable(item.path) == 1, 'Referenced note is missing')
      vim.fn.bufload(target)
      local source
      for _, candidate in ipairs(doc.sections(api.nvim_buf_get_lines(target, 0, -1, false))) do
        if candidate.title == item.title then
          assert(not source, 'Ambiguous idea heading')
          source = candidate
        end
      end
      assert(source and (item.id and source.meta and source.meta.id == item.id
        or not item.id and doc.reference(source) == item.ref), 'Idea no longer exists or changed')
      local _, root = doc.resolve(target, source)
      assert(acp.has_session(root.meta.id), 'Original idea has no saved ACP session yet')
      local titles = {}
      for _, section in ipairs(doc.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
        titles[section.title] = true
      end
      local title, n = item.title, 1
      while titles[title] do
        n = n + 1
        title = item.title .. ' ' .. n
      end
      local row = api.nvim_buf_line_count(buf)
      api.nvim_buf_set_lines(buf, row, row, false, { '', '## ' .. title, '', link, '', '@ai: ', '' })
      api.nvim_set_current_buf(buf)
      api.nvim_win_set_cursor(0, { row + 6, 0 })
      pcall(vim.cmd, 'normal! zv')
      vim.cmd 'startinsert!'
    end))
  end)
end

function M.new_section()
  local buf = api.nvim_get_current_buf()
  assert(vim.bo[buf].filetype == 'markdown' and vim.bo[buf].modifiable, 'Open an editable Markdown note')
  local titles = {}
  for _, sec in ipairs(doc.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    titles[sec.title] = true
  end
  local title, n = 'New idea', 1
  while titles[title] do
    n = n + 1
    title = 'New idea ' .. n
  end
  local row = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, row, row, false, { '', '## ' .. title, '', '@ai: ', '' })
  api.nvim_win_set_cursor(0, { row + 4, 0 })
  pcall(vim.cmd, 'normal! zv')
  bind_directory(buf, assert(doc.at(buf, row + 1)), function(target, sec)
    if api.nvim_get_current_buf() ~= target then return end
    api.nvim_win_set_cursor(0, { sec.head + 4, 0 })
    pcall(vim.cmd, 'normal! zv')
    vim.cmd 'startinsert!'
  end)
end

function M.setup()
  local commands = {
    { 'Send', 'aa', M.send, 'Send pending prompts' },
    { 'Reply', 'ar', M.reply, 'Reply at cursor' },
    { 'Abort', 'ax', M.abort, 'Cancel agent' },
    { 'Question', 'aq', ui.answer, 'Answer agent question' },
    { 'Changes', 'ad', M.changes, 'Review agent changes' },
    { 'History', 'ah', function() M.history(false) end, 'Browse ideas' },
    { 'Pending', 'ap', function() M.history(true) end, 'Browse pending ideas' },
    { 'New', 'an', M.new_section, 'New idea' },
    { 'Continue', 'ac', M.continue_idea, 'Continue an earlier idea' },
  }
  for _, cmd in ipairs(commands) do
    api.nvim_create_user_command('AgentNote' .. cmd[1], guarded(cmd[3]), { desc = cmd[4] })
  end
  api.nvim_create_user_command('AgentNoteDirectory', guarded(M.directory), { desc = 'Select an idea working directory' })
  api.nvim_create_user_command('AgentNoteImport', guarded(function(args)
    M.import_session(args.args ~= '' and args.args or nil)
  end), { nargs = '?', desc = 'Import an existing ACP session' })
  local question_key = (vim.g.maplocalleader or '\\') .. 'aq'
  if vim.fn.maparg(question_key, 'n') == '' then
    vim.keymap.set('n', '<localleader>aq', ui.answer, { desc = 'Answer pending agent question' })
  end
  local group = api.nvim_create_augroup('AgentNotes', { clear = true })
  api.nvim_create_autocmd('FileType', {
    group = group, pattern = 'markdown',
    callback = function(event)
      for _, cmd in ipairs(commands) do
        local key = '<localleader>' .. cmd[2]
        local existing = api.nvim_buf_call(event.buf, function()
          return vim.fn.maparg((vim.g.maplocalleader or '\\') .. cmd[2], 'n')
        end)
        if existing == '' then
          vim.keymap.set('n', key, guarded(cmd[3]), { buffer = event.buf, desc = cmd[4] })
        end
      end
    end,
  })
  api.nvim_create_autocmd({ 'BufWinEnter', 'TextChanged', 'InsertLeave', 'FileChangedShellPost' }, {
    group = group, pattern = '*.md',
    callback = function(event) refresh_later(event.buf) end,
  })
  api.nvim_create_autocmd({ 'ModeChanged', 'WinEnter', 'CursorHold' }, {
    group = group,
    callback = function()
      if next(queued) or ui.question_count() > 0 then
        vim.schedule(function()
          drain_queue()
          ui.maybe_question()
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
