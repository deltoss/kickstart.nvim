local M = {}

function M.warn(message)
  vim.notify('Agent notes: ' .. tostring(message), vim.log.levels.WARN)
end

function M.guarded(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then M.warn(err) end
  end
end

return M
