local M = {}
local api = vim.api
local ns = api.nvim_create_namespace 'agent-notes'
local status_ns = api.nvim_create_namespace 'agent-notes-status'
local active = {}
local adapters = { pi = 'custom.agent-notes.pi', acp = 'custom.agent-notes.acp' }
local function acp_command()
  return vim.g.agent_notes_acp_command or { 'openma-pi-acp' }
end
local prefix = '<!-- agent-note: '

local function warn(message)
  vim.notify('Agent notes: ' .. message, vim.log.levels.WARN)
end

-- Return H2 boundaries outside fenced code. Rows are zero-based.
local function fence_marker(line)
  return line:match('^%s*(' .. string.rep(string.char(96), 3) .. '+)') or line:match('^%s*(~~~+)')
end

local function section_at(buf, row)
  local head, fence
  for i, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local marker = fence_marker(line)
    if marker then
      if not fence then
        fence = marker
      elseif marker:sub(1, 1) == fence:sub(1, 1) and #marker >= #fence and vim.trim(line) == marker then
        fence = nil
      end
    elseif not fence and line:match('^##?%s+') then
      if i - 1 > row then
        return head, i - 2
      end
      head = line:match('^##%s+') and i - 1 or nil
    end
  end
  return head, api.nvim_buf_line_count(buf) - 1
end

local function line_at(buf, row)
  return api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
end

local function metadata(buf, head)
  local line = line_at(buf, head + 1)
  if line:sub(1, #prefix) ~= prefix then
    return nil
  end
  if line:sub(-4) ~= ' -->' then
    return nil, 'Invalid session metadata'
  end
  local ok, meta = pcall(vim.json.decode, line:sub(#prefix + 1, -5))
  if not ok or type(meta) ~= 'table' or type(meta.id) ~= 'string' or #meta.id ~= 64
    or not meta.id:match('^%x+$') or type(meta.cwd) ~= 'string' or not adapters[meta.backend] then
    return nil, 'Invalid or unsupported session metadata'
  end
  return meta
end

local function prompt_at(line)
  return line:match('^@ai:%s*(.*)$') or line:match('^%s*[-*]%s+@ai:%s*(.*)$')
end

-- Pick the pending prompt under the cursor, otherwise the first in the section.
-- A response heading immediately after a prompt marks it as submitted.
local function pending_prompt(buf, head, last, cursor)
  local lines = api.nvim_buf_get_lines(buf, head + 1, last + 1, false)
  local i, first, selected, resume, fence = 1, nil, nil, false, nil
  while i <= #lines do
    local line = lines[i]
    local marker = fence_marker(line)
    if marker then
      if not fence then
        fence = marker
      elseif marker:sub(1, 1) == fence:sub(1, 1) and #marker >= #fence and vim.trim(line) == marker then
        fence = nil
      end
    elseif not fence then
      local prompt = prompt_at(line)
      if prompt then
        local start = i
        local parts = { prompt }
        while i < #lines do
          local next_line = lines[i + 1]
          if vim.trim(next_line) == '' or next_line:match('^#+%s+') or next_line:match('^%s*>')
            or prompt_at(next_line) or fence_marker(next_line) then
            break
          end
          i = i + 1
          table.insert(parts, next_line)
        end
        local after = i + 1
        while lines[after] and vim.trim(lines[after]) == '' do
          after = after + 1
        end
        local response = lines[after]
        if response == '> **Pi**' then
          resume = true
        elseif response ~= '> **Pi (stopped)**' and response ~= '> **Pi (no text)**' then
          local text = vim.trim(table.concat(parts, '\n'))
          if text ~= '' then
            local item = { row = head + i, text = text }
            first = first or item
            if cursor >= head + start and cursor <= item.row then
              selected = item
            end
          end
        end
      end
    end
    i = i + 1
  end
  return selected or first, resume
end

-- Keep edits above the first prompt, leaving the transcript and metadata intact.
local function editable_body(buf, head, last)
  local first = head + 2
  local fence
  for i = first, last do
    local line = line_at(buf, i)
    local marker = fence_marker(line)
    if marker then
      if not fence then
        fence = marker
      elseif marker:sub(1, 1) == fence:sub(1, 1) and #marker >= #fence and vim.trim(line) == marker then
        fence = nil
      end
    elseif not fence and prompt_at(line) then
      return first, i
    end
  end
  error 'No prompt boundary found; refusing to edit the section'
end

local function validate_body(text)
  assert(type(text) == 'string', 'Replacement text must be a string')
  assert(#text <= 1024 * 1024, 'Replacement is too large')
  assert(not text:find('\0', 1, true), 'Replacement contains a NUL byte')
  local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
  local fence
  for _, line in ipairs(lines) do
    local marker = fence_marker(line)
    if marker then
      if not fence then
        fence = marker
      elseif marker:sub(1, 1) == fence:sub(1, 1) and #marker >= #fence and vim.trim(line) == marker then
        fence = nil
      end
    elseif not fence then
      assert(not line:match('^##?%s+') and not prompt_at(line)
        and not line:find(prefix, 1, true), 'Replacement must not introduce headings, prompts or session metadata')
    end
  end
  assert(not fence, 'Replacement contains an unclosed code fence')
  if lines[#lines] ~= '' then
    table.insert(lines, '')
  end
  return lines
end

-- Called by the local MCP bridge. The token belongs to one active turn.
function M.note_tool(token, name, args)
  for _, state in pairs(active) do
    if state.note_token == token and state.note_tool then
      return state.note_tool(name, args)
    end
  end
  error 'This agent note turn is no longer active'
end

local function start(buf, head, row, prompt, meta, resume)
  if active[meta.id] then
    return warn('This heading is already running')
  end
  if vim.fn.isdirectory(meta.cwd) ~= 1 then
    return warn('Working directory does not exist: ' .. meta.cwd)
  end

  local adapter = require(adapters[meta.backend])
  local command = meta.backend == 'acp' and acp_command() or { 'pi' }
  if type(command) ~= 'table' or type(command[1]) ~= 'string' or vim.fn.executable(command[1]) ~= 1 then
    return warn 'Agent command is not on PATH. Install openma-pi-acp for new sessions.'
  end
  local address, bridge
  if meta.backend == 'acp' then
    address = vim.v.servername
    if address == '' or address:match(':%d+
  -- Quote every response line so an AI-generated heading cannot create a new session.
  api.nvim_buf_set_lines(buf, row + 1, row + 1, false, { '', '> **Pi**', '> ', '' })
  local header = api.nvim_buf_set_extmark(buf, ns, row + 2, 0, {
    end_row = row + 2, end_col = #'> **Pi**', invalidate = true, undo_restore = false,
  })
  local anchor = api.nvim_buf_set_extmark(buf, ns, row + 3, 2, { right_gravity = true, undo_restore = false })
  local expected_tail = '> '
  local state = { buf = buf }
  active[meta.id] = state
  api.nvim_buf_clear_namespace(buf, status_ns, head, head + 1)
  local status_mark = api.nvim_buf_set_extmark(buf, status_ns, head, 0, {
    virt_text = { { ' [Pi: Running]', 'Comment' } },
    virt_text_pos = 'eol',
    end_row = head, end_col = #line_at(buf, head), invalidate = true, undo_restore = false,
  })
  local has_text, new_message = false, false
  local pending, scheduled, closed, stream_error = {}, false, false, nil

  local function position()
    if not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable then
      return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(buf, ns, anchor, {})
    local start_pos = api.nvim_buf_get_extmark_by_id(buf, ns, header, { details = true })
    if #pos == 0 or #start_pos == 0 or start_pos[3].invalid or pos[1] <= start_pos[1]
      or line_at(buf, start_pos[1]) ~= '> **Pi**' or line_at(buf, pos[1]) ~= expected_tail or pos[2] ~= #expected_tail then
      return nil
    end
    local current_head = section_at(buf, pos[1])
    local current = current_head and metadata(buf, current_head)
    if not current or current.id ~= meta.id or not line_at(buf, pos[1]):match('^> ') then
      return nil
    end
    if start_pos[1] <= current_head then
      return nil
    end
    return pos, current_head, start_pos[1]
  end

  if meta.backend == 'acp' then
    state.note_token = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime()))
    state.note_tool = function(name, args)
      local _, current_head = position()
      assert(current_head, 'The active note section changed or was closed')
      local _, last = section_at(buf, current_head)
      local first, stop = editable_body(buf, current_head, last)
      local text = table.concat(api.nvim_buf_get_lines(buf, first, stop, false), '\n')
      local revision = vim.fn.sha256(text)
      if name == 'read_section' then
        return { heading = line_at(buf, current_head), text = text, revision = revision }
      end
      assert(name == 'replace_section', 'Unknown note tool')
      assert(type(args) == 'table' and args.revision == revision, 'Section changed; read it again before editing')
      local lines = validate_body(args.text)
      api.nvim_buf_set_lines(buf, first, stop, false, lines)
      return { ok = true, message = 'Updated the live note buffer. Prompts and other headings are unchanged.' }
    end
  end

  local function status(label)
    if not api.nvim_buf_is_loaded(buf) then
      return
    end
    local pos = api.nvim_buf_get_extmark_by_id(buf, status_ns, status_mark, { details = true })
    if #pos == 0 or pos[3].invalid then
      return
    end
    local current = metadata(buf, pos[1])
    if current and current.id == meta.id then
      api.nvim_buf_set_extmark(buf, status_ns, pos[1], 0, {
        id = status_mark,
        virt_text = { { ' [Pi: ' .. label .. ' | ' .. vim.fn.fnamemodify(meta.cwd, ':~') .. ']', 'Comment' } },
        virt_text_pos = 'eol',
        end_row = pos[1], end_col = #line_at(buf, pos[1]), invalidate = true, undo_restore = false,
      })
    end
  end

  -- Coalesce token events so streaming does not redraw and reparse the note for every token.
  local function flush()
    if #pending == 0 then
      return
    end
    local pos = position()
    if not pos then
      error 'Response location changed or note closed; stopped Pi to protect the buffer'
    end
    local delta = table.concat(pending):gsub('\r\n', '\n')
    pending = {}
    local lines = vim.split(delta, '\n', { plain = true })
    for i = 2, #lines do
      lines[i] = '> ' .. lines[i]
    end
    api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
    expected_tail = #lines == 1 and expected_tail .. lines[1] or lines[#lines]
    status 'Writing'
  end

  local function done(err)
    local ok, flush_err = pcall(flush)
    err = stream_error or (not ok and tostring(flush_err)) or err
    closed = true
    active[meta.id] = nil
    status(err and 'Stopped' or 'Done')
    if api.nvim_buf_is_loaded(buf) then
      local _, _, header_row = position()
      if header_row and (err or not has_text) then
        api.nvim_buf_set_lines(buf, header_row, header_row + 1, false, {
          err and '> **Pi (stopped)**' or '> **Pi (no text)**',
        })
      end
      api.nvim_buf_del_extmark(buf, ns, anchor)
      api.nvim_buf_del_extmark(buf, ns, header)
    end
    if err then
      warn(err)
    else
      vim.notify 'Agent notes: Pi finished'
    end
  end

  local callbacks = {
    message_start = function()
      new_message = true
    end,
    text = function(delta)
      if stream_error or type(delta) ~= 'string' or delta == '' then
        return
      end
      if new_message and has_text then
        delta = '\n\n' .. delta
      end
      new_message, has_text = false, true
      table.insert(pending, delta)
      if not scheduled then
        scheduled = true
        vim.defer_fn(function()
          scheduled = false
          if closed then
            return
          end
          local ok, err = pcall(flush)
          if not ok then
            stream_error = tostring(err)
            pending = {}
            if state.abort then
              state.abort()
            end
          end
        end, 80)
      end
    end,
    status = status,
    done = done,
  }
  local opts = { id = meta.id, cwd = meta.cwd, prompt = prompt, resume = resume, command = command }
  if meta.backend == 'acp' then
    opts.mcp_servers = {
      { name = 'agent-notes', command = vim.v.progpath, args = { '-l', bridge, address, state.note_token }, env = {} },
    }
  end
  local ok, abort = pcall(adapter.run, opts, callbacks)
  if ok then
    state.abort = function()
      state.note_token = nil
      abort()
    end
    status 'Running'
  else
    done(tostring(abort))
  end
end

function M.send()
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].filetype ~= 'markdown' or vim.bo[buf].buftype ~= '' or not vim.bo[buf].modifiable then
    return warn 'Open an editable Markdown note'
  end
  local row = api.nvim_win_get_cursor(0)[1] - 1
  local head, last = section_at(buf, row)
  if not head then
    return warn 'Place the cursor under an H2 heading'
  end
  local prompt, resume = pending_prompt(buf, head, last, row)
  if not prompt then
    return warn 'No pending @ai: prompt. Use :AgentNoteReply to add one.'
  end

  local meta, err = metadata(buf, head)
  if err then
    return warn(err)
  end
  if meta then
    return start(buf, head, prompt.row, prompt.text, meta, resume)
  end

  local command = acp_command()
  if type(command) ~= 'table' or type(command[1]) ~= 'string' or vim.fn.executable(command[1]) ~= 1 then
    return warn 'Install the Pi ACP adapter: npm install -g @openma/pi-acp'
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  vim.ui.input({ prompt = 'Agent working directory: ', default = vim.fn.getcwd(), completion = 'dir' }, function(value)
    if not value or vim.trim(value) == '' then
      return
    end
    if not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable or api.nvim_buf_get_changedtick(buf) ~= tick then
      return warn 'Note changed while choosing the directory; submit again'
    end
    local cwd = vim.fn.fnamemodify(vim.fn.expand(value), ':p')
    if vim.fn.isdirectory(cwd) ~= 1 or cwd:find('-->', 1, true) then
      return warn 'Invalid working directory'
    end
    meta = {
      backend = 'acp',
      id = vim.fn.sha256(tostring(vim.uv.hrtime()) .. vim.fn.tempname()),
      cwd = cwd,
    }
    api.nvim_buf_set_lines(buf, head + 1, head + 1, false, { prefix .. vim.json.encode(meta) .. ' -->' })
    start(buf, head, prompt.row + 1, prompt.text, meta, resume)
  end)
end

function M.reply()
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].filetype ~= 'markdown' or vim.bo[buf].buftype ~= '' or not vim.bo[buf].modifiable then
    return warn 'Open an editable Markdown note'
  end
  local head, last = section_at(buf, api.nvim_win_get_cursor(0)[1] - 1)
  if not head then
    return warn 'Place the cursor under an H2 heading'
  end
  local row = last + 1
  while row > head + 1 and vim.trim(line_at(buf, row - 1)) == '' do
    row = row - 1
  end
  api.nvim_buf_set_lines(buf, row, row, false, { '', '@ai: ', '' })
  api.nvim_win_set_cursor(0, { row + 2, 0 })
  vim.cmd 'startinsert!'
end

function M.abort()
  local buf = api.nvim_get_current_buf()
  local head = section_at(buf, api.nvim_win_get_cursor(0)[1] - 1)
  local meta = head and metadata(buf, head)
  local state = meta and active[meta.id]
  if state and state.abort then
    state.abort()
  else
    warn 'No active session under this heading'
  end
end

function M.setup()
  api.nvim_create_user_command('AgentNoteSend', M.send, { desc = 'Send @ai prompt to the heading session' })
  api.nvim_create_user_command('AgentNoteAbort', M.abort, { desc = 'Cancel the active heading session' })
  api.nvim_create_user_command('AgentNoteReply', M.reply, { desc = 'Add a follow-up prompt' })

  local group = api.nvim_create_augroup('AgentNotes', { clear = true })
  api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = 'markdown',
    callback = function(event)
      for _, mapping in ipairs {
        { '<localleader>aa', M.send, 'Send agent note' },
        { '<localleader>ar', M.reply, 'Reply to agent note' },
        { '<localleader>ax', M.abort, 'Cancel agent note' },
      } do
        if vim.fn.maparg(mapping[1]:gsub('<localleader>', vim.g.maplocalleader or '\\'), 'n') == '' then
          vim.keymap.set('n', mapping[1], mapping[2], { buffer = event.buf, desc = mapping[3] })
        end
      end
    end,
  })
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    callback = function(event)
      for _, state in pairs(active) do
        if state.buf == event.buf and state.abort then
          state.abort()
        end
      end
    end,
  })
end

return M
) then
      address = vim.fn.serverstart()
    end
    bridge = api.nvim_get_runtime_file('lua/custom/agent-notes/mcp.lua', false)[1]
    if not bridge or address == '' then
      return warn 'Could not initialize the local note-editing bridge'
    end
  end
  -- Quote every response line so an AI-generated heading cannot create a new session.
  api.nvim_buf_set_lines(buf, row + 1, row + 1, false, { '', '> **Pi**', '> ', '' })
  local header = api.nvim_buf_set_extmark(buf, ns, row + 2, 0, {
    end_row = row + 2, end_col = #'> **Pi**', invalidate = true, undo_restore = false,
  })
  local anchor = api.nvim_buf_set_extmark(buf, ns, row + 3, 2, { right_gravity = true, undo_restore = false })
  local expected_tail = '> '
  local state = { buf = buf }
  active[meta.id] = state
  api.nvim_buf_clear_namespace(buf, status_ns, head, head + 1)
  local status_mark = api.nvim_buf_set_extmark(buf, status_ns, head, 0, {
    virt_text = { { ' [Pi: Running]', 'Comment' } },
    virt_text_pos = 'eol',
    end_row = head, end_col = #line_at(buf, head), invalidate = true, undo_restore = false,
  })
  local has_text, new_message = false, false
  local pending, scheduled, closed, stream_error = {}, false, false, nil

  local function position()
    if not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable then
      return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(buf, ns, anchor, {})
    local start_pos = api.nvim_buf_get_extmark_by_id(buf, ns, header, { details = true })
    if #pos == 0 or #start_pos == 0 or start_pos[3].invalid or pos[1] <= start_pos[1]
      or line_at(buf, start_pos[1]) ~= '> **Pi**' or line_at(buf, pos[1]) ~= expected_tail or pos[2] ~= #expected_tail then
      return nil
    end
    local current_head = section_at(buf, pos[1])
    local current = current_head and metadata(buf, current_head)
    if not current or current.id ~= meta.id or not line_at(buf, pos[1]):match('^> ') then
      return nil
    end
    if start_pos[1] <= current_head then
      return nil
    end
    return pos, current_head, start_pos[1]
  end

  local function status(label)
    if not api.nvim_buf_is_loaded(buf) then
      return
    end
    local pos = api.nvim_buf_get_extmark_by_id(buf, status_ns, status_mark, { details = true })
    if #pos == 0 or pos[3].invalid then
      return
    end
    local current = metadata(buf, pos[1])
    if current and current.id == meta.id then
      api.nvim_buf_set_extmark(buf, status_ns, pos[1], 0, {
        id = status_mark,
        virt_text = { { ' [Pi: ' .. label .. ' | ' .. vim.fn.fnamemodify(meta.cwd, ':~') .. ']', 'Comment' } },
        virt_text_pos = 'eol',
        end_row = pos[1], end_col = #line_at(buf, pos[1]), invalidate = true, undo_restore = false,
      })
    end
  end

  -- Coalesce token events so streaming does not redraw and reparse the note for every token.
  local function flush()
    if #pending == 0 then
      return
    end
    local pos = position()
    if not pos then
      error 'Response location changed or note closed; stopped Pi to protect the buffer'
    end
    local delta = table.concat(pending):gsub('\r\n', '\n')
    pending = {}
    local lines = vim.split(delta, '\n', { plain = true })
    for i = 2, #lines do
      lines[i] = '> ' .. lines[i]
    end
    api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
    expected_tail = #lines == 1 and expected_tail .. lines[1] or lines[#lines]
    status 'Writing'
  end

  local function done(err)
    local ok, flush_err = pcall(flush)
    err = stream_error or (not ok and tostring(flush_err)) or err
    closed = true
    active[meta.id] = nil
    status(err and 'Stopped' or 'Done')
    if api.nvim_buf_is_loaded(buf) then
      local _, _, header_row = position()
      if header_row and (err or not has_text) then
        api.nvim_buf_set_lines(buf, header_row, header_row + 1, false, {
          err and '> **Pi (stopped)**' or '> **Pi (no text)**',
        })
      end
      api.nvim_buf_del_extmark(buf, ns, anchor)
      api.nvim_buf_del_extmark(buf, ns, header)
    end
    if err then
      warn(err)
    else
      vim.notify 'Agent notes: Pi finished'
    end
  end

  local callbacks = {
    message_start = function()
      new_message = true
    end,
    text = function(delta)
      if stream_error or type(delta) ~= 'string' or delta == '' then
        return
      end
      if new_message and has_text then
        delta = '\n\n' .. delta
      end
      new_message, has_text = false, true
      table.insert(pending, delta)
      if not scheduled then
        scheduled = true
        vim.defer_fn(function()
          scheduled = false
          if closed then
            return
          end
          local ok, err = pcall(flush)
          if not ok then
            stream_error = tostring(err)
            pending = {}
            if state.abort then
              state.abort()
            end
          end
        end, 80)
      end
    end,
    status = status,
    done = done,
  }
  local ok, abort = pcall(adapter.run, { id = meta.id, cwd = meta.cwd, prompt = prompt, resume = resume }, callbacks)
  if ok then
    state.abort = abort
    status 'Running'
  else
    done(tostring(abort))
  end
end

function M.send()
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].filetype ~= 'markdown' or vim.bo[buf].buftype ~= '' or not vim.bo[buf].modifiable then
    return warn 'Open an editable Markdown note'
  end
  if vim.fn.executable 'pi' ~= 1 then
    return warn 'Pi is not on PATH'
  end
  local row = api.nvim_win_get_cursor(0)[1] - 1
  local head, last = section_at(buf, row)
  if not head then
    return warn 'Place the cursor under an H2 heading'
  end
  local prompt, resume = pending_prompt(buf, head, last, row)
  if not prompt then
    return warn 'No pending @ai: prompt. Use :AgentNoteReply to add one.'
  end

  local meta, err = metadata(buf, head)
  if err then
    return warn(err)
  end
  if meta then
    return start(buf, head, prompt.row, prompt.text, meta, resume)
  end

  local tick = api.nvim_buf_get_changedtick(buf)
  vim.ui.input({ prompt = 'Agent working directory: ', default = vim.fn.getcwd(), completion = 'dir' }, function(value)
    if not value or vim.trim(value) == '' then
      return
    end
    if not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then
      return warn 'Note changed while choosing the directory; submit again'
    end
    local cwd = vim.fn.fnamemodify(vim.fn.expand(value), ':p')
    if vim.fn.isdirectory(cwd) ~= 1 or cwd:find('-->', 1, true) then
      return warn 'Invalid working directory'
    end
    meta = {
      backend = 'pi',
      id = vim.fn.sha256(tostring(vim.uv.hrtime()) .. vim.fn.tempname()),
      cwd = cwd,
    }
    api.nvim_buf_set_lines(buf, head + 1, head + 1, false, { prefix .. vim.json.encode(meta) .. ' -->' })
    start(buf, head, prompt.row + 1, prompt.text, meta, resume)
  end)
end

function M.reply()
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].filetype ~= 'markdown' or vim.bo[buf].buftype ~= '' or not vim.bo[buf].modifiable then
    return warn 'Open an editable Markdown note'
  end
  local head, last = section_at(buf, api.nvim_win_get_cursor(0)[1] - 1)
  if not head then
    return warn 'Place the cursor under an H2 heading'
  end
  local row = last + 1
  while row > head + 1 and vim.trim(line_at(buf, row - 1)) == '' do
    row = row - 1
  end
  api.nvim_buf_set_lines(buf, row, row, false, { '', '@ai: ', '' })
  api.nvim_win_set_cursor(0, { row + 2, 0 })
  vim.cmd 'startinsert!'
end

function M.abort()
  local buf = api.nvim_get_current_buf()
  local head = section_at(buf, api.nvim_win_get_cursor(0)[1] - 1)
  local meta = head and metadata(buf, head)
  local state = meta and active[meta.id]
  if state and state.abort then
    state.abort()
  else
    warn 'No active session under this heading'
  end
end

function M.setup()
  api.nvim_create_user_command('AgentNoteSend', M.send, { desc = 'Send @ai prompt to the heading session' })
  api.nvim_create_user_command('AgentNoteAbort', M.abort, { desc = 'Cancel the active heading session' })
  api.nvim_create_user_command('AgentNoteReply', M.reply, { desc = 'Add a follow-up prompt' })

  local group = api.nvim_create_augroup('AgentNotes', { clear = true })
  api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = 'markdown',
    callback = function(event)
      for _, mapping in ipairs {
        { '<localleader>aa', M.send, 'Send agent note' },
        { '<localleader>ar', M.reply, 'Reply to agent note' },
        { '<localleader>ax', M.abort, 'Cancel agent note' },
      } do
        if vim.fn.maparg(mapping[1]:gsub('<localleader>', vim.g.maplocalleader or '\\'), 'n') == '' then
          vim.keymap.set('n', mapping[1], mapping[2], { buffer = event.buf, desc = mapping[3] })
        end
      end
    end,
  })
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    callback = function(event)
      for _, state in pairs(active) do
        if state.buf == event.buf and state.abort then
          state.abort()
        end
      end
    end,
  })
end

return M
