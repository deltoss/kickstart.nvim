local M = {}
local api = vim.api
M.prefix = '<!-- agent-note: '
M.log_heading = '### AI log'

local function fence_marker(line)
  return line:match('^%s*(```+)') or line:match('^%s*(~~~+)')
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
    or type(meta.cwd) ~= 'string' or meta.backend ~= 'acp'
    or (meta.imported ~= nil and type(meta.imported) ~= 'boolean') then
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

function M.unique_title(buf, title)
  local titles = {}
  for _, section in ipairs(M.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
    titles[section.title] = true
  end
  local candidate, n = title, 1
  while titles[candidate] do
    n = n + 1
    candidate = title .. ' ' .. n
  end
  return candidate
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

-- A standalone heading link as the first nonblank line continues an idea.
-- Session metadata always takes precedence in the original section.
function M.reference(sec)
  if sec.meta or sec.meta_error then return end
  for i = sec.head + 2, sec.last do
    local line = vim.trim(sec.lines[i])
    if line ~= '' then
      local target = line:match('^%[%[([^%[%]]+)%]%]$')
      target = target and target:match('^[^|]+')
      return target and target:find('#', 1, true) and target or nil
    end
  end
end

-- Follow links on demand, using live buffers when available. Daily notes are
-- siblings; explicit relative paths also work without searching the vault.
function M.resolve(buf, sec)
  local seen = {}
  while true do
    local key = buf .. ':' .. sec.head
    assert(not seen[key], 'Circular idea reference')
    seen[key] = true
    assert(not sec.meta_error, sec.meta_error)
    if sec.meta then
      assert(M.find(buf, sec.meta.id), 'Duplicate session metadata')
      return buf, sec
    end

    local ref = assert(M.reference(sec), 'Referenced idea has no agent session')
    local file, heading = ref:match('^([^#]+)#(.+)$')
    assert(file and heading and vim.trim(file) ~= '' and vim.trim(heading) ~= '', 'Invalid idea reference: ' .. ref)
    local name = api.nvim_buf_get_name(buf)
    assert(name ~= '', 'Save the note before following an idea reference')
    if not vim.endswith(file, '.md') then file = file .. '.md' end
    local path = vim.fs.normalize(vim.fs.joinpath(vim.fs.dirname(name), file))
    buf = vim.fn.bufadd(path)
    assert(api.nvim_buf_is_loaded(buf) or vim.fn.filereadable(path) == 1, 'Referenced note not found: ' .. path)
    vim.fn.bufload(buf)
    local match
    for _, candidate in ipairs(M.sections(api.nvim_buf_get_lines(buf, 0, -1, false))) do
      if candidate.title == heading then
        assert(not match, 'Ambiguous idea heading: ' .. ref)
        match = candidate
      end
    end
    sec = assert(match, 'Referenced heading not found: ' .. ref)
  end
end

-- The continuation picker uses the same relative wiki links as handwritten notes.
function M.link(from, target, title)
  local path = vim.fs.normalize(target)
  local base = vim.fs.dirname(vim.fs.normalize(from))
  assert(base and from ~= '', 'Save the current note first')
  local relative = vim.fs.relpath(base, path)
  assert(relative and relative ~= '' and not relative:find('[#|%[%]\r\n]'), 'Target must be in the current note directory')
  assert(title ~= '' and not title:find('[#|%[%]\r\n]'), 'Heading cannot be used in an idea link')
  return '[[' .. relative:gsub('%.md$', '') .. '#' .. title .. ']]'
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
  local resume = sec.meta and sec.meta.imported == true or false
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
      local text = vim.trim(table.concat(parts, '\n'))
      if text ~= '' then
        local item = { first = first - 1, last = i, text = text,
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
  return sec.meta and 'Idle' or M.reference(sec) and 'Linked' or ''
end

function M.is_pending(sec)
  local status = M.status(sec)
  return #M.prompts(sec) > 0 or status == 'Pending' or status == 'Stopped' or status == 'Interrupted'
end

function M.body(sec)
  local first = sec.head + (sec.meta and 2 or 1)
  local last = sec.log or sec.last
  return first, last, table.concat(vim.list_slice(sec.lines, first + 1, last), '\n')
end

local function revision(sec, body)
  return vim.fn.sha256(sec.title .. '\n' .. body)
end

function M.revision(sec)
  local _, _, body = M.body(sec)
  return revision(sec, body)
end

function M.read(sec)
  local _, _, body = M.body(sec)
  return { heading = sec.title, text = body, revision = revision(sec, body) }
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

-- Apply one edit against the same snapshot the agent read. The caller
-- records the diff; document.lua owns the write boundary.
function M.edit(buf, sec, name, args)
  local first, last, body = M.body(sec)
  assert(args.revision == revision(sec, body), 'Section changed; read it again before editing')
  if name == 'rename_section' then
    local title = args.title
    assert(type(title) == 'string' and vim.trim(title) ~= '' and #title <= 200
      and not title:find('[\r\n%z]'), 'Invalid heading')
    local before = sec.lines[sec.head + 1]
    local after = '## ' .. vim.trim(title)
    api.nvim_buf_set_lines(buf, sec.head, sec.head + 1, false, { after })
    return 'note heading', before, after
  end

  local replacement = args.text
  if name == 'edit_section' then
    assert(type(args.old_text) == 'string' and args.old_text ~= ''
      and type(args.new_text) == 'string', 'Invalid edit')
    local a, b = body:find(args.old_text, 1, true)
    assert(a and not body:find(args.old_text, a + 1, true), 'Old text must occur exactly once')
    replacement = body:sub(1, a - 1) .. args.new_text .. body:sub(b + 1)
  else
    assert(name == 'replace_section', 'Unknown note tool')
  end
  local lines = M.validate_body(sec, replacement)
  api.nvim_buf_set_lines(buf, first, last, false, lines)
  return 'note body', body, table.concat(lines, '\n')
end

local function quote(text)
  return vim.tbl_map(function(line)
    return '> ' .. line
  end, vim.split(text, '\n', { plain = true }))
end

local function entry_key(buf, sec, stamp)
  -- Linked days can each have an entry with the same timestamp.
  local prefix = M.reference(sec) and api.nvim_buf_get_name(buf) .. '\n' or ''
  return vim.fn.sha256(prefix .. stamp)
end

-- Move the explicitly submitted prompt into a newest-first, foldable log.
-- Keep the prompt in the log even if the agent fails, so nothing is lost.
function M.begin_turn(buf, sec, item)
  api.nvim_buf_set_lines(buf, item.first, item.last, false, {})
  sec = assert(M.at(buf, sec.head), 'Agent section changed')
  if not sec.log then
    api.nvim_buf_set_lines(buf, sec.last, sec.last, false, { '', M.log_heading, '' })
    sec = assert(M.at(buf, sec.head))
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
  return { entry = at + 1, header = at + #lines - 3, tail = at + #lines - 2, stamp = stamp, key = entry_key(buf, sec, stamp) }
end

function M.entry_at(sec, row, buf)
  if not sec.log then return end
  local first, selected
  for i = sec.log + 2, sec.last do
    local stamp = sec.lines[i]:match('^(#### .- | ).+$')
    if stamp then
      local entry = { row = i - 1, key = entry_key(buf, sec, stamp) }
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

local heading_marks = api.nvim_create_namespace 'agent-notes-heading-picker'

function M.current()
  local buf = api.nvim_get_current_buf()
  assert(vim.bo[buf].filetype == 'markdown' and vim.bo[buf].buftype == '' and vim.bo[buf].modifiable,
    'Open an editable Markdown note')
  local row = api.nvim_win_get_cursor(0)[1] - 1
  local sec = M.at(buf, row)
  assert(sec and sec.title ~= 'Daily Note', 'Place the cursor under an idea H2')
  assert(not sec.meta_error, sec.meta_error)
  return buf, sec, row
end

-- Track a fresh heading across an asynchronous picker. Consume the mark once.
function M.track_unbound_heading(buf, sec)
  local mark = api.nvim_buf_set_extmark(buf, heading_marks, sec.head, 0, {
    end_row = sec.head, end_col = #(api.nvim_buf_get_lines(buf, sec.head, sec.head + 1, false)[1] or ''), invalidate = true, undo_restore = false,
  })
  return function(selected)
    if not api.nvim_buf_is_loaded(buf) then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, heading_marks, mark, { details = true })
    api.nvim_buf_del_extmark(buf, heading_marks, mark)
    if not selected then return end
    assert(#pos > 0 and not pos[3].invalid and vim.bo[buf].modifiable, 'Heading changed while choosing')
    local section = M.at(buf, pos[1])
    assert(section and section.head == pos[1] and not section.meta and not section.meta_error
      and not doc.reference(section), 'Heading changed')
    return section
  end
end

return M
