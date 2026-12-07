local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local acp = require 'custom.agent-notes.acp'
local util = require 'custom.agent-notes.util'

local guarded, warn = util.guarded, util.warn

local function pick_directory(buf, callback)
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

function M.bind_directory(buf, sec, callback)
  local target = doc.track_unbound_heading(buf, sec)
  pick_directory(buf, guarded(function(cwd)
    local current_sec = target(cwd)
    if not current_sec then return end
    assert(not cwd:find('-->', 1, true) and not cwd:find('[\r\n]'), 'Invalid directory')
    local meta = { backend = 'acp', id = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime())), cwd = cwd }
    assert(vim.fn.executable(acp.command()[1]) == 1, 'Install the ACP adapter: npm install -g pi-acp')
    api.nvim_buf_set_lines(buf, current_sec.head + 1, current_sec.head + 1, false, { doc.meta_line(meta) })
    callback(buf, assert(doc.find(buf, meta.id)))
  end))
end

function M.directory(on_change)
  local buf, sec = doc.current()
  assert(not sec.meta and not doc.reference(sec), 'This idea already has a working directory')
  M.bind_directory(buf, sec, function()
    on_change(buf)
    vim.notify 'Idea working directory selected'
  end)
end

function M.import_session(session_id, on_change)
  local buf, sec = doc.current()
  assert(not sec.meta and not doc.reference(sec) and not sec.log, 'Use a new idea without a session')
  local command = acp.command()
  assert(vim.fn.executable(command[1]) == 1, 'Install the ACP adapter')
  local selected_heading = doc.track_unbound_heading(buf, sec)
  local items
  local function attach(item)
    local target = selected_heading(item)
    if not target then return end
    assert(not target.log, 'Heading changed')
    assert(vim.fn.isdirectory(item.cwd) == 1 and not item.cwd:find('-->', 1, true)
      and not item.cwd:find('[\r\n]'), 'Session working directory is invalid')
    local id = acp.attach(item.sessionId)
    local meta = { backend = 'acp', id = id, cwd = item.cwd, imported = true }
    api.nvim_buf_set_lines(buf, target.head + 1, target.head + 1, false, { doc.meta_line(meta) })
    on_change(buf)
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

return M
