local M = {}

-- The adapter owns Pi's process and protocol; the note module owns the buffer.
function M.run(opts, callbacks)
  local dir = vim.fs.joinpath(vim.fn.stdpath 'state', 'agent-notes', 'pi', opts.id)
  vim.fn.mkdir(dir, 'p')
  local files = vim.fn.globpath(dir, '*.jsonl', false, true)
  assert(#files <= 1, 'Multiple Pi sessions found for this heading: ' .. dir)
  assert(not opts.resume or #files == 1, 'Pi history is missing for this heading: ' .. dir)

  local args = { 'pi', '--mode', 'rpc', '--session-dir', dir }
  if #files == 1 then
    vim.list_extend(args, { '--session', files[1] })
  end

  local job, closing, finished, aborted, message_error, result_error
  local pending, stderr = '', ''

  local function send(event)
    if closing or finished then
      return
    end
    if vim.fn.chansend(job, vim.json.encode(event) .. '\n') == 0 then
      error 'Pi closed its RPC input'
    end
  end

  -- Let Pi flush session history before allowing another turn in this session.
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
    end, 5000)
  end

  local function dialog(event)
    local function reply(fields)
      if closing or finished then
        return
      end
      local ok, err = pcall(send, vim.tbl_extend('force', { type = 'extension_ui_response', id = event.id }, fields))
      if not ok then
        finish(tostring(err))
      end
    end
    if event.method == 'select' then
      vim.ui.select(event.options or {}, { prompt = event.title }, function(choice)
        reply(choice and { value = choice } or { cancelled = true })
      end)
    elseif event.method == 'confirm' then
      vim.ui.select({ 'Yes', 'No' }, { prompt = (event.title or 'Confirm') .. ': ' .. (event.message or '') }, function(choice)
        reply(choice and { confirmed = choice == 'Yes' } or { cancelled = true })
      end)
    elseif event.method == 'input' then
      vim.ui.input({ prompt = (event.title or 'Pi input') .. ': ' }, function(value)
        reply(value ~= nil and { value = value } or { cancelled = true })
      end)
    elseif event.method == 'editor' then
      vim.notify('Agent notes: multiline Pi extension editor is not supported', vim.log.levels.WARN)
      reply { cancelled = true }
    elseif event.method == 'notify' then
      local levels = { error = vim.log.levels.ERROR, warning = vim.log.levels.WARN, info = vim.log.levels.INFO }
      vim.notify(event.message or '', levels[event.notifyType] or vim.log.levels.INFO)
    end
  end

  local function handle(event)
    if closing or finished then
      return
    end
    if event.type == 'response' and event.id == 'prompt' then
      if not event.success then
        finish(event.error or 'Pi rejected the prompt')
      elseif event.data and event.data.disposition == 'handled' then
        finish()
      end
    elseif event.type == 'response' and event.id == 'abort' then
      if event.success then
        finish('Cancelled')
      else
        finish(event.error or 'Pi rejected cancellation')
      end
    elseif event.type == 'response' and event.command == 'parse' and not event.success then
      finish(event.error or 'Invalid RPC request')
    elseif event.type == 'message_update' then
      local delta = event.assistantMessageEvent
      if delta and delta.type == 'text_delta' then
        callbacks.text(delta.delta)
      end
    elseif event.type == 'message_start' and event.message and event.message.role == 'assistant' then
      callbacks.message_start()
    elseif event.type == 'message_end' and event.message and event.message.role == 'assistant' then
      local message = event.message
      if message.stopReason == 'error' or message.stopReason == 'aborted' then
        message_error = message.errorMessage or message.stopReason
      else
        message_error = nil
      end
    elseif event.type == 'tool_execution_start' then
      callbacks.status('Tool: ' .. (event.toolName or 'running'))
    elseif event.type == 'agent_settled' then
      finish((aborted or event.aborted) and 'Cancelled' or message_error)
    elseif event.type == 'extension_ui_request' then
      dialog(event)
    end
  end

  job = vim.fn.jobstart(args, {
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
        local ok, event = pcall(vim.json.decode, (line:gsub('\r
        if ok and type(event) == 'table' then
          local handled, err = pcall(handle, event)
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
      if not closing or (code ~= 0 and not err) then
        err = ('Pi exited (%d): %s'):format(code, vim.trim(stderr))
      end
      callbacks.done(err)
    end,
  })
  assert(job > 0, 'Could not start Pi (is pi on PATH?)')
  local ok, err = pcall(send, { id = 'prompt', type = 'prompt', message = opts.prompt })
  if not ok then
    finish(tostring(err))
  end

  return function()
    if closing or finished or aborted then
      return
    end
    aborted = true
    local sent, abort_err = pcall(send, { id = 'abort', type = 'abort' })
    if not sent then
      finish(tostring(abort_err))
    else
      vim.defer_fn(function()
        if not closing and not finished then
          finish('Cancelled (Pi did not acknowledge abort)')
        end
      end, 5000)
    end
  end
end

return M
, '')))
        if ok and type(event) == 'table' then
          local handled, err = pcall(handle, event)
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
      finish(('Pi exited before completing the turn (%d): %s'):format(code, vim.trim(stderr)))
    end,
  })
  assert(job > 0, 'Could not start Pi (is pi on PATH?)')
  local ok, err = pcall(send, { id = 'prompt', type = 'prompt', message = opts.prompt })
  if not ok then
    finish(tostring(err))
  end

  return function()
    if finished then
      return
    end
    aborted = true
    local sent, abort_err = pcall(send, { id = 'abort', type = 'abort' })
    if not sent then
      finish(tostring(abort_err))
    end
  end
end

return M
