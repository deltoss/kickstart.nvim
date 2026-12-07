local M = {}
local doc = require 'custom.agent-notes.document'
local acp = require 'custom.agent-notes.acp'
local cache, pending, failed = {}, {}, {}

local function key(cwd, command)
  return vim.fn.sha256(vim.fs.normalize(cwd) .. '\n' .. vim.json.encode(command))
end

local function cache_path(id)
  return vim.fs.joinpath(vim.fn.stdpath 'cache', 'agent-notes', 'commands', id .. '.json')
end

local function normalize(commands)
  local result = {}
  for _, item in ipairs(type(commands) == 'table' and commands or {}) do
    if type(item) == 'table' and type(item.name) == 'string' and item.name:match('^%S+$') then
      local name = item.name:gsub('^/', '')
      if name ~= '' then
        table.insert(result, { name = name, description = type(item.description) == 'string' and item.description or nil })
      end
    end
  end
  return result
end

function M.cache(cwd, command, commands)
  local id = key(cwd, command)
  local items = normalize(commands)
  cache[id], failed[id] = items, nil
  local path = cache_path(id)
  -- Disposable cache. A failed disk write must not interrupt a conversation.
  pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), 'p', 448)
    local tmp = path .. '.' .. vim.uv.os_getpid() .. '.tmp'
    vim.fn.writefile({ vim.json.encode(items) }, tmp)
    if not vim.uv.fs_rename(tmp, path) then vim.fn.delete(tmp) end
  end)
  return items
end

function M.get(cwd, command, callback)
  local id = key(cwd, command)
  if not cache[id] and vim.fn.filereadable(cache_path(id)) == 1 then
    local ok, items = pcall(function()
      return vim.json.decode(table.concat(vim.fn.readfile(cache_path(id)), '\n'))
    end)
    if ok and type(items) == 'table' and vim.islist(items) then cache[id] = normalize(items) end
  end
  if cache[id] then return callback(cache[id]) end
  if pending[id] then
    table.insert(pending[id], callback)
    return
  end
  if failed[id] and vim.uv.now() - failed[id] < 30000 then return callback({}) end
  pending[id] = { callback }
  local result
  local function done()
    local items = cache[id]
    if result and not items then items = M.cache(cwd, command, result) end
    if not items then failed[id] = vim.uv.now() end
    local waiters = pending[id] or {}
    pending[id] = nil
    for _, waiter in ipairs(waiters) do pcall(waiter, items or {}) end
  end
  local ok = pcall(acp.run, { command = command, cwd = cwd, discover = true }, {
    commands = function(commands) result = commands end,
    done = done,
  })
  if not ok then done() end
end

local function working_directory(buf, row)
  local sec = doc.at(buf, row)
  if not sec then return end
  if doc.reference(sec) then
    local ok, _, root = pcall(doc.resolve, buf, sec)
    if ok then return root.meta.cwd end
    return
  end
  return sec.meta and sec.meta.cwd
end

function M.prefix(line)
  return line:match('^@ai[:;]%s*(/[^%s]*)$')
    or line:match('^%s*[-*+]%s+@ai[:;]%s*(/[^%s]*)$')
end

-- Blink source: only active on slash commands in note prompts.
function M.new()
  return setmetatable({}, { __index = M })
end

function M:enabled()
  return vim.bo.filetype == 'markdown'
end

function M:get_trigger_characters()
  return { '/', ':' }
end

function M:get_completions(ctx, callback)
  local row, col = ctx.cursor[1] - 1, ctx.cursor[2]
  local prefix = M.prefix(ctx.line:sub(1, col))
  local function respond(commands)
    local items = {}
    for _, command in ipairs(commands) do
      local label = '/' .. command.name
      local finish = col + #(ctx.line:sub(col + 1):match('^[^%s]*') or '')
      table.insert(items, {
        label = label,
        filterText = label,
        kind = vim.lsp.protocol.CompletionItemKind.Function,
        documentation = command.description,
        textEdit = {
          newText = label .. ' ',
          range = {
            start = { line = row, character = col - #prefix },
            ['end'] = { line = row, character = finish },
          },
        },
      })
    end
    callback { items = items, is_incomplete_forward = false, is_incomplete_backward = false }
  end
  local cwd = prefix and working_directory(ctx.bufnr, row)
  if not cwd then return respond({}) end
  M.get(cwd, vim.g.agent_notes_acp_command or { 'pi-acp' }, respond)
end

return M
