local M = {}
local api = vim.api
local doc = require 'custom.agent-notes.document'
local questions = require 'custom.agent-notes.questions'
local review = require 'custom.agent-notes.changes'
local acp = require 'custom.agent-notes.acp'

local function line_at(buf, row)
  return api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
end

-- Own the live response, its anchors, MCP tools and cleanup for a single turn.
-- Register the returned state before run() so callbacks can find it immediately.
function M.new(opts)
  local buf, sec, item = opts.buf, opts.section, opts.item
  local root_buf, root = opts.root_buf, opts.root
  local marks = opts.namespace
  local command = opts.command
  local meta = root.meta
  local id = meta.id
  local ref = doc.reference(sec)
  assert(vim.bo[buf].modifiable and vim.bo[root_buf].modifiable, 'Idea notes must be editable')
  assert(vim.fn.isdirectory(meta.cwd) == 1, 'Working directory does not exist: ' .. meta.cwd)
  assert(type(command) == 'table' and type(command[1]) == 'string' and vim.fn.executable(command[1]) == 1,
    'Install the ACP adapter: npm install -g pi-acp')
  local address = vim.v.servername
  if address == '' or address:match(':%d+$') then
    address = vim.fn.serverstart()
  end
  local bridge = api.nvim_get_runtime_file('lua/custom/agent-notes/mcp.lua', false)[1]
  assert(bridge and address ~= '', 'Could not initialize the note bridge')

  local log = doc.begin_turn(buf, sec, item)
  local entry = api.nvim_buf_set_extmark(buf, marks, log.entry, 0, {
    end_row = log.entry, end_col = #(log.stamp .. 'Running'), invalidate = true, undo_restore = false,
  })
  local header = api.nvim_buf_set_extmark(buf, marks, log.header, 0, {
    end_row = log.header, end_col = #doc.ai_heading, invalidate = true, undo_restore = false,
  })
  local anchor = api.nvim_buf_set_extmark(buf, marks, log.tail, 2, { right_gravity = true, undo_restore = false })
  local state = {
    buf = buf, root_buf = root_buf, mark = entry, status = 'Running', run_key = log.key,
  }
  local changes, answers, tool_diffs = {}, {}, {}
  local expected_tail = '> '
  local pending, response = {}, {}
  local scheduled, closed, stream_error

  local function position()
    if not api.nvim_buf_is_loaded(buf) or not vim.bo[buf].modifiable then return end
    local pos = api.nvim_buf_get_extmark_by_id(buf, marks, anchor, {})
    local head = api.nvim_buf_get_extmark_by_id(buf, marks, header, { details = true })
    local run = api.nvim_buf_get_extmark_by_id(buf, marks, entry, { details = true })
    if #pos == 0 or #head == 0 or #run == 0 or head[3].invalid or run[3].invalid then return end

    local section = doc.at(buf, run[1])
    if not section or not section.log or doc.reference(section) ~= ref then return end
    if not ref and (not section.meta or section.meta.id ~= id) then return end

    -- Reject moved/deleted log boundaries or user edits to the streaming tail.
    if run[1] <= section.log or run[1] >= head[1] or pos[1] <= head[1] or pos[1] >= section.last then return end
    if line_at(buf, run[1]) ~= log.stamp .. 'Running' or line_at(buf, head[1]) ~= doc.ai_heading then return end
    if line_at(buf, pos[1]) ~= expected_tail or pos[2] ~= #expected_tail then return end
    return pos, section, run[1]
  end

  local function status(label)
    label = tostring(label):gsub('[\r\n]+', ' '):sub(1, 160)
    if state.status ~= label then
      state.status = label
      opts.on_change()
    end
  end

  local function record_diff(label, before, after)
    local diff = review.diff(label, before, after)
    if diff ~= '' then table.insert(changes, diff) end
  end

  state.token = vim.fn.sha256(vim.fn.tempname() .. tostring(vim.uv.hrtime()))
  state.note_tool = function(name, args)
    assert(position(), 'The active section changed or was closed')
    local section = assert(doc.find(root_buf, id), 'The original idea changed or was closed')
    if name == 'read_section' then
      return doc.read(section)
    elseif name == 'ask_user' then
      assert(type(args.question) == 'string' and #args.question <= 4000
        and vim.trim(args.question) ~= '', 'Invalid question')
      local options = args.options or {}
      assert(type(options) == 'table' and #options <= 12, 'Invalid question options')
      for _, option in ipairs(options) do
        assert(type(option) == 'string', 'Options must be strings')
      end
      status 'Awaiting answer'
      local question_id
      question_id = questions.ask(id, args.question, options, function(answer)
        answers[question_id] = answer
        status 'Running'
      end, true)
      answers[question_id] = false
      return { question_id = question_id }
    elseif name == 'poll_question' then
      local answer = answers[args.question_id]
      assert(answer ~= nil, 'Unknown question')
      if answer == false then return { pending = true } end
      answers[args.question_id] = nil
      return { answer = answer }
    end

    assert(not ref or name ~= 'rename_section', 'Rename the original heading manually and update its links')
    local label, before, after = doc.edit(root_buf, section, name, args)
    record_diff(label, before, after)
    opts.on_change()
    return { ok = true }
  end

  local function flush()
    if #pending == 0 then return end
    local pos = position()
    assert(pos, 'Response location changed; stopped agent to protect the note')
    local delta = table.concat(pending):gsub('\r\n', '\n')
    pending = {}
    local lines = vim.split(delta, '\n', { plain = true })
    for i = 2, #lines do lines[i] = '> ' .. lines[i] end
    api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], lines)
    expected_tail = #lines == 1 and expected_tail .. lines[1] or lines[#lines]
  end

  local function done(err)
    if closed then return end
    local ok, flush_err = pcall(flush)
    err = stream_error or (not ok and tostring(flush_err)) or err
    closed = true
    state.token = nil
    questions.clear(id)
    local result = table.concat(response)
    local final_status = err and 'Stopped' or (vim.trim(result):match('Result: Pending:[^\n]*$') and 'Pending' or 'Done')
    local latest
    if api.nvim_buf_is_loaded(buf) then
      local written, write_err = pcall(function()
        local _, source, run_row = position()
        assert(run_row, 'Response location changed; could not finalize the log')
        api.nvim_buf_set_lines(buf, run_row, run_row + 1, false, { log.stamp .. final_status })
        if err then
          local tail = api.nvim_buf_get_extmark_by_id(buf, marks, anchor, {})[1]
          if tail then
            api.nvim_buf_set_lines(buf, tail + 1, tail + 1, false, { '> Stopped: ' .. tostring(err):gsub('[\r\n]+', ' ') })
          end
        end
        latest = doc.at(buf, source.head)
      end)
      if not written then err, final_status = err or tostring(write_err), 'Stopped' end
    end
    -- Release anchors even if the note was modified or unloaded mid-turn.
    if api.nvim_buf_is_valid(buf) then
      for _, mark in ipairs { entry, header, anchor } do pcall(api.nvim_buf_del_extmark, buf, marks, mark) end
    end
    local saved, save_err = pcall(review.save_diff, id, log.key, state.diffs())
    if not saved then opts.on_warning(save_err) end
    opts.on_done(err, latest, final_status)
  end

  function state.diffs()
    local result = vim.list_extend({}, changes)
    for _, diff in pairs(tool_diffs) do table.insert(result, diff) end
    return result
  end

  local callbacks = {
    commands = function(commands) opts.on_commands(commands) end,
    text = function(delta)
      if closed or stream_error or type(delta) ~= 'string' or delta == '' then return end
      table.insert(pending, delta)
      table.insert(response, delta)
      status 'Writing'
      if not scheduled then
        scheduled = true
        vim.defer_fn(function()
          scheduled = false
          if closed then return end
          local ok, err = pcall(flush)
          if not ok then
            stream_error, pending = tostring(err), {}
            if state.abort then state.abort() end
          end
        end, 80)
      end
    end,
    status = status,
    permission = function(params, answer)
      status 'Awaiting permission'
      questions.ask(id, (params.toolCall or {}).title or 'Agent permission', params.options, function(choice)
        answer(choice)
        status 'Running'
      end, false)
    end,
    diff = function(key, path, before, after)
      if type(after) == 'string' then
        tool_diffs[key] = review.diff(type(path) == 'string' and path or 'project file',
          type(before) == 'string' and before or '', after)
      end
    end,
    done = done,
  }
  local request = {
    id = id, cwd = meta.cwd, prompt = item.text, context = item.context, resume = opts.resume, command = command,
    mcp_servers = {
      { name = 'agent-notes', command = vim.v.progpath, args = { '-l', bridge, address, state.token }, env = {} },
    },
  }
  function state.run()
    local ok, abort = pcall(acp.run, request, callbacks)
    if not ok then return done(tostring(abort)) end
    if closed then return end
    state.abort = function()
      state.token = nil
      questions.clear(id)
      abort()
    end
    opts.on_change()
  end

  return state
end

return M
