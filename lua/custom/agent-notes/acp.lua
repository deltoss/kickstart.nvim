local M = {}

function M.command()
  return vim.g.agent_notes_acp_command or { 'pi-acp' }
end

local function session_dir()
  return vim.fs.joinpath(vim.fn.stdpath 'state', 'agent-notes', 'acp')
end

function M.has_session(id)
  local path = vim.fs.joinpath(session_dir(), id .. '.session')
  return vim.fn.filereadable(path) == 1 and (vim.fn.readfile(path, '', 1)[1] or '') ~= ''
end

function M.attach(session)
  assert(type(session) == 'string' and session ~= '' and not session:find('[\r\n%z]'), 'Invalid ACP session ID')
  local dir = session_dir()
  vim.fn.mkdir(dir, 'p', 448)
  for name, kind in vim.fs.dir(dir) do
    if kind == 'file' and vim.endswith(name, '.session') then
      local ok, lines = pcall(vim.fn.readfile, vim.fs.joinpath(dir, name), '', 1)
      assert(not ok or lines[1] ~= session, 'Session already belongs to an idea; use AgentNoteContinue')
    end
  end
  local id = vim.fn.sha256('import:' .. session)
  local path = vim.fs.joinpath(dir, id .. '.session')
  assert(vim.fn.writefile({ session }, path) == 0, 'Could not save ACP session ID')
  return id
end

function M.prompt_text(prompt, instruction, context)
  local suffix = context and ('\n\nFollow up on this earlier exchange:\n' .. context) or ''
  -- Pi must see /skill:name at the very start of the message.
  if prompt:match('^/skill:[^%s]+') then
    local name, args = prompt:match('^(/skill:[^%s]+)%s*(.*)$')
    return name .. ' ' .. args .. '\n\n' .. instruction .. suffix
  end
  -- Other ACP slash commands may require exact arguments (for example /name).
  if prompt:match('^/[^%s]+') then return prompt end
  return instruction .. suffix .. '\n\n' .. prompt
end

-- ACP v1 over newline-delimited JSON-RPC. No Pi-specific SDK or tool API.
function M.run(opts, callbacks)
  local path = opts.id and vim.fs.joinpath(session_dir(), opts.id .. '.session')
  if path then vim.fn.mkdir(session_dir(), 'p', 448) end
  local session = path and vim.fn.filereadable(path) == 1 and vim.fn.readfile(path)[1] or nil
  assert(not opts.resume or type(session) == 'string' and session ~= '', 'ACP history is missing for this heading')

  local job, closing, finished, aborting, result_error
  local pending, stderr, requests, permissions = '', '', {}, {}
  local next_id, prompting = 0, false
  local discovery_cleanup, early_commands

  local function send(message)
    if not closing and not finished then
      message.jsonrpc = '2.0'
      assert(vim.fn.chansend(job, vim.json.encode(message) .. '\n') > 0, 'ACP input closed')
    end
  end

  local function finish(err)
    if closing or finished then
      return
    end
    closing, result_error = true, err
    pcall(vim.fn.chanclose, job, 'stdin')
    vim.defer_fn(function()
      if not finished then
        pcall(vim.fn.jobstop, job)
      end
    end, 3000)
  end

  local function request(method, params, callback, timeout)
    next_id = next_id + 1
    local id = next_id
    requests[id] = callback
    send { id = id, method = method, params = params }
    if timeout then
      vim.defer_fn(function()
        if requests[id] and not closing and not finished then
          finish(method .. ' timed out')
        end
      end, timeout)
    end
  end

  local function answer_permission(id, option)
    if not permissions[id] then
      return
    end
    permissions[id] = nil
    local outcome = option and { outcome = 'selected', optionId = option.optionId } or { outcome = 'cancelled' }
    send { id = id, result = { outcome = outcome } }
  end

  local function prompt()
    prompting = true
    local instruction = table.concat({
      'You are working in a live Markdown section in Neovim.',
      'Use the agent-notes MCP tools to read and edit this section, not filesystem tools.',
      'Use edit_section for a targeted change, replace_section for a rewrite, and rename_section when asked or for a New idea heading.',
      'Edit when requested; otherwise answer normally. Preserve pending prompts and other sections.',
      'Use ask_user for clarification. End with "Result: Pending: ..." only if further action is needed.',
    }, ' ')
    local blocks = { { type = 'text', text = M.prompt_text(opts.prompt, instruction, opts.context) } }
    request('session/prompt', { sessionId = session, prompt = blocks }, function(result)
      prompting = false
      if aborting or result.stopReason == 'cancelled' then
        finish 'Cancelled'
      elseif result.stopReason ~= 'end_turn' then
        finish('Agent stopped: ' .. tostring(result.stopReason))
      else
        finish()
      end
    end)
  end

  local function list_sessions(session_caps)
    assert(session_caps.list, 'This ACP agent does not support listing sessions')
    local items, seen = {}, {}
    local function list(cursor)
      local params = cursor and { cursor = cursor } or vim.empty_dict()
      request('session/list', params, function(result)
        for _, item in ipairs(result.sessions or {}) do
          if type(item.sessionId) == 'string' and type(item.cwd) == 'string' then
            if not opts.session_id or item.sessionId == opts.session_id then
              table.insert(items, item)
            end
          end
        end
        local next_cursor = result.nextCursor
        if #items > 0 and opts.session_id then
          callbacks.sessions(items)
          finish()
        elseif type(next_cursor) == 'string' and next_cursor ~= '' then
          assert(not seen[next_cursor], 'Repeated ACP session list cursor')
          seen[next_cursor] = true
          list(next_cursor)
        else
          callbacks.sessions(items)
          finish()
        end
      end, 60000)
    end
    list()
  end

  local function discover_commands(session_caps)
    -- Only close/delete the brand-new discovery session, never an existing idea.
    local function delete()
      if session_caps.delete then
        request('session/delete', { sessionId = session }, function() finish() end, 5000)
      else
        finish()
      end
    end
    discovery_cleanup = function()
      if session_caps.close then
        request('session/close', { sessionId = session }, delete, 5000)
      else
        -- Without close, exit the process rather than deleting a live session.
        finish()
      end
    end
    request('session/new', { cwd = opts.cwd, mcpServers = {} }, function(created)
      session = created.sessionId
      assert(type(session) == 'string' and session ~= '', 'ACP did not return a session ID')
      if early_commands and early_commands.sessionId == session then
        callbacks.commands(early_commands.commands)
        local cleanup = discovery_cleanup
        discovery_cleanup = nil
        cleanup()
        return
      end
      vim.defer_fn(function()
        if closing or finished or not discovery_cleanup then return end
        local cleanup = discovery_cleanup
        discovery_cleanup = nil
        cleanup()
      end, 5000)
    end, 60000)
  end

  local function open_session(capabilities, session_caps)
    local params = { cwd = opts.cwd, mcpServers = opts.mcp_servers }

    local function persist()
      assert(type(session) == 'string' and session ~= '', 'ACP did not return a session ID')
      assert(vim.fn.writefile({ session }, path) == 0, 'Could not save ACP session ID')
      prompt()
    end
    local function load()
      params.sessionId = session
      if session_caps.resume then
        request('session/resume', params, persist, 60000)
      else
        assert(capabilities.loadSession, 'This ACP agent cannot reload sessions')
        request('session/load', params, persist, 60000)
      end
    end
    if session and session ~= '' then
      return load()
    end
    request('session/new', params, function(created)
      session = created.sessionId
      persist()
    end, 60000)
  end

  local function initialize(result)
    assert(result.protocolVersion == 1, 'Agent does not support ACP v1')
    local capabilities = result.agentCapabilities or {}
    local session_caps = capabilities.sessionCapabilities or {}
    if opts.list then return list_sessions(session_caps) end
    if opts.discover then return discover_commands(session_caps) end
    open_session(capabilities, session_caps)
  end

  local function handle(message)
    if closing or finished then
      return
    end
    if message.method == 'session/update' then
      local params = message.params or {}
      local update = params.update or {}
      if update.sessionUpdate == 'available_commands_update' then
        if opts.discover and not session then
          early_commands = { sessionId = params.sessionId, commands = update.availableCommands or {} }
        elseif params.sessionId == session then
          if callbacks.commands then callbacks.commands(update.availableCommands or {}) end
          if opts.discover and discovery_cleanup then
            local cleanup = discovery_cleanup
            discovery_cleanup = nil
            cleanup()
          end
        end
        return
      end
      if params.sessionId ~= session then return end
      if not prompting then return end
      if update.sessionUpdate == 'agent_message_chunk' then
        local content = update.content or {}
        if content.type ~= 'text' or type(content.text) ~= 'string' then return end
        -- Tagged pi-acp notifications can arrive mid-reply.
        local notice = vim.tbl_get(update, '_meta', 'piAcp', 'notify')
        if type(notice) == 'table' then
          local level = notice.level == 'warning' and 'WARN' or notice.level == 'error' and 'ERROR' or 'INFO'
          vim.notify(content.text, vim.log.levels[level])
        else
          callbacks.text(content.text)
        end
      elseif update.sessionUpdate == 'tool_call' or update.sessionUpdate == 'tool_call_update' then
        if update.title and update.status ~= 'completed' and update.status ~= 'failed' then
          callbacks.status(update.title)
        end
        for i, content in ipairs(type(update.content) == 'table' and update.content or {}) do
          if content.type == 'diff' and callbacks.diff and update.status ~= 'failed' then
            callbacks.diff(tostring(update.toolCallId) .. ':' .. i, content.path, content.oldText, content.newText)
          end
        end
      end
    elseif message.method == 'session/request_permission' and message.id ~= nil then
      local params = message.params or {}
      permissions[message.id] = true
      if opts.discover or opts.list or not prompting or aborting or params.sessionId ~= session then
        answer_permission(message.id)
        return
      end
      callbacks.status 'Awaiting permission'
      local function answered(choice)
        local ok, err = pcall(answer_permission, message.id, choice)
        if not ok then finish(tostring(err)) end
      end
      callbacks.permission(params, answered)
    elseif message.method and message.id ~= nil then
      send { id = message.id, error = { code = -32601, message = 'Unsupported client method: ' .. message.method } }
    elseif message.id ~= nil then
      local callback = requests[message.id]
      requests[message.id] = nil
      if callback then
        if message.error then
          finish(message.error.message or 'ACP request failed')
        else
          callback(message.result or {})
        end
      end
    end
  end

  -- pi-acp inherits this environment but ignores ACP MCP descriptors.
  -- A small Pi extension registers the same server for this session.
  local env = { AGENT_NOTES_MCP = opts.mcp_servers and vim.json.encode(opts.mcp_servers[1]) or '' }
  if opts.command[1] == 'pi-acp' and vim.fn.has 'win32' == 1 and vim.env.PI_ACP_PI_COMMAND == nil then
    -- pi-acp launches .cmd files through cmd.exe, which splits unquoted session paths.
    -- Search absolute PATH entries only, not Neovim's current directory.
    for dir in vim.gsplit(vim.env.PATH or '', ';', { plain = true, trimempty = true }) do
      dir = dir:gsub('^"(.*)"$', '%1')
      if dir:match '^%a:[/\\]' or dir:match '^[/\\][/\\]' then
        local pi = vim.fs.joinpath(dir, 'pi.exe')
        if vim.fn.executable(pi) == 1 then
          env.PI_ACP_PI_COMMAND = pi
          break
        end
      end
    end
  end

  job = vim.fn.jobstart(opts.command, {
    cwd = opts.cwd,
    env = env,
    on_stdout = function(_, data)
      pending = pending .. table.concat(data, '\n')
      while true do
        local newline = pending:find('\n', 1, true)
        if not newline then
          break
        end
        local line = pending:sub(1, newline - 1)
        pending = pending:sub(newline + 1)
        if vim.trim(line) ~= '' then
          local ok, message = pcall(vim.json.decode, line)
          if not ok or type(message) ~= 'table' then
            finish 'Invalid ACP JSON response'
            return
          end
          local handled, err = pcall(handle, message)
          if not handled then
            finish(tostring(err))
          end
        end
      end
    end,
    on_stderr = function(_, data)
      stderr = (stderr .. table.concat(data, '\n')):sub(-4000)
    end,
    on_exit = function(_, code)
      finished = true
      local err = result_error
      if not closing then
        err = ('ACP exited unexpectedly (%d): %s'):format(code, vim.trim(stderr))
      end
      callbacks.done(err)
    end,
  })
  assert(job > 0, 'Could not start ACP agent: ' .. opts.command[1])

  local ok, err = pcall(request, 'initialize', {
    protocolVersion = 1,
    clientCapabilities = vim.empty_dict(),
    clientInfo = { name = 'agent-notes', version = '0.1.0' },
  }, initialize, 30000)
  if not ok then
    finish(tostring(err))
  end

  return function()
    if closing or finished or aborting then
      return
    end
    aborting = true
    if not prompting then
      finish 'Cancelled'
      return
    end
    local sent, cancel_err = pcall(function()
      for id in pairs(permissions) do
        answer_permission(id)
      end
      send { method = 'session/cancel', params = { sessionId = session } }
    end)
    if not sent then
      finish(tostring(cancel_err))
    else
      vim.defer_fn(function()
        if not closing and not finished then
          finish 'Cancelled (agent did not acknowledge cancellation)'
        end
      end, 5000)
    end
  end
end

return M
