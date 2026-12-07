local M = {}
local api = vim.api
local questions = {}
local next_question, showing = 0, false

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

function M.maybe_present()
  if not next(questions) or showing or not safe_to_open() then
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
  end
end

function M.ask(owner, prompt, options, callback, free_text)
  next_question = next_question + 1
  local id = next_question
  questions[id] = { id = id, owner = owner, prompt = prompt, options = options or {},
    callback = callback, free_text = free_text }
  vim.defer_fn(M.maybe_present, 300)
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

function M.clear(owner)
  for id, item in pairs(questions) do
    if item.owner == owner then
      questions[id] = nil
    end
  end
end

function M.count()
  return vim.tbl_count(questions)
end

return M
