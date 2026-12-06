local M = {}

-- ACP v1 over newline-delimited JSON-RPC. No Pi-specific SDK or tool API.
function M.run(opts, callbacks)
  local dir = vim.fs.joinpath(vim.fn.stdpath 'state', 'agent-notes', 'acp')
  vim.fn.mkdir(dir, 'p')
  local path = vim.fs.joinpath(dir, opts.id .. '.session')
  local session = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path)[1] or nil
  assert(not opts.resume or session, 'ACP history is missing for this heading')

  local job, closing, finished, aborting, result_error
  local pending, stderr, requests, permissions = '', '', {}, {}
  local next_id, prompting, last_message = 0, false, nil
  local capabilities = {}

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
    local blocks = { { type = 'text', text = instruction .. '\n\n' .. opts.prompt } }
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

  local function initialize(result)
    assert(result.protocolVersion == 1, 'Agent does not support ACP v1')
    capabilities = result.agentCapabilities or {}
    local session_caps = capabilities.sessionCapabilities or {}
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
    if session then
      return load()
    end
    request('session/new', params, function(created)
      session = created.sessionId
      persist()
    end, 60000)
  end

  local function handle(message)
    if closing or finished then
      return
    end
    if message.method == 'session/update' then
      local params = message.params or {}
      if not prompting or params.sessionId ~= session then
        return
      end
      local update = params.update or {}
      if update.sessionUpdate == 'agent_message_chunk' then
        local content = update.content or {}
        if content.type == 'text' then
          if not last_message or (update.messageId and update.messageId ~= last_message) then
            callbacks.message_start()
            last_message = update.messageId or true
          end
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
      if aborting or params.sessionId ~= session then
        answer_permission(message.id)
        return
      end
      callbacks.status 'Awaiting permission'
      local function answered(choice)
        local ok, err = pcall(answer_permission, message.id, choice)
        if not ok then finish(tostring(err)) end
      end
      if callbacks.permission then
        callbacks.permission(params, answered)
      else
        vim.ui.select(params.options or {}, {
          prompt = (params.toolCall or {}).title or 'Agent permission',
          format_item = function(item) return item.name end,
        }, answered)
      end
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

  job = vim.fn.jobstart(opts.command, {
    cwd = opts.cwd,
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
