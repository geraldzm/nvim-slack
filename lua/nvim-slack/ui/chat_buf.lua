-- One buffer per channel and per thread. The name is a path under the
-- working directory, so a cwd-relative lookup finds the same buffer again.
local M = {}

local PREFIX = 'slack-chats/'

local SNAP_KEYS = {
  'messages',
  'message_timestamps',
  'message_records',
  'thread_messages',
  'thread_parent',
  'thread_ts',
  'is_thread_reply',
  'selected_message',
  'message_cursor',
  'view_mode',
  'thread_origin',
  'current_channel',
  'focus_ts',
  'follow_bottom',
  'buffer_view',
  'buffer_channel_id',
  'buffer_thread_key',
  'loaded_channel_id',
  'loaded_thread_key',
  'mark_thread_on_load',
  'edit_lock',
  'good_lines',
  'good_marks',
}

local by_buf = {}
local by_name = {}

local function sanitize(part)
  local text = tostring(part or '')
  text = text:gsub('[^%w._%-]', '_')
  if text == '' then
    return '_'
  end
  return text
end

function M.team()
  local info = require('nvim-slack.api').get_user_info()
  local id = info and info.team_id
  if type(id) ~= 'string' or id == '' then
    return 'workspace'
  end
  return sanitize(id)
end

function M.channel_name(channel_id)
  return PREFIX .. M.team() .. '/' .. sanitize(channel_id)
end

function M.thread_name(channel_id, thread_ts)
  return M.channel_name(channel_id) .. '/' .. sanitize(thread_ts)
end

function M.relative_name(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == '' then
    return nil
  end
  return vim.fn.fnamemodify(name, ':.')
end

function M.is_chat_name(name)
  return type(name) == 'string' and name:find(PREFIX, 1, true) ~= nil
end

-- file is the name BufReadCmd saw, relative or absolute.
function M.parse(file)
  if type(file) ~= 'string' or file == '' then
    return nil
  end
  local rel = file:gsub('\\', '/')
  local at = rel:find(PREFIX, 1, true)
  if not at then
    return nil
  end
  rel = rel:sub(at)
  local team, channel, thread = rel:match('^slack%-chats/([^/]+)/([^/]+)/(.+)$')
  if team then
    return {
      kind = 'thread',
      team = team,
      channel_id = channel,
      thread_ts = thread,
      rel = PREFIX .. team .. '/' .. channel .. '/' .. thread,
    }
  end
  team, channel = rel:match('^slack%-chats/([^/]+)/([^/]+)$')
  if not team then
    return nil
  end
  return {
    kind = 'channel',
    team = team,
    channel_id = channel,
    rel = PREFIX .. team .. '/' .. channel,
  }
end

function M.find(rel)
  if type(rel) ~= 'string' or rel == '' then
    return -1
  end
  return vim.fn.bufnr('^' .. rel .. '$')
end

-- Create the buffer when this name is not already open. setup runs once.
function M.ensure(rel, setup)
  local nr = M.find(rel)
  if nr ~= -1 and vim.api.nvim_buf_is_valid(nr) then
    if not vim.api.nvim_buf_is_loaded(nr) then
      pcall(vim.fn.bufload, nr)
    end
    if setup and not vim.b[nr].slack_ready then
      setup(nr)
    end
    return nr
  end
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, rel)
  if setup then
    setup(buf)
  end
  return buf
end

function M.capture(state)
  local snap = {}
  for _, key in ipairs(SNAP_KEYS) do
    snap[key] = state[key]
  end
  -- The edit guard is a table the next chat replaces. Keep this chat's copy.
  for _, key in ipairs({ 'edit_lock', 'good_lines', 'good_marks' }) do
    if type(snap[key]) == 'table' then
      snap[key] = vim.deepcopy(snap[key])
    end
  end
  return snap
end

function M.apply(state, snap)
  if not snap then
    return
  end
  for _, key in ipairs(SNAP_KEYS) do
    state[key] = snap[key]
  end
end

function M.remember(state, buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local snap = M.capture(state)
  by_buf[buf] = snap
  local rel = M.relative_name(buf)
  if M.is_chat_name(rel) then
    by_name[rel] = snap
  end
end

function M.recall(buf)
  if not buf then
    return nil
  end
  if by_buf[buf] then
    return by_buf[buf]
  end
  local rel = M.relative_name(buf)
  if rel and by_name[rel] then
    by_buf[buf] = by_name[rel]
    return by_name[rel]
  end
  local info = M.parse(vim.api.nvim_buf_get_name(buf))
  if info and by_name[info.rel] then
    by_buf[buf] = by_name[info.rel]
    return by_name[info.rel]
  end
  return nil
end

function M.forget_all()
  by_buf = {}
  by_name = {}
end

return M
