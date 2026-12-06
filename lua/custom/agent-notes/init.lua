local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local ui = require 'custom.agent-notes.ui'
local marks = api.nvim_create_namespace 'agent-notes'
local decorations = api.nvim_create_namespace 'agent-notes-display'
local active, queued, refreshing = {}, {}, {}
local pending_warning_date
local adapters = { acp = 'custom.agent-notes.acp', pi = 'custom.agent-notes.pi' }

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
  assert(sec and sec.title ~= 'Daily Note' and sec.title ~= 'AI archive', 'Place the cursor under an idea H2')
  assert(not sec.meta_error, sec.meta_error)
  return buf, sec, row
end

local function command_for(meta)
  return meta.backend == 'acp' and (vim.g.agent_notes_acp_command or { 'openma-pi-acp' }) or { 'pi' }
end

local function refresh(buf)
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].filetype ~= 'markdown' then return end
  api.nvim_buf_clear_namespace(buf, decorations, 0, -1)
  local found
  for _, sec in ipairs(doc.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    if sec.meta then
      found = true
      local id = sec.meta.id
      local state = active[id]
      local status = state and state.status or (queued[id] and 'Queued' or doc.status(sec))
      if not state and doc.is_pending(sec) then status = 'Pending' end
      if ui.is_archive(api.nvim_buf_get_name(buf)) then status = 'Archived' end
      local hl = state and 'DiagnosticInfo' or status == 'Done' and 'DiagnosticOk'
        or (status == 'Pending' or status == 'Stopped' or status == 'Interrupted') and 'DiagnosticWarn' or 'Comment'
      api.nvim_buf_set_extmark(buf, decorations, sec.head, 0, {
        virt_text = { { ' [' .. status .. '] ', hl }, { vim.fn.fnamemodify(sec.meta.cwd, ':~'), 'Comment' } },
        virt_text_pos = 'eol',
      })
      if vim.g.agent_notes_conceal_metadata ~= false then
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
local function dispatch(buf, id)
  local sec = doc.find(buf, id)
  if not sec or active[id] or not vim.bo[buf].modifiable then return end
  local prompts, resume = doc.prompts(sec)
  if prompts[1] then start(buf, sec, prompts[1], resume) end
end

local function continue_queue(buf, id)
  local sec = doc.find(buf, id)
  if not sec or #doc.prompts(sec) == 0 then return end
  queued[id] = buf
  local function next_turn()
    if queued[id] ~= buf then return end
    if not api.nvim_buf_is_loaded(buf) then
      queued[id] = nil
      return
    end
    -- Don't submit a half-written follow-up while the user is still typing.
    if api.nvim_get_mode().mode ~= 'n' then
      vim.defer_fn(next_turn, 300)
      return
    end
    queued[id] = nil
    guarded(dispatch)(buf, id)
  end
  vim.defer_fn(next_turn, 150)
end

local function attachment_content(buf, text)
  local paths, seen, blocks = {}, {}, {}
  local total_bytes = 0
  for path in text:gmatch('!%[%[([^%]]+)%]%]') do
    table.insert(paths, path:match('^[^|]+'))
  end
  for path in text:gmatch('!%[[^%]]*%]%(([^%)]+)%)') do
    table.insert(paths, (path:gsub('^<', ''):gsub('>$', '')))
  end
  local note = api.nvim_buf_get_name(buf)
  local dir = note ~= '' and vim.fs.dirname(note) or vim.fn.getcwd()
  local vault = vim.fs.root(dir, '.obsidian') or vim.fn.expand '~/Documents/Note Taking'
  local mime = { png = 'image/png', jpg = 'image/jpeg', jpeg = 'image/jpeg', webp = 'image/webp', gif = 'image/gif' }
  for _, path in ipairs(paths) do
    path = path:gsub('%%20', ' ')
    local kind = mime[(path:match('%.(%w+)$') or ''):lower()]
    if kind then
      local candidates = { vim.fs.joinpath(dir, path), vim.fs.joinpath(vault, path),
        vim.fs.joinpath(vault, 'Zettelkasten', 'Assets', path), vim.fn.expand(path) }
      local file
      for _, candidate in ipairs(candidates) do
        if vim.fn.filereadable(candidate) == 1 then
          file = vim.fn.fnamemodify(candidate, ':p')
          break
        end
      end
      assert(file, 'Could not find attached image: ' .. path)
      if not seen[file] then
        seen[file] = true
        local stat = assert(vim.uv.fs_stat(file))
        total_bytes = total_bytes + stat.size
        assert(stat.size <= 10 * 1024 * 1024 and total_bytes <= 20 * 1024 * 1024 and #blocks < 8, 'Image attachment limit exceeded')
        local fd = assert(vim.uv.fs_open(file, 'r', 438))
        local bytes = vim.uv.fs_read(fd, stat.size, 0)
        vim.uv.fs_close(fd)
        assert(bytes, 'Could not read image: ' .. file)
        table.insert(blocks, { type = 'image', mimeType = kind, data = vim.base64.encode(bytes) })
      end
    end
  end
  return blocks
end

start = function(buf, sec, item, resume)
  local meta = sec.meta
  assert(meta and doc.find(buf, meta.id), 'Missing or duplicate session metadata')
  local id = meta.id
  if active[id] then
    vim.notify 'Agent is running; pending prompts will follow automatically'
    return
  end
  queued[id] = nil
  assert(vim.fn.isdirectory(meta.cwd) == 1, 'Working directory does not exist: ' .. meta.cwd)
  local command = command_for(meta)
  assert(type(command) == 'table' and type(command[1]) == 'string' and vim.fn.executable(command[1]) == 1,
    'Install the ACP adapter: npm install -g @openma/pi-acp')
  local adapter = require(adapters[meta.backend])
  local images = attachment_content(buf, item.text)
  assert(meta.backend == 'acp' or #images == 0, 'Images require ACP')
  local address, bridge
  if meta.backend == 'acp' then
    address = vim.v.servername
    if address == '' or address:match(':%d+$') then address = vim.fn.serverstart() end
    bridge = api.nvim_get_runtime_file('lua/custom/agent-notes/mcp.lua', false)[1]
    assert(bridge and address ~= '', 'Could not initialize the note bridge')
  end

  local log = doc.begin_turn(buf, sec, item)
  local entry = api.nvim_buf_set_extmark(buf, marks, log.entry, 0, {
    end_row = log.entry, end_col = #(log.stamp .. 'Running'), invalidate = true, undo_restore = false,
  })
  local header = api.nvim_buf_set_extmark(buf, marks, log.header, 0, {
    end_row = log.header, end_col = #'> **AI**', invalidate = true, undo_restore = false,
  })
  local anchor = api.nvim_buf_set_extmark(buf, marks, log.tail, 2, { right_gravity = true, undo_restore = false })
  local state = { buf = buf, status = 'Running', changes = {}, answers = {}, tool_diffs = {}, activity = {}, tools = {}, run_key = log.key }
  active[id] = state
  local expected_tail = '> '
  local pending, response = {}, {}
  local new_message, has_text, scheduled, closed, stream_error

  local function position()
    if not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, marks, anchor, {})
    local head = api.nvim_buf_get_extmark_by_id(buf, marks, header, { details = true })
    local run = api.nvim_buf_get_extmark_by_id(buf, marks, entry, { details = true })
    local section = doc.find(buf, id)
    if not section or not section.log or #pos == 0 or #head == 0 or #run == 0 or head[3].invalid or run[3].invalid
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
    end
  end

  local function record_diff(label, before, after)
    local diff = ui.diff(label, before, after)
    if diff ~= '' then table.insert(state.changes, diff) end
  end

  if meta.backend == 'acp' then
    state.token = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime()))
    state.note_tool = function(name, args)
      local _, section = position()
      assert(section, 'The active section changed or was closed')
      local first, last, body = doc.body(section)
      local revision = doc.revision(section)
      if name == 'read_section' then
        return { heading = section.title, text = body, revision = revision,
          log = args.include_log and section.log and table.concat(vim.list_slice(section.lines, section.log + 1, section.last), '\n') or nil }
      elseif name == 'read_note' then
        return { text = table.concat(section.lines, '\n') }
      elseif name == 'ask_user' then
        assert(type(args.question) == 'string' and #args.question <= 4000 and vim.trim(args.question) ~= '', 'Invalid question')
        local options = args.options or {}
        assert(type(options) == 'table' and #options <= 12, 'Invalid question options')
        for _, option in ipairs(options) do assert(type(option) == 'string', 'Options must be strings') end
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

      assert(args.revision == revision, 'Section changed; read it again before editing')
      if name == 'rename_section' then
        local title = args.title
        assert(type(title) == 'string' and vim.trim(title) ~= '' and #title <= 200 and not title:find('[\r\n%z]'),
          'Invalid heading')
        local updated = '## ' .. vim.trim(title)
        record_diff('note heading', line_at(buf, section.head), updated)
        api.nvim_buf_set_lines(buf, section.head, section.head + 1, false, { updated })
        refresh_later(buf)
        return { ok = true }
      end
      local replacement
      if name == 'replace_section' then
        replacement = args.text
      elseif name == 'edit_section' then
        assert(type(args.old_text) == 'string' and args.old_text ~= '' and type(args.new_text) == 'string', 'Invalid edit')
        local a, b = body:find(args.old_text, 1, true)
        assert(a and not body:find(args.old_text, b + 1, true), 'Old text must occur exactly once')
        replacement = body:sub(1, a - 1) .. args.new_text .. body:sub(b + 1)
      elseif name == 'append_section' then
        assert(type(args.text) == 'string', 'Invalid append text')
        -- Reports (H3) go newest-first, before existing reports.
        local new_lines = vim.split(body, '\n', { plain = true })
        local at = #new_lines + 1
        if vim.startswith(vim.trim(args.text), '### ') then
          for i, line in ipairs(new_lines) do
            if vim.startswith(line, '### ') then at = i; break end
          end
        end
        table.insert(new_lines, at, '\n' .. args.text .. '\n')
        replacement = table.concat(new_lines, '\n')
      else
        error 'Unknown note tool'
      end
      local lines = doc.validate_body(section, replacement)
      record_diff('note body', body, table.concat(lines, '\n'))
      api.nvim_buf_set_lines(buf, first, last, false, lines)
      refresh_later(buf)
      return { ok = true, message = 'Updated the live buffer; prompts and other sections are preserved.' }
    end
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
    if api.nvim_buf_is_loaded(buf) then
      local _, _, run_row = position()
      if run_row then
        api.nvim_buf_set_lines(buf, run_row, run_row + 1, false, { log.stamp .. final_status })
        if err then
          local tail = api.nvim_buf_get_extmark_by_id(buf, marks, anchor, {})[1]
          if tail then
            api.nvim_buf_set_lines(buf, tail + 1, tail + 1, false, { '> Stopped: ' .. tostring(err):gsub('[\r\n]+', ' ') })
          end
        end
      end
      for _, mark in ipairs { entry, header, anchor } do api.nvim_buf_del_extmark(buf, marks, mark) end
      refresh_later(buf)
    end
    for _, diff in pairs(state.tool_diffs) do table.insert(state.changes, diff) end
    local saved, save_err = pcall(ui.save_run, id, log.key, state.changes, state.activity)
    if not saved then warn(save_err) end
    if err then
      warn(err)
    else
      local latest = doc.find(buf, id)
      local title = latest and latest.title or sec.title
      vim.notify('Agent notes: ' .. title .. ' ' .. final_status:lower())
      -- A queued follow-up already has focus on this idea; do not interrupt it.
      if latest and #doc.prompts(latest) > 0 then
        continue_queue(buf, id)
      else
        ui.result(title, result ~= '' and result or 'Done', table.concat(state.changes, '\n\n'))
      end
    end
  end

  local callbacks = {
    message_start = function() new_message = true end,
    text = function(delta)
      if stream_error or type(delta) ~= 'string' or delta == '' then return end
      if new_message and has_text then delta = '\n\n' .. delta end
      new_message, has_text = false, true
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
    activity = function(update)
      local tool_id = update.toolCallId
      if type(tool_id) ~= 'string' then return end
      local tool = state.tools[tool_id]
      if not tool then
        tool = {}
        state.tools[tool_id] = tool
        table.insert(state.activity, tool)
      end
      if type(update.title) == 'string' then tool.title = update.title end
      if type(update.status) == 'string' then tool.status = update.status end
      for _, field in ipairs { 'rawInput', 'rawOutput' } do
        if update[field] ~= nil and update[field] ~= vim.NIL then
          local ok, encoded = pcall(vim.json.encode, update[field])
          if ok then tool[field] = encoded:sub(1, 12000) end
        end
      end
    end,
    done = done,
  }
  local prompt = item.text
  if item.context then prompt = 'Follow up on this earlier exchange:\n' .. item.context .. '\n\n' .. prompt end
  local opts = { id = id, cwd = meta.cwd, prompt = prompt, resume = resume, command = command,
    images = images, pick_session = not sec.title:match('^New idea') }
  if meta.backend == 'acp' then
    opts.mcp_servers = {
      { name = 'agent-notes', command = vim.v.progpath, args = { '-l', bridge, address, state.token }, env = {} },
    }
  end
  local ok, abort = pcall(adapter.run, opts, callbacks)
  if ok then
    state.abort = function()
      state.token = nil
      ui.clear_questions(id)
      abort()
    end
    refresh_later(buf)
  else
    done(tostring(abort))
  end
end

function M.send()
  local buf, sec = current()
  if sec.meta and active[sec.meta.id] then
    vim.notify 'Agent is running; pending prompts will follow automatically'
    return
  end
  local prompts, resume = doc.prompts(sec)
  assert(prompts[1], 'Write an @ai: prompt first (_ar)')
  if sec.meta then
    if ui.is_archive(api.nvim_buf_get_name(buf)) then
      local id = sec.meta.id
      buf = ui.move_section(buf, sec)
      sec = assert(doc.find(buf, id))
      api.nvim_set_current_buf(buf)
      api.nvim_win_set_cursor(0, { sec.head + 1, 0 })
      prompts, resume = doc.prompts(sec)
    end
    return start(buf, sec, prompts[1], resume)
  end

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
    assert(current_sec and current_sec.head == pos[1] and not current_sec.meta and not current_sec.meta_error, 'Heading changed')
    assert(not cwd:find('-->', 1, true) and not cwd:find('[\r\n]'), 'Invalid directory')
    local meta = { backend = 'acp', id = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime())), cwd = cwd }
    assert(vim.fn.executable(command_for(meta)[1]) == 1, 'Install the ACP adapter: npm install -g @openma/pi-acp')
    api.nvim_buf_set_lines(buf, current_sec.head + 1, current_sec.head + 1, false, { doc.meta_line(meta) })
    dispatch(buf, meta.id)
  end))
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
  local _, sec = current()
  local id = sec.meta and sec.meta.id
  assert(id and (active[id] or queued[id]), 'No running or queued turn here')
  queued[id] = nil
  if active[id] and active[id].abort then active[id].abort() end
end

function M.changes()
  local _, sec, row = current()
  assert(sec.meta, 'No agent session here')
  local run = doc.entry_at(sec, row)
  assert(run, 'No conversation entry here')
  local state = active[sec.meta.id]
  local changes
  if state and state.run_key == run.key then
    changes = vim.list_extend({}, state.changes)
    for _, value in pairs(state.tool_diffs) do table.insert(changes, value) end
  else
    changes = ui.read_run(sec.meta.id, run.key).changes or {}
  end
  local diff = table.concat(changes, '\n\n')
  assert(diff ~= '', 'No changes recorded for this turn')
  ui.float('Agent changes', diff, 'diff')
end

function M.conversation()
  local _, sec, row = current()
  assert(sec.log and sec.meta, 'No conversation log here')
  local output = {}
  local state = active[sec.meta.id]
  local fence = string.rep(string.char(96), 4)
  local function append_activity(run)
    if not run then return end
    local activity = state and state.run_key == run.key and state.activity or ui.read_run(sec.meta.id, run.key).activity
    if not activity or #activity == 0 then return end
    table.insert(output, '\n**Tool activity**')
    for _, tool in ipairs(activity) do
      table.insert(output, '- ' .. (tool.title or 'Tool') .. ' [' .. (tool.status or 'pending') .. ']')
      for _, field in ipairs { 'rawInput', 'rawOutput' } do
        if tool[field] then
          table.insert(output, '\n' .. fence .. 'json\n' .. tool[field] .. '\n' .. fence)
        end
      end
    end
    table.insert(output, '')
  end
  local run
  for i = sec.log + 2, sec.last do
    if sec.lines[i]:match('^#### .- | .+') then
      append_activity(run)
      run = doc.entry_at(sec, i - 1)
    end
    table.insert(output, sec.lines[i])
  end
  append_activity(run)
  ui.float(sec.title, table.concat(output, '\n'), 'markdown')
end

function M.history(pending_only)
  local buf = api.nvim_get_current_buf()
  ui.history(buf, pending_only, function(items)
    if #items == 0 then return vim.notify 'No matching agent notes' end
    vim.ui.select(items, {
      prompt = pending_only and 'Pending ideas' or 'Agent note history',
      format_item = function(item)
        local status = item.archived and 'Archived' or item.status
        return ('%s  |  %s  |  %s  |  %s'):format(item.title, vim.fs.basename(item.path), status, vim.fn.fnamemodify(item.cwd, ':~'))
      end,
    }, guarded(function(item)
      if not item then return end
      local target = vim.fn.bufadd(item.path)
      vim.fn.bufload(target)
      local sec = assert(doc.find(target, item.id), 'Idea moved or no longer exists')
      api.nvim_set_current_buf(target)
      api.nvim_win_set_cursor(0, { sec.head + 1, 0 })
      pcall(vim.cmd, 'normal! zv')
    end))
  end)
end

function M.archive()
  local buf, sec = current()
  assert(sec.meta and not active[sec.meta.id] and not queued[sec.meta.id], 'Finish the running turn first')
  local archived = ui.is_archive(api.nvim_buf_get_name(buf))
  assert(archived or not doc.is_pending(sec), 'Resolve pending prompts before archiving')
  local id = sec.meta.id
  local target = ui.move_section(buf, sec)
  if archived then
    local moved = assert(doc.find(target, id))
    api.nvim_set_current_buf(target)
    api.nvim_win_set_cursor(0, { moved.head + 1, 0 })
  end
  refresh_later(buf)
  refresh_later(target)
end

function M.archive_all()
  local buf = api.nvim_get_current_buf()
  assert(vim.bo[buf].filetype == 'markdown' and not ui.is_archive(api.nvim_buf_get_name(buf)), 'Open a daily note')
  local ids = {}
  for _, sec in ipairs(doc.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    if sec.meta and doc.status(sec) == 'Done' and not doc.is_pending(sec) and not active[sec.meta.id] and not queued[sec.meta.id] then
      table.insert(ids, sec.meta.id)
    end
  end
  for _, id in ipairs(ids) do
    local sec = doc.find(buf, id)
    if sec then ui.move_section(buf, sec) end
  end
  vim.notify('Archived ' .. #ids .. ' completed ideas')
end

function M.new_section()
  local source = api.nvim_get_current_buf()
  assert(vim.bo[source].filetype == 'markdown' and vim.bo[source].modifiable, 'Open a Markdown note')
  local row = api.nvim_win_get_cursor(0)[1] - 1
  local indent, task = line_at(source, row):match('^(%s*)[-*+]%s+%[.%]%s*(.-)%s*$')
  local body, last = { task or '' }, row + 1
  if task then
    while last < api.nvim_buf_line_count(source) do
      local line = line_at(source, last)
      if vim.trim(line) == '' or #(line:match('^%s*') or '') <= #indent then break end
      table.insert(body, line:sub(#indent + 1))
      last = last + 1
    end
  end
  local dest = source
  local date = vim.fs.basename(api.nvim_buf_get_name(source)):match('^(%d%d%d%d%-%d%d%-%d%d)')
  if date and date ~= os.date('%Y-%m-%d') and vim.fn.exists ':Obsidian' == 2 then
    vim.cmd 'Obsidian today'
    dest = api.nvim_get_current_buf()
    assert(vim.bo[dest].filetype == 'markdown' and vim.bo[dest].modifiable
      and vim.fs.basename(api.nvim_buf_get_name(dest)):find(os.date('%Y-%m-%d'), 1, true), "Could not open today's note")
  end
  local titles = {}
  for _, sec in ipairs(doc.sections(api.nvim_buf_get_lines(dest, 0, -1, false))) do titles[sec.title] = true end
  local title, i = 'New idea', 1
  while titles[title] do i = i + 1; title = 'New idea ' .. i end
  local at = api.nvim_buf_line_count(dest)
  local insert = { '', '## ' .. title, '', '@ai: ' .. body[1] }
  vim.list_extend(insert, vim.list_slice(body, 2))
  table.insert(insert, '')
  api.nvim_buf_set_lines(dest, at, at, false, insert)
  if task then
    api.nvim_buf_set_lines(source, row, last, false, {})
    if source == dest then at = at - (last - row) end
  end
  api.nvim_set_current_buf(dest)
  api.nvim_win_set_cursor(0, { at + 4 + #body - 1, 0 })
  pcall(vim.cmd, 'normal! zv')
  vim.cmd 'startinsert!'
end

local function warn_pending(buf)
  local name = api.nvim_buf_get_name(buf)
  local today = os.date('%Y-%m-%d')
  if pending_warning_date == today or vim.bo[buf].filetype ~= 'markdown'
    or ui.is_archive(name) or not vim.startswith(vim.fs.basename(name), today) then
    return
  end
  pending_warning_date = today
  local path = vim.fs.joinpath(vim.fn.stdpath 'state', 'agent-notes', 'pending-warning-date')
  if vim.fn.filereadable(path) == 1 and vim.fn.readfile(path)[1] == today then return end
  ui.history(buf, true, function(items)
    local count = 0
    for _, item in ipairs(items) do
      if item.path ~= vim.fs.normalize(name) and vim.fs.basename(item.path):match('^%d%d%d%d%-%d%d%-%d%d')
        and vim.fs.basename(item.path):sub(1, 10) < today then
        count = count + 1
      end
    end
    vim.fn.mkdir(vim.fs.dirname(path), 'p', 448)
    vim.fn.writefile({ today }, path)
    if count > 0 then vim.notify(('%d pending ideas in earlier daily notes (_ap)'):format(count)) end
  end)
end

function M.setup()
  local commands = {
    { 'Send', 'aa', M.send, 'Send pending prompts' },
    { 'Reply', 'ar', M.reply, 'Reply at cursor' },
    { 'Abort', 'ax', M.abort, 'Cancel agent' },
    { 'Question', 'aq', ui.answer, 'Answer agent question' },
    { 'Changes', 'ad', M.changes, 'Review agent changes' },
    { 'Conversation', 'av', M.conversation, 'View conversation' },
    { 'History', 'ah', function() M.history(false) end, 'Browse ideas' },
    { 'Pending', 'ap', function() M.history(true) end, 'Browse pending ideas' },
    { 'Archive', 'au', M.archive, 'Archive or restore idea' },
    { 'ArchiveAll', 'aA', M.archive_all, 'Archive completed ideas' },
    { 'New', 'an', M.new_section, 'New idea or convert task' },
  }
  for _, cmd in ipairs(commands) do
    api.nvim_create_user_command('AgentNote' .. cmd[1], guarded(cmd[3]), { desc = cmd[4] })
  end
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
  api.nvim_create_autocmd('BufWinEnter', {
    group = group, pattern = '*.md', callback = function(event) warn_pending(event.buf) end,
  })
  api.nvim_create_autocmd({ 'CursorHold', 'InsertLeave', 'WinEnter' }, {
    group = group, callback = function() vim.defer_fn(ui.maybe_question, 300) end,
  })
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    callback = function(event)
      for id, buf in pairs(queued) do if buf == event.buf then queued[id] = nil end end
      for _, state in pairs(active) do
        if state.buf == event.buf and state.abort then state.abort() end
      end
    end,
  })
end

return M
