-- Minimal stdio MCP server. Runs in a separate, clean Neovim process.
-- All buffer operations execute in the originating Neovim, not on disk.
local address, token = arg[1], arg[2]
local tools = {
  {
    name = 'read_section',
    description = 'Read the editable Markdown body of the current note heading, including unsaved changes. Returns text and a revision. Prompts and AI replies are excluded.',
    inputSchema = { type = 'object', properties = vim.empty_dict(), additionalProperties = false },
  },
  {
    name = 'replace_section',
    description = 'Replace only the editable body of the current note heading. First call read_section and pass its revision unchanged. Preserve content not requested for editing. Never use normal file tools for edits to this note.',
    inputSchema = {
      type = 'object',
      properties = { revision = { type = 'string' }, text = { type = 'string' } },
      required = { 'revision', 'text' },
      additionalProperties = false,
    },
  },
}

local channel
local function call_tool(params)
  if params.name ~= 'read_section' and params.name ~= 'replace_section' then
    error('Unknown tool: ' .. tostring(params.name))
  end
  if not channel then
    channel = vim.fn.sockconnect('pipe', address, { rpc = true })
    assert(channel > 0, 'Could not connect to the originating Neovim')
  end
  local result = vim.rpcrequest(channel, 'nvim_exec_lua',
    "return require('custom.agent-notes').note_tool(...)",
    { token, params.name, params.arguments or vim.empty_dict() })
  return { content = { { type = 'text', text = vim.json.encode(result) } } }
end

local function dispatch(req)
  local params = req.params or {}
  if req.method == 'initialize' then
    -- The server uses only basic tools, common to these MCP versions.
    local versions = { ['2024-11-05'] = true, ['2025-03-26'] = true, ['2025-06-18'] = true, ['2025-11-25'] = true }
    return {
      protocolVersion = versions[params.protocolVersion] and params.protocolVersion or '2025-11-25',
      capabilities = { tools = vim.empty_dict() },
      serverInfo = { name = 'agent-notes', version = '0.1.0' },
    }
  elseif req.method == 'tools/list' then
    return { tools = tools }
  elseif req.method == 'tools/call' then
    local ok, result = pcall(call_tool, params)
    if ok then
      return result
    end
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
if channel then
  pcall(vim.fn.chanclose, channel)
end
