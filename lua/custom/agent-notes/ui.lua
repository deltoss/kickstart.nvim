local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local questions, results = {}, {}
local next_question, showing, quiet_until = 0, false, 0

function M.folder(buf, callback)
  local note = api.nvim_buf_get_name(buf)
  local items, seen = {}, {}
  local function add(path, label)
    path = vim.fs.normalize(path)
    if not seen[path] and vim.fn.isdirectory(path) == 1 then
      seen[path] = true
      table.insert(items, { path = path, label = label })
    end
  end
  add(note ~= '' and vim.fs.dirname(note) or vim.fn.getcwd(), 'Note directory')
  add(vim.fn.getcwd(), 'Current directory')

  local function pick(paths)
    for _, path in ipairs(paths) do
      add(path)
    end
    table.insert(items, { label = 'Choose another directory...' })
    vim.ui.select(items, {
      prompt = 'Agent working directory',
      format_item = function(item)
        local path = item.path and vim.fn.fnamemodify(item.path, ':~')
        return item.label and (item.label .. (path and '  ' .. path or '')) or path
      end,
    }, function(choice)
      if not choice then
        return callback(nil)
      end
      local function selected(path)
        if path and vim.trim(path) ~= '' then
          path = vim.fn.fnamemodify(vim.fn.expand(path), ':p')
          if vim.fn.isdirectory(path) ~= 1 then
            vim.notify('Invalid directory: ' .. path, vim.log.levels.WARN)
            return callback(nil)
          end
          if vim.fn.executable 'zoxide' == 1 then
            pcall(vim.system, { 'zoxide', 'add', '--', path })
          end
          callback(path)
        else
          callback(nil)
        end
      end
      if choice.path then
        selected(choice.path)
      else
        vim.schedule(function()
          vim.ui.input({ prompt = 'Directory: ', default = vim.fn.getcwd(), completion = 'dir' }, selected)
        end)
      end
    end)
  end

  if vim.fn.executable 'zoxide' == 1 then
    vim.system({ 'zoxide', 'query', '-l' }, { text = true }, vim.schedule_wrap(function(result)
      pick(result.code == 0 and vim.split(vim.trim(result.stdout or ''), '\n', { plain = true, trimempty = true }) or {})
    end))
  else
    pick({})
  end
end

-- Questions and permissions stay pending if a picker is dismissed.
-- Never open another picker while an input or float is active.
local function safe_to_open()
  return api.nvim_get_mode().mode == 'n' and vim.fn.pumvisible() == 0
    and api.nvim_win_get_config(api.nvim_get_current_win()).relative == ''
end

local function present(item)
  if showing or not questions[item.id] then
    return
  end
  showing = true
  local function close(value)
    showing = false
    if not questions[item.id] then
      return
    end
    if value == nil then
      item.deferred = true
      M.quiet()
      vim.notify 'Agent question deferred; use _aq to answer'
      return
    end
    questions[item.id] = nil
    item.callback(value)
  end

  local function input()
    vim.ui.input({ prompt = item.prompt .. ': ' }, close)
  end
  if #item.options == 0 then
    input()
  else
    local choices = vim.list_extend({}, item.options)
    local other = { label = 'Other...' }
    if item.free_text then
      table.insert(choices, other)
    end
    vim.ui.select(choices, {
      prompt = item.prompt,
      format_item = function(choice)
        return type(choice) == 'table' and (choice.name or choice.label) or tostring(choice)
      end,
    }, function(choice)
      if choice == other then
        vim.schedule(input)
      else
        close(choice)
      end
    end)
  end
end

function M.maybe_question()
  if showing or not safe_to_open() or vim.uv.now() < quiet_until then
    return
  end
  local oldest
  for _, item in pairs(questions) do
    if not item.deferred and (not oldest or item.id < oldest.id) then
      oldest = item
    end
  end
  if oldest then
    present(oldest)
  elseif #results > 0 then
    local item = table.remove(results, 1)
    M.float(item.title, item.text, 'markdown')
  end
end

function M.quiet()
  quiet_until = vim.uv.now() + 10000
  vim.defer_fn(M.maybe_question, 10000)
end

function M.result(title, text, diff)
  if vim.g.agent_notes_result_popup == false then return end
  if diff and diff ~= '' then
    local fence = string.rep(string.char(96), 4)
    text = '## Changes\n' .. fence .. 'diff\n' .. diff .. '\n' .. fence .. '\n\n## Response\n\n' .. text
  end
  table.insert(results, { title = title, text = text })
  vim.defer_fn(M.maybe_question, 300)
end

function M.ask(owner, prompt, options, callback, free_text)
  next_question = next_question + 1
  local id = next_question
  questions[id] = { id = id, owner = owner, prompt = prompt, options = options or {},
    callback = callback, free_text = free_text }
  vim.defer_fn(M.maybe_question, 300)
  return id
end

function M.answer()
  if showing then
    return
  end
  local items = vim.tbl_values(questions)
  table.sort(items, function(a, b) return a.id < b.id end)
  if #items == 0 then
    return vim.notify 'No pending agent questions'
  elseif #items == 1 then
    return present(items[1])
  end
  vim.ui.select(items, {
    prompt = 'Pending agent questions',
    format_item = function(item) return item.prompt end,
  }, function(item)
    if item then
      vim.schedule(function() present(item) end)
    end
  end)
end

function M.clear_questions(owner)
  for id, item in pairs(questions) do
    if item.owner == owner then
      questions[id] = nil
    end
  end
end

function M.question_count()
  return vim.tbl_count(questions)
end

function M.float(title, text, filetype)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n', { plain = true }))
  vim.bo[buf].filetype = filetype
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  local width = math.max(1, math.floor(vim.o.columns * 0.85))
  local height = math.max(1, math.floor((vim.o.lines - 3) * 0.8))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor', width = width, height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = 'minimal', border = 'rounded', title = title, title_pos = 'center',
  })
  vim.wo[win].wrap = filetype == 'markdown'
  for _, key in ipairs { 'q', '<Esc>' } do
    vim.keymap.set('n', key, function()
      if api.nvim_win_is_valid(win) then
        api.nvim_win_close(win, true)
        M.quiet()
      end
    end, { buffer = buf, silent = true })
  end
end

local function state_path(id, key, extension)
  return vim.fs.joinpath(vim.fn.stdpath 'state', 'agent-notes', 'runs', id, key .. extension)
end

function M.save_run(id, key, changes, activity)
  local path = state_path(id, key, '.json')
  vim.fn.mkdir(vim.fs.dirname(path), 'p', 448)
  assert(vim.fn.writefile({ vim.json.encode({ changes = changes, activity = activity }) }, path) == 0,
    'Could not save run history')
  if vim.fn.has 'win32' == 0 then pcall(vim.uv.fs_chmod, path, 384) end
end

function M.read_run(id, key)
  local path = state_path(id, key, '.json')
  if vim.fn.filereadable(path) ~= 1 then return {} end
  local ok, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), '\n'))
  return ok and type(data) == 'table' and data or {}
end

function M.diff(label, before, after)
  if before == after then
    return ''
  end
  return '--- ' .. label .. '\n+++ ' .. label .. '\n' .. vim.diff(before .. '\n', after .. '\n', {
    result_type = 'unified', ctxlen = 3,
  })
end

function M.note_root(buf)
  local configured = vim.g.agent_notes_root
  if configured then
    return vim.fs.normalize(vim.fn.expand(configured))
  end
  local name = api.nvim_buf_get_name(buf)
  return name ~= '' and vim.fs.dirname(name) or vim.fn.getcwd()
end

local archive_suffix = ' - AI Archive.md'
function M.is_archive(path)
  return vim.endswith(path, archive_suffix)
end

function M.archive_path(path)
  return M.is_archive(path) and (path:sub(1, -#archive_suffix - 1) .. '.md')
    or (path:gsub('%.md$', '') .. archive_suffix)
end

local function archive_index(buf, sec, archive, remove)
  local marker = '<!-- archived-idea:' .. sec.meta.id .. ' -->'
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  for _, index in ipairs(doc.sections(lines)) do
    if index.title == 'AI archive' and not index.meta then
      for i = index.head + 2, index.last do
        if lines[i]:find(marker, 1, true) then
          if remove then api.nvim_buf_set_lines(buf, i - 1, i, false, {}) end
          return
        end
      end
      if remove then return end
      local file = vim.fs.basename(archive):gsub('%.md$', '')
      local title = sec.title:gsub('[%[%]|#]', ' ')
      local entry = '- [[' .. file .. '#' .. title .. '|' .. title .. ']] ' .. marker
      api.nvim_buf_set_lines(buf, index.last, index.last, false, { entry })
      return
    end
  end
  if not remove then
    local file = vim.fs.basename(archive):gsub('%.md$', '')
    local title = sec.title:gsub('[%[%]|#]', ' ')
    api.nvim_buf_set_lines(buf, #lines, #lines, false, {
      '', '## AI archive', '', '- [[' .. file .. '#' .. title .. '|' .. title .. ']] ' .. marker,
    })
  end
end

-- Destination is written first. If it fails, the source is never deleted.
function M.move_section(buf, sec)
  local path = api.nvim_buf_get_name(buf)
  assert(path ~= '' and vim.endswith(path, '.md'), 'Save the note before archiving')
  local destination = M.archive_path(path)
  local restoring = M.is_archive(path)
  local target = vim.fn.bufadd(destination)
  vim.fn.bufload(target)
  assert(vim.bo[target].modifiable, 'Archive is not editable')
  for _, existing in ipairs(doc.sections(api.nvim_buf_get_lines(target, 0, -1, false))) do
    assert(not existing.meta or existing.meta.id ~= sec.meta.id, 'The destination already contains this session')
  end
  local lines = api.nvim_buf_get_lines(buf, sec.head, sec.last, false)
  if restoring then archive_index(target, sec, path, true) end
  local old = api.nvim_buf_get_lines(target, 0, -1, false)
  local at = #old == 1 and old[1] == '' and 0 or #old
  local insert = at > 0 and { '' } or {}
  vim.list_extend(insert, lines)
  api.nvim_buf_set_lines(target, at, at == 0 and #old or at, false, insert)
  local ok, err = pcall(api.nvim_buf_call, target, function() vim.cmd 'update' end)
  if not ok then
    -- Leave a recoverable copy in the destination buffer, but not remove source.
    error('Could not save destination: ' .. tostring(err))
  end
  api.nvim_buf_set_lines(buf, sec.head, sec.last, false, {})
  if not restoring then archive_index(buf, sec, destination, false) end
  local saved, save_err = pcall(api.nvim_buf_call, buf, function() vim.cmd 'update' end)
  if not saved then
    vim.notify('Destination saved, source still has unsaved changes: ' .. tostring(save_err), vim.log.levels.WARN)
  end
  return target
end

-- Search only the daily-note directory (or configured root), on demand.
-- Prefer loaded buffers so unsaved notes are included.
function M.history(buf, pending_only, callback)
  local root = M.note_root(buf)
  local files, loaded = {}, {}
  local function norm(path)
    return vim.fs.normalize(path)
  end
  for _, b in ipairs(api.nvim_list_bufs()) do
    local path = norm(api.nvim_buf_get_name(b))
    if api.nvim_buf_is_loaded(b) and vim.endswith(path, '.md') then
      loaded[path] = b
      if vim.fs.dirname(path) == root or vim.startswith(path, root .. '/') then
        files[path] = true
      end
    end
  end
  local function collect(paths)
    for _, path in ipairs(paths) do
      if path ~= '' then files[norm(path)] = true end
    end
    local items = {}
    for path in pairs(files) do
      local b = loaded[path]
      local ok, lines = pcall(function()
        return b and api.nvim_buf_get_lines(b, 0, -1, false) or vim.fn.readfile(path)
      end)
      if ok then
        for _, sec in ipairs(doc.sections(lines)) do
          local archived = M.is_archive(path)
          if sec.meta and (not pending_only or not archived and doc.is_pending(sec)) then
            table.insert(items, { path = path, id = sec.meta.id, row = sec.head, title = sec.title,
              cwd = sec.meta.cwd, status = doc.is_pending(sec) and 'Pending' or doc.status(sec), archived = archived })
          end
        end
      end
    end
    table.sort(items, function(a, b)
      return a.path == b.path and a.row < b.row or a.path > b.path
    end)
    callback(items)
  end
  if vim.fn.executable 'rg' == 1 then
    vim.system({ 'rg', '-l', '--null', '--fixed-strings', '--glob', '*.md', '--', doc.prefix, root },
      { text = false }, vim.schedule_wrap(function(result)
        collect(result.code == 0 and vim.split(result.stdout or '', '\0', { plain = true, trimempty = true }) or {})
      end))
  else
    vim.notify('Install ripgrep to search closed notes', vim.log.levels.WARN)
    collect({})
  end
end

return M
