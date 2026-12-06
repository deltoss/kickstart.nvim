local M = {}
local api = vim.api
local ns = api.nvim_create_namespace 'agent-notes'
local status_ns = api.nvim_create_namespace 'agent-notes-status'
local active = {}
local adapters = { pi = 'custom.agent-notes.pi' }
local prefix = '<!-- agent-note: '

local function warn(message)
  vim.notify('Agent notes: ' .. message, vim.log.levels.WARN)
end

-- Return H2 boundaries outside fenced code. Rows are zero-based.
local function section_at(buf, row)
  local head, fence
  for i, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local marker = line:match('^%s*(' .. string.rep(string.char(96), 3) .. '+)') or line:match('^%s*(~~~+)')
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
  return line:match('^@ai:%s*(.*)
  if active[meta.id] then
    return warn('This heading is already running')
  end
  if vim.fn.isdirectory(meta.cwd) ~= 1 then
    return warn('Working directory does not exist: ' .. meta.cwd)
  end

  local adapter = require(adapters[meta.backend])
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

  local function done(err)
    status(err and 'Stopped' or 'Done')
    active[meta.id] = nil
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
      if type(delta) ~= 'string' or delta == '' then
        return
      end
      local pos = position()
      if not pos then
        error 'Response location changed or the note was closed; stopping Pi to protect the buffer'
      end
      if new_message and has_text then
        delta = '\n\n' .. delta
      end
      new_message, has_text = false, true
      local lines = vim.split(delta:gsub('\r\n', '\n'), '\n', { plain = true })
      for i = 2, #lines do
        lines[i] = '> ' .. lines[i]
      end
      api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
      expected_tail = #lines == 1 and expected_tail .. lines[1] or lines[#lines]
      status 'Writing'
    end,
    status = status,
    done = done,
  }
  local ok, abort = pcall(adapter.run, { id = meta.id, cwd = meta.cwd, prompt = prompt, resume = resume }, callbacks)
  if ok then
    state.abort = abort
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
        if vim.fn.maparg(mapping[1], 'n') == '' then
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
) or line:match('^%s*[-*]%s+@ai:%s*(.*)
  if active[meta.id] then
    return warn('This heading is already running')
  end
  if vim.fn.isdirectory(meta.cwd) ~= 1 then
    return warn('Working directory does not exist: ' .. meta.cwd)
  end

  local adapter = require(adapters[meta.backend])
  -- Quote every response line so an AI-generated heading cannot create a new session.
  api.nvim_buf_set_lines(buf, row + 1, row + 1, false, { '', '> **Pi**', '> ', '' })
  local anchor = api.nvim_buf_set_extmark(buf, ns, row + 3, 2, { right_gravity = true })
  local state = { buf = buf }
  active[meta.id] = state
  local status_mark = api.nvim_buf_set_extmark(buf, ns, head, 0, {
    virt_text = { { ' [Pi: Running]', 'Comment' } },
    virt_text_pos = 'eol',
  })
  local has_text, new_message = false, false

  local function position()
    if not api.nvim_buf_is_loaded(buf) then
      return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(buf, ns, anchor, {})
    if #pos == 0 then
      return nil
    end
    local current_head = section_at(buf, pos[1])
    local current = current_head and metadata(buf, current_head)
    if not current or current.id ~= meta.id or not line_at(buf, pos[1]):match('^> ') then
      return nil
    end
    return pos, current_head
  end

  local function status(label)
    local _, current_head = position()
    if current_head then
      api.nvim_buf_set_extmark(buf, ns, current_head, 0, {
        id = status_mark,
        virt_text = { { ' [Pi: ' .. label .. ']', 'Comment' } },
        virt_text_pos = 'eol',
      })
    end
  end

  local function done(err)
    status(err and 'Stopped' or 'Done')
    active[meta.id] = nil
    if api.nvim_buf_is_loaded(buf) then
      api.nvim_buf_del_extmark(buf, ns, anchor)
      api.nvim_buf_del_extmark(buf, ns, status_mark)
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
      if type(delta) ~= 'string' or delta == '' then
        return
      end
      local pos = position()
      if not pos then
        error 'Response location changed or the note was closed; stopping Pi to protect the buffer'
      end
      if new_message and has_text then
        delta = '\n\n' .. delta
      end
      new_message, has_text = false, true
      local lines = vim.split(delta:gsub('\r\n', '\n'), '\n', { plain = true })
      for i = 2, #lines do
        lines[i] = '> ' .. lines[i]
      end
      api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
      status 'Writing'
    end,
    status = status,
    done = done,
  }
  local ok, abort = pcall(adapter.run, { id = meta.id, cwd = meta.cwd, prompt = prompt }, callbacks)
  if ok then
    state.abort = abort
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
  local head = section_at(buf, row)
  local prompt = line_at(buf, row):match('^@ai:%s*(.+)$')
  if not head or not prompt or vim.trim(prompt) == '' then
    return warn 'Place the cursor on an @ai: prompt under an H2 heading'
  end

  local meta, err = metadata(buf, head)
  if err then
    return warn(err)
  end
  if meta then
    return start(buf, head, row, prompt, meta)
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
    start(buf, head, row + 1, prompt, meta)
  end)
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
end

return M
)
end

-- Pick the pending prompt under the cursor, otherwise the first in the section.
-- A response heading immediately after a prompt marks it as submitted.
local function pending_prompt(buf, head, last, cursor)
  local lines = api.nvim_buf_get_lines(buf, head + 1, last + 1, false)
  local i, first, selected, resume, fence = 1, nil, nil, false, nil
  while i <= #lines do
    local line = lines[i]
    local marker = line:match('^%s*(' .. string.rep(string.char(96), 3) .. '+)') or line:match('^%s*(~~~+)')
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
            or prompt_at(next_line) or next_line:match('^%s*' .. string.rep(string.char(96), 3)) or next_line:match('^%s*~~~') then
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

local function start(buf, head, row, prompt, meta, resume)
  if active[meta.id] then
    return warn('This heading is already running')
  end
  if vim.fn.isdirectory(meta.cwd) ~= 1 then
    return warn('Working directory does not exist: ' .. meta.cwd)
  end

  local adapter = require(adapters[meta.backend])
  -- Quote every response line so an AI-generated heading cannot create a new session.
  api.nvim_buf_set_lines(buf, row + 1, row + 1, false, { '', '> **Pi**', '> ', '' })
  local anchor = api.nvim_buf_set_extmark(buf, ns, row + 3, 2, { right_gravity = true })
  local state = { buf = buf }
  active[meta.id] = state
  local status_mark = api.nvim_buf_set_extmark(buf, ns, head, 0, {
    virt_text = { { ' [Pi: Running]', 'Comment' } },
    virt_text_pos = 'eol',
  })
  local has_text, new_message = false, false

  local function position()
    if not api.nvim_buf_is_loaded(buf) then
      return nil
    end
    local pos = api.nvim_buf_get_extmark_by_id(buf, ns, anchor, {})
    if #pos == 0 then
      return nil
    end
    local current_head = section_at(buf, pos[1])
    local current = current_head and metadata(buf, current_head)
    if not current or current.id ~= meta.id or not line_at(buf, pos[1]):match('^> ') then
      return nil
    end
    return pos, current_head
  end

  local function status(label)
    local _, current_head = position()
    if current_head then
      api.nvim_buf_set_extmark(buf, ns, current_head, 0, {
        id = status_mark,
        virt_text = { { ' [Pi: ' .. label .. ']', 'Comment' } },
        virt_text_pos = 'eol',
      })
    end
  end

  local function done(err)
    status(err and 'Stopped' or 'Done')
    active[meta.id] = nil
    if api.nvim_buf_is_loaded(buf) then
      api.nvim_buf_del_extmark(buf, ns, anchor)
      api.nvim_buf_del_extmark(buf, ns, status_mark)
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
      if type(delta) ~= 'string' or delta == '' then
        return
      end
      local pos = position()
      if not pos then
        error 'Response location changed or the note was closed; stopping Pi to protect the buffer'
      end
      if new_message and has_text then
        delta = '\n\n' .. delta
      end
      new_message, has_text = false, true
      local lines = vim.split(delta:gsub('\r\n', '\n'), '\n', { plain = true })
      for i = 2, #lines do
        lines[i] = '> ' .. lines[i]
      end
      api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
      status 'Writing'
    end,
    status = status,
    done = done,
  }
  local ok, abort = pcall(adapter.run, { id = meta.id, cwd = meta.cwd, prompt = prompt }, callbacks)
  if ok then
    state.abort = abort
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
  local head = section_at(buf, row)
  local prompt = line_at(buf, row):match('^@ai:%s*(.+)$')
  if not head or not prompt or vim.trim(prompt) == '' then
    return warn 'Place the cursor on an @ai: prompt under an H2 heading'
  end

  local meta, err = metadata(buf, head)
  if err then
    return warn(err)
  end
  if meta then
    return start(buf, head, row, prompt, meta)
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
    start(buf, head, row + 1, prompt, meta)
  end)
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
end

return M
