local M = {}
local api = vim.api
M.prefix = '<!-- agent-note: '
M.log_heading = '### AI log'

local function fence_marker(line)
  return line:match('^%s*(\x60\x60\x60+)') or line:match('^%s*(~~~+)')
end

-- Scan only top-level Markdown headings, ignoring fenced code and blockquotes.
local function fence_step(line, fence)
  local marker = fence_marker(line)
  if not marker then
    return fence, false
  end
  if not fence then
    return marker, true
  end
  if marker:sub(1, 1) == fence:sub(1, 1) and #marker >= #fence and vim.trim(line) == marker then
    return nil, true
  end
  return fence, true
end

local function parse_meta(line)
  if not line or not vim.startswith(line, M.prefix) then
    return nil
  end
  local ok, meta = pcall(vim.json.decode, line:sub(#M.prefix + 1, -5))
  if line:sub(-4) ~= ' -->' or not ok or type(meta) ~= 'table'
    or type(meta.id) ~= 'string' or #meta.id ~= 64 or not meta.id:match('^%x+$')
    or type(meta.cwd) ~= 'string' or (meta.backend ~= 'acp' and meta.backend ~= 'pi') then
    return nil, 'Invalid agent note metadata'
  end
  return meta
end

function M.meta_line(meta)
  return M.prefix .. vim.json.encode(meta) .. ' -->'
end

function M.sections(lines)
  local result, sec, fence = {}, nil, nil
  for i, line in ipairs(lines) do
    local marker
    fence, marker = fence_step(line, fence)
    if not fence and not marker then
      local hashes, title = line:match('^%s*(##?)%s+(.-)%s*$')
      if hashes and not line:match('^%s%s%s%s') then
        if sec then
          sec.last = i - 1
        end
        sec = nil
        if #hashes == 2 then
          local meta, err = parse_meta(lines[i + 1])
          sec = { head = i - 1, last = #lines, title = title, meta = meta, meta_error = err, lines = lines }
          table.insert(result, sec)
        end
      elseif sec and not sec.log and line == M.log_heading then
        sec.log = i - 1
      end
    end
  end
  return result
end

function M.at(buf, row)
  for _, sec in ipairs(M.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    if row >= sec.head and row < sec.last then
      return sec
    end
  end
end

function M.find(buf, id)
  if not api.nvim_buf_is_loaded(buf) then
    return nil
  end
  local found
  for _, sec in ipairs(M.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    if sec.meta and sec.meta.id == id then
      if found then
        return nil -- duplicate session IDs are ambiguous
      end
      found = sec
    end
  end
  return found
end

local function prompt_text(line)
  return line:match('^@ai[:;]%s*(.*)$') or line:match('^%s*[-*+]%s+@ai[:;]%s*(.*)$')
end

local function log_entry(line)
  return line:match('^#### .- | (.+)$')
end

function M.prompts(sec)
  local lines = sec.lines
  local result, i, fence = {}, sec.head + 2, nil
  local resume = false
  if sec.log then
    for j = sec.log + 2, sec.last do
      local status = log_entry(lines[j])
      if status == 'Done' or status == 'Pending' then
        resume = true
        break
      end
    end
  end
  while i <= sec.last do
    local line = lines[i]
    local marker
    fence, marker = fence_step(line, fence)
    local text = not fence and not marker and prompt_text(line)
    if text then
      local first, parts = i, { text }
      while i < sec.last do
        local following = lines[i + 1]
        if vim.trim(following) == '' or following:match('^%s*#+%s+') or following:match('^%s*>')
          or prompt_text(following) or fence_marker(following) then
          break
        end
        i = i + 1
        table.insert(parts, following)
      end
      local after = i + 1
      while after <= sec.last and vim.trim(lines[after]) == '' do
        after = after + 1
      end
      local answered = lines[after] and lines[after]:match('^> %*%*Pi')
      if answered then
        resume = resume or lines[after] == '> **Pi**' -- older inline transcript format
      elseif vim.trim(table.concat(parts, '\n')) ~= '' then
        local item = { first = first - 1, last = i, text = vim.trim(table.concat(parts, '\n')),
          raw = table.concat(vim.list_slice(lines, first, i), '\n') }
        if sec.log and item.first > sec.log then
          -- Follow-ups written inside a folded conversation refer to that entry.
          for j = first - 1, sec.log + 2, -1 do
            if log_entry(lines[j]) then
              item.context = table.concat(vim.list_slice(lines, j, first - 1), '\n')
              break
            end
          end
        end
        table.insert(result, item)
      end
    end
    i = i + 1
  end
  return result, resume
end

function M.status(sec)
  if sec.log then
    for i = sec.log + 2, sec.last do
      local status = log_entry(sec.lines[i])
      if status then
        return status == 'Running' and 'Interrupted' or status
      end
    end
  end
  return sec.meta and 'Idle' or ''
end

function M.is_pending(sec)
  return #M.prompts(sec) > 0 or M.status(sec) == 'Pending'
end

function M.body(sec)
  local first = sec.head + (sec.meta and 2 or 1)
  local last = sec.log or sec.last
  -- Preserve an old inline transcript if this is a pre-log note.
  do
    for i = first + 1, last do
      if prompt_text(sec.lines[i]) then
        local after = i + 1
        while after <= last and not sec.lines[after]:match('^%s*>') and not prompt_text(sec.lines[after]) do
          after = after + 1
        end
        if sec.lines[after] and sec.lines[after]:match('^> %*%*Pi') then
          last = i - 1
          break
        end
      end
    end
  end
  return first, last, table.concat(vim.list_slice(sec.lines, first + 1, last), '\n')
end

function M.revision(sec)
  local _, _, body = M.body(sec)
  return vim.fn.sha256(sec.title .. '\n' .. body)
end

function M.validate_body(sec, text)
  assert(type(text) == 'string' and #text <= 1024 * 1024 and not text:find('\0', 1, true), 'Invalid replacement')
  local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
  local fence
  for _, line in ipairs(lines) do
    local marker
    fence, marker = fence_step(line, fence)
    if not fence and not marker then
      assert(not line:match('^%s*##?%s+') and line ~= M.log_heading
        and not line:find(M.prefix, 1, true), 'Replacement cannot introduce section boundaries or metadata')
    end
  end
  assert(not fence, 'Replacement contains an unclosed code fence')
  if lines[#lines] ~= '' then
    table.insert(lines, '')
  end

  -- Existing pending prompts may not be changed, removed, or introduced by tools.
  local first, last = M.body(sec)
  local candidate = { '## Body' }
  vim.list_extend(candidate, lines)
  local parsed = M.sections(candidate)[1]
  local expected, actual = {}, {}
  for _, item in ipairs(M.prompts(sec)) do
    if item.first >= first and item.last <= last then
      table.insert(expected, item.raw)
    end
  end
  for _, item in ipairs(M.prompts(parsed)) do
    table.insert(actual, item.raw)
  end
  assert(vim.deep_equal(expected, actual), 'Replacement changes pending prompts; preserve them exactly')
  return lines
end

local function quote(text)
  return vim.tbl_map(function(line)
    return '> ' .. line
  end, vim.split(text, '\n', { plain = true }))
end

-- Move the explicitly submitted prompt into a newest-first, foldable log.
-- Keep the prompt in the log even if the agent fails, so nothing is lost.
function M.begin_turn(buf, sec, item)
  api.nvim_buf_set_lines(buf, item.first, item.last, false, {})
  sec = assert(M.find(buf, sec.meta.id), 'Agent section changed')
  if not sec.log then
    api.nvim_buf_set_lines(buf, sec.last, sec.last, false, { '', M.log_heading, '' })
    sec = assert(M.find(buf, sec.meta.id))
  end
  local timestamp = os.date('%Y-%m-%d %H:%M:%S')
  local stamp = '#### ' .. timestamp .. ' | '
  local index = 1
  local existing = table.concat(sec.lines, '\n')
  while existing:find(stamp, 1, true) do
    index = index + 1
    stamp = '#### ' .. timestamp .. ' (' .. index .. ') | '
  end
  local lines = { '', stamp .. 'Running', '> **You**' }
  vim.list_extend(lines, quote(item.text))
  vim.list_extend(lines, { '', '> **AI**', '> ', '' })
  local at = sec.log + 1
  api.nvim_buf_set_lines(buf, at, at, false, lines)
  return { entry = at + 1, header = at + #lines - 3, tail = at + #lines - 2, stamp = stamp, key = vim.fn.sha256(stamp) }
end

function M.entry_at(sec, row)
  if not sec.log then return end
  local first, selected
  for i = sec.log + 2, sec.last do
    local stamp = sec.lines[i]:match('^(#### .- | ).+$')
    if stamp then
      local entry = { row = i - 1, key = vim.fn.sha256(stamp) }
      first = first or entry
      if row >= entry.row then selected = entry end
    end
  end
  return selected or first
end

-- Insert a reply after the current paragraph/list item or conversation entry.
function M.reply_row(sec, row)
  local lines = sec.lines
  if row == sec.head or row == sec.head + 1 and sec.meta then
    local _, last = M.body(sec)
    for i = sec.head + 2, last do
      if lines[i]:match('^###%s+') then
        return i - 1, ''
      end
    end
    return last, ''
  end
  if sec.log and row >= sec.log then
    local next_row = row + 1
    while next_row < sec.last and not log_entry(lines[next_row + 1]) do
      next_row = next_row + 1
    end
    return next_row, ''
  end
  local fence
  for i = sec.head + 2, row + 1 do
    fence = fence_step(lines[i], fence)
  end
  if fence then
    for i = row + 2, sec.last do
      fence = fence_step(lines[i], fence)
      if not fence then return i, '' end
    end
    error 'Close the code fence before adding a prompt'
  end
  local hashes = (lines[row + 1] or ''):match('^(###+)%s+')
  if hashes then
    local at = row + 1
    while at < (sec.log or sec.last) do
      local next_heading = lines[at + 1]:match('^(#+)%s+')
      if next_heading and #next_heading <= #hashes then break end
      at = at + 1
    end
    return at, ''
  end
  local indent = (lines[row + 1] or ''):match('^(%s*)[-*+]%s+') or (lines[row + 1] or ''):match('^(%s*)%d+[.)]%s+')
  local limit = sec.log or sec.last
  local next_row = row + 1
  while next_row < limit do
    local line = lines[next_row + 1]
    if vim.trim(line) == '' or line:match('^%s*#+%s+') or prompt_text(line) then
      break
    end
    local bullet = line:match('^(%s*)[-*+]%s+') or line:match('^(%s*)%d+[.)]%s+')
    if bullet and (not indent or #bullet <= #indent) then
      break
    end
    next_row = next_row + 1
  end
  return next_row, indent and indent .. '- ' or ''
end

return M
