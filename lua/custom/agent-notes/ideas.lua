local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local acp = require 'custom.agent-notes.acp'
local sessions = require 'custom.agent-notes.sessions'
local util = require 'custom.agent-notes.util'

local guarded = util.guarded
local idea_cursor = api.nvim_create_namespace 'agent-notes-idea-cursor'

local function note_root(buf)
  local configured = vim.g.agent_notes_root
  if configured then
    return vim.fs.normalize(vim.fn.expand(configured))
  end
  local name = api.nvim_buf_get_name(buf)
  return name ~= '' and vim.fs.dirname(name) or vim.fn.getcwd()
end

-- Search only the daily-note directory (or configured root), on demand.
-- Prefer loaded buffers so unsaved notes are included.
local function collect_history(buf, pending_only, callback)
  local root = note_root(buf)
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
          local ref = doc.reference(sec)
          if (sec.meta or ref and (sec.log or #doc.prompts(sec) > 0)) and (not pending_only or doc.is_pending(sec)) then
            table.insert(items, { path = path, id = sec.meta and sec.meta.id, row = sec.head, title = sec.title,
              cwd = sec.meta and sec.meta.cwd, ref = ref, status = doc.is_pending(sec) and 'Pending' or doc.status(sec) })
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
    vim.system({ 'rg', '-l', '--null', '--fixed-strings', '--glob', '*.md', '-e', doc.prefix, '-e', '[[', '--', root },
      { text = false }, vim.schedule_wrap(function(result)
        collect(result.code == 0 and vim.split(result.stdout or '', '\0', { plain = true, trimempty = true }) or {})
      end))
  else
    vim.notify('Install ripgrep to search closed notes', vim.log.levels.WARN)
    collect({})
  end
end

function M.history(pending_only)
  local buf = api.nvim_get_current_buf()
  collect_history(buf, pending_only, function(items)
    if #items == 0 then return vim.notify 'No matching agent notes' end
    vim.ui.select(items, {
      prompt = pending_only and 'Pending ideas' or 'Agent note history',
      format_item = function(item)
        return ('%s  |  %s  |  %s  |  %s'):format(item.title, vim.fs.basename(item.path), item.status, item.cwd and vim.fn.fnamemodify(item.cwd, ':~') or item.ref)
      end,
    }, guarded(function(item)
      if not item then return end
      local target = vim.fn.bufadd(item.path)
      vim.fn.bufload(target)
      local sec
      if item.id then
        sec = doc.find(target, item.id)
      else
        for _, candidate in ipairs(doc.sections(api.nvim_buf_get_lines(target, 0, -1, false))) do
          if candidate.title == item.title and doc.reference(candidate) == item.ref then
            assert(not sec, 'Ambiguous linked idea')
            sec = candidate
          end
        end
      end
      assert(sec, 'Idea moved or no longer exists')
      api.nvim_set_current_buf(target)
      api.nvim_win_set_cursor(0, { sec.head + 1, 0 })
      pcall(vim.cmd, 'normal! zv')
    end))
  end)
end

function M.continue_idea()
  local buf = api.nvim_get_current_buf()
  local cursor = api.nvim_win_get_cursor(0)[1] - 1
  local path = api.nvim_buf_get_name(buf)
  assert(vim.bo[buf].filetype == 'markdown' and vim.bo[buf].modifiable and path ~= '', 'Open a saved Markdown note')
  collect_history(buf, false, function(items)
    local choices = {}
    for _, item in ipairs(items) do
      if item.path ~= path and (not item.id or acp.has_session(item.id))
        and pcall(doc.link, path, item.path, item.title) then
        table.insert(choices, item)
      end
    end
    if #choices == 0 then return vim.notify 'No earlier ideas to continue' end
    vim.ui.select(choices, {
      prompt = 'Continue an idea',
      format_item = function(item)
        return ('%s | %s | %s'):format(item.title, vim.fs.basename(item.path), item.status)
      end,
    }, guarded(function(item)
      if not item then return end
      assert(api.nvim_buf_is_loaded(buf) and vim.bo[buf].modifiable and api.nvim_buf_get_name(buf) == path,
        'Current note changed')
      local link = doc.link(path, item.path, item.title)
      local target = vim.fn.bufadd(item.path)
      assert(api.nvim_buf_is_loaded(target) or vim.fn.filereadable(item.path) == 1, 'Referenced note is missing')
      vim.fn.bufload(target)
      local source
      for _, candidate in ipairs(doc.sections(api.nvim_buf_get_lines(target, 0, -1, false))) do
        if candidate.title == item.title then
          assert(not source, 'Ambiguous idea heading')
          source = candidate
        end
      end
      assert(source and (item.id and source.meta and source.meta.id == item.id
        or not item.id and doc.reference(source) == item.ref), 'Idea no longer exists or changed')
      local _, root = doc.resolve(target, source)
      assert(acp.has_session(root.meta.id), 'Original idea has no saved ACP session yet')
      local _, prompt = doc.insert_idea(buf, cursor, item.title, link)
      api.nvim_set_current_buf(buf)
      api.nvim_win_set_cursor(0, { prompt, 0 })
      pcall(vim.cmd, 'normal! zv')
      vim.cmd 'startinsert!'
    end))
  end)
end

function M.new_section(on_change)
  local buf = api.nvim_get_current_buf()
  assert(vim.bo[buf].filetype == 'markdown' and vim.bo[buf].modifiable, 'Open an editable Markdown note')
  local mark = api.nvim_buf_set_extmark(buf, idea_cursor, api.nvim_win_get_cursor(0)[1] - 1, 0, {})
  vim.ui.input({ prompt = 'Idea name: ' }, guarded(function(input)
    if not api.nvim_buf_is_loaded(buf) then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, idea_cursor, mark, {})
    api.nvim_buf_del_extmark(buf, idea_cursor, mark)
    if input == nil then return end
    assert(pos[1] and api.nvim_get_current_buf() == buf and vim.bo[buf].filetype == 'markdown' and vim.bo[buf].modifiable,
      'Current note changed')
    assert(not input:find('[\r\n%z]'), 'Idea name must be one line')
    local title = vim.trim(input)
    local sec, prompt = doc.insert_idea(buf, pos[1], title ~= '' and title or 'New idea')
    api.nvim_win_set_cursor(0, { prompt, 0 })
    pcall(vim.cmd, 'normal! zv')
    sessions.bind_directory(buf, sec, function(target, sec)
      on_change(target)
      if api.nvim_get_current_buf() ~= target then return end
      api.nvim_win_set_cursor(0, { sec.head + 4, 0 })
      pcall(vim.cmd, 'normal! zv')
      vim.cmd 'startinsert!'
    end)
  end))
end

return M
