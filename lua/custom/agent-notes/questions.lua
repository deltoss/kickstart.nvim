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

local function close_preview(item)
  local win = item.preview
  item.preview = nil
  if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
end

local function preview(item)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(item.prompt, '\n', { plain = true }))
  vim.bo[buf].modifiable = false

  local width = math.max(1, math.min(88, vim.o.columns - 4))
  local col = math.floor((vim.o.columns - width - 2) / 2)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = 1, col = col, width = width, height = 1,
    style = 'minimal', border = 'rounded', title = ' Agent question ', focusable = false,
  })
  item.preview = win
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  local total = api.nvim_win_text_height(win, {}).all
  local height = math.min(total, math.max(1, math.floor((vim.o.lines - vim.o.cmdheight) * 0.4)))
  local keys = {}
  if height < total then
    local function scroll(key)
      return { key, function()
        if api.nvim_win_is_valid(win) then
          api.nvim_win_call(win, function() vim.cmd.normal { vim.keycode(key), bang = true } end)
        end
      end, mode = { 'n', 'i' }, desc = 'Scroll agent question' }
    end
    keys.question_up = scroll('<PageUp>')
    keys.question_down = scroll('<PageDown>')
    api.nvim_win_set_config(win, { title = ' Agent question (PgUp/PgDn) ' })
  end
  api.nvim_win_set_height(win, height)
  return { row = height + 3, col = col, width = width, keys = keys }
end

local function present(item)
  if showing or not questions[item.id] then
    return
  end
  local answer = preview(item)
  showing = true
  local function close(value)
    close_preview(item)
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
    if not questions[item.id] then return close() end
    vim.ui.input({ prompt = 'Answer: ', win = answer, expand = false }, close)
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
      prompt = 'Answer',
      snacks = {
        layout = { layout = { row = answer.row, col = answer.col, width = answer.width, min_width = 1 } },
        win = { input = { keys = answer.keys }, list = { keys = answer.keys } },
      },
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
    format_item = function(item) return vim.trim(item.prompt):match('^[^\r\n]*') end,
  }, function(item)
    if item then
      vim.schedule(function() present(item) end)
    end
  end)
end

function M.clear(owner)
  for id, item in pairs(questions) do
    if item.owner == owner then
      close_preview(item)
      questions[id] = nil
    end
  end
end

function M.count()
  return vim.tbl_count(questions)
end

return M
