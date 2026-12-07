local M = {}
local doc = require 'custom.agent-notes.document'
local cache = {}

local function key(cwd, command)
  return vim.fs.normalize(cwd) .. '\n' .. vim.json.encode(command)
end

function M.cache(cwd, command, commands)
  local skills = {}
  for _, item in ipairs(commands) do
    if type(item) == 'table' and type(item.name) == 'string' and item.name:match('^skill:.+') then
      table.insert(skills, { name = item.name, description = item.description })
    end
  end
  cache[key(cwd, command)] = skills
end

local function skills(buf, row)
  local sec = doc.at(buf, row)
  if not sec then return {} end
  -- Resolve linked working directories on demand; no ACP process is started.
  local cwd = sec.meta and sec.meta.cwd
  if doc.reference(sec) then
    local ok, _, root = pcall(doc.resolve, buf, sec)
    if not ok then return {} end
    cwd = root.meta.cwd
  end
  -- An unbound heading has no selected working directory yet.
  if not cwd then return {} end
  return cache[key(cwd, vim.g.agent_notes_acp_command or { 'pi-acp' })] or {}
end

function M.prefix(line)
  return line:match('^@ai[:;]%s*(/skill:[^%s]*)$')
    or line:match('^%s*[-*+]%s+@ai[:;]%s*(/skill:[^%s]*)$')
end

-- Blink source: no changes to general Markdown completion.
function M.new()
  return setmetatable({}, { __index = M })
end

function M:enabled()
  return vim.bo.filetype == 'markdown'
end

function M:get_trigger_characters()
  return { ':' }
end

function M:get_completions(ctx, callback)
  local row, col = ctx.cursor[1] - 1, ctx.cursor[2]
  local prefix = M.prefix(ctx.line:sub(1, col))
  local items = {}
  if prefix then
    for _, skill in ipairs(skills(ctx.bufnr, row)) do
      local label = '/' .. skill.name
      local finish = col + #(ctx.line:sub(col + 1):match('^[^%s]*') or '')
      table.insert(items, {
        label = label,
        filterText = label,
        kind = vim.lsp.protocol.CompletionItemKind.Function,
        documentation = type(skill.description) == 'string' and skill.description or nil,
        textEdit = {
          newText = label .. ' ',
          range = {
            start = { line = row, character = col - #prefix },
            ['end'] = { line = row, character = finish },
          },
        },
      })
    end
  end
  callback { items = items, is_incomplete_forward = false, is_incomplete_backward = false }
end

return M
