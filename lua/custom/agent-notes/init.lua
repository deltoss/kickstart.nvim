local M = {}
local api = vim.api
local conversation = require 'custom.agent-notes.conversation'
local ideas = require 'custom.agent-notes.ideas'
local sessions = require 'custom.agent-notes.sessions'
local questions = require 'custom.agent-notes.questions'
local util = require 'custom.agent-notes.util'

local guarded = util.guarded

-- Public entry points used by Lualine and the MCP bridge.
M.statusline = conversation.statusline
M.note_tool = conversation.note_tool

function M.setup()
  local commands = {
    { 'Send', 'aa', conversation.send, 'Send pending prompts' },
    { 'Reply', 'ar', conversation.reply, 'Reply at cursor' },
    { 'Abort', 'ax', conversation.abort, 'Cancel agent' },
    { 'Question', 'aq', questions.answer, 'Answer agent question' },
    { 'Changes', 'ad', conversation.changes, 'Review agent changes' },
    { 'History', 'ah', function() ideas.history(false) end, 'Browse ideas' },
    { 'Pending', 'ap', function() ideas.history(true) end, 'Browse pending ideas' },
    { 'New', 'an', function() ideas.new_section(conversation.refresh) end, 'New idea' },
    { 'Continue', 'ac', ideas.continue_idea, 'Continue an earlier idea' },
  }
  for _, cmd in ipairs(commands) do
    api.nvim_create_user_command('AgentNote' .. cmd[1], guarded(cmd[3]), { desc = cmd[4] })
  end
  api.nvim_create_user_command('AgentNoteDirectory', guarded(function() sessions.directory(conversation.refresh) end), { desc = 'Select an idea working directory' })
  api.nvim_create_user_command('AgentNoteImport', guarded(function(args)
    sessions.import_session(args.args ~= '' and args.args or nil, conversation.refresh)
  end), { nargs = '?', desc = 'Import an existing ACP session' })
  local question_key = (vim.g.maplocalleader or '\\') .. 'aq'
  if vim.fn.maparg(question_key, 'n') == '' then
    vim.keymap.set('n', '<localleader>aq', questions.answer, { desc = 'Answer pending agent question' })
  end
  local group = api.nvim_create_augroup('AgentNotes', { clear = true })
  api.nvim_create_autocmd('FileType', {
    group = group, pattern = 'markdown',
    callback = function(event)
      for _, cmd in ipairs(commands) do
        local key = '<localleader>' .. cmd[2]
        local existing = api.nvim_buf_call(event.buf, function()
          return vim.fn.maparg((vim.g.maplocalleader or '\\') .. cmd[2], 'n')
        end)
        if existing == '' then
          vim.keymap.set('n', key, guarded(cmd[3]), { buffer = event.buf, desc = cmd[4] })
        end
      end
    end,
  })
  conversation.setup(group)
end

return M
