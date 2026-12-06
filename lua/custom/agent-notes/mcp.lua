-- Standard stdio MCP server, independent of the chosen ACP agent.
-- Only the originating Neovim can authorize a live turn.
local address, token = arg[1], arg[2]
local function tool(name, description, properties, required)
  return {
    name = name, description = description,
    inputSchema = { type = 'object', properties = properties or vim.empty_dict(),
      required = required or {}, additionalProperties = false },
  }
end
local str = { type = 'string' }
local tools = {
  tool('read_section', 'Read the live editable body, heading and revision. Optionally include the conversation log.', {
    include_log = { type = 'boolean' },
  }),
  tool('read_note', 'Read the current note, including unsaved content. Read-only. Use only when context outside the current section is needed.'),
  tool('replace_section', 'Replace the editable section body, preserving pending prompts. Read it first and pass the returned revision.', {
    revision = str, text = str,
  }, { 'revision', 'text' }),
  tool('edit_section', 'Replace an exact, unique substring in the editable section body. Read it first. Never use ordinary file tools to edit the live note.', {
    revision = str, old_text = str, new_text = str,
  }, { 'revision', 'old_text', 'new_text' }),
  tool('append_section', 'Add text to the live section. H3 reports are inserted before older reports. Read the section first.', {
    revision = str, text = str,
  }, { 'revision', 'text' }),
  tool('rename_section', 'Rename the active H2 only when the user asks or it is a New idea placeholder. Read it first.', {
    revision = str, title = str,
  }, { 'revision', 'title' }),
  tool('ask_user', 'Ask the user a clarifying question and wait for their answer in Neovim. Options are optional; free-text answers are supported.', {
    question = str, options = { type = 'array', items = str },
  }, { 'question' }),
}
local allowed = {}
for _, definition in ipairs(tools) do allowed[definition.name] = true end

local channel
local function rpc(name, params)
  if not channel then
    channel = vim.fn.sockconnect('pipe', address, { rpc = true })
    assert(channel > 0, 'Could not connect to the originating Neovim')
  end
  return vim.rpcrequest(channel, 'nvim_exec_lua',
    "return require('custom.agent-notes').note_tool(...)",
    { token, name, params or vim.empty_dict() })
end

local function call_tool(params)
  assert(allowed[params.name], 'Unknown tool: ' .. tostring(params.name))
  local result = rpc(params.name, params.arguments)
  if params.name == 'ask_user' then
    -- This runs in a separate process, not Neovim's UI thread.
    local id = result.question_id
    repeat
      vim.uv.sleep(200)
      result = rpc('poll_question', { question_id = id })
    until not result.pending
  end
  return { content = { { type = 'text', text = vim.json.encode(result) } } }
end

local function dispatch(req)
  local params = req.params or {}
  if req.method == 'initialize' then
    local versions = { ['2024-11-05'] = true, ['2025-03-26'] = true, ['2025-06-18'] = true, ['2025-11-25'] = true }
    return {
      protocolVersion = versions[params.protocolVersion] and params.protocolVersion or '2025-11-25',
      capabilities = { tools = vim.empty_dict() },
      serverInfo = { name = 'agent-notes', version = '0.2.0' },
    }
  elseif req.method == 'tools/list' then
    return { tools = tools }
  elseif req.method == 'tools/call' then
    local ok, result = pcall(call_tool, params)
    if ok then return result end
    return { isError = true, content = { { type = 'text', text = tostring(result) } } }
  elseif req.method == 'ping' then
    return vim.empty_dict()
  end
end

for line in io.lines() do
  local ok, req = pcall(vim.json.decode, line)
  local response
  if not ok or type(req) ~= 'table' then
    response = { jsonrpc = '2.0', id = vim.NIL, error = { code = -32700, message = 'Parse error' } }
  elseif req.id ~= nil then
    local success, result = pcall(dispatch, req)
    response = { jsonrpc = '2.0', id = req.id }
    if success and result ~= nil then
      response.result = result
    else
      response.error = { code = success and -32601 or -32603, message = success and 'Method not found' or tostring(result) }
    end
  end
  if response then
    io.stdout:write(vim.json.encode(response), '\n')
    io.stdout:flush()
  end
end
if channel then pcall(vim.fn.chanclose, channel) end
