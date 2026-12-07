local M = {}
local api = vim.api

function M.show(text)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n', { plain = true }))
  vim.bo[buf].filetype = 'diff'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  local width = math.max(1, math.floor(vim.o.columns * 0.85))
  local height = math.max(1, math.floor((vim.o.lines - 3) * 0.8))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor', width = width, height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = 'minimal', border = 'rounded', title = 'Agent changes', title_pos = 'center',
  })
  vim.wo[win].wrap = false
  for _, key in ipairs { 'q', '<Esc>' } do
    vim.keymap.set('n', key, function()
      if api.nvim_win_is_valid(win) then
        api.nvim_win_close(win, true)
      end
    end, { buffer = buf, silent = true })
  end
end

local function diff_path(id, key)
  return vim.fs.joinpath(vim.fn.stdpath 'state', 'agent-notes', 'runs', id, key .. '.diff')
end

function M.save_diff(id, key, changes)
  if #changes == 0 then return end
  local path = diff_path(id, key)
  vim.fn.mkdir(vim.fs.dirname(path), 'p', 448)
  assert(vim.fn.writefile(vim.split(table.concat(changes, '\n\n'), '\n', { plain = true }), path) == 0,
    'Could not save run diff')
  if vim.fn.has 'win32' == 0 then pcall(vim.uv.fs_chmod, path, 384) end
end

function M.read_diff(id, key)
  local path = diff_path(id, key)
  if vim.fn.filereadable(path) ~= 1 then return '' end
  return table.concat(vim.fn.readfile(path), '\n')
end

function M.diff(label, before, after)
  if before == after then
    return ''
  end
  return '--- ' .. label .. '\n+++ ' .. label .. '\n' .. vim.diff(before .. '\n', after .. '\n', {
    result_type = 'unified', ctxlen = 3,
  })
end

return M
