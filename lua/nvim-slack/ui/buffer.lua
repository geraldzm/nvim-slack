---@diagnostic disable-next-line: unused-local
local types = require('nvim-slack.types')

local M = {}

---@class SlackUIState
---@field buf number?
---@field win number?
---@field channels_buf number?
---@field channels_win number?
---@field messages_buf number?
---@field messages_win number?
---@field input_buf number?
---@field input_win number?
---@field channels SlackChannel[]
---@field current_channel SlackChannel?
---@field messages SlackMessage[]
---@field message_timestamps table<number, SlackSelectedMessage>
---@field thread_messages SlackMessage[]
---@field thread_parent SlackSelectedMessage?
---@field channel_cursor number
---@field message_cursor number
---@field selected_message SlackSelectedMessage?
---@field mode string
---@field view_mode string
---@field poll_timer any
---@field last_message_count number
---@field thread_ts string?
---@field is_thread_reply boolean?
---@field fresh_history table<string, string|false>
---@field fresh_thread table<string, string|false>

---@type SlackUIState
local state = {
  buf = nil,
  win = nil,
  channels_buf = nil,
  channels_win = nil,
  messages_buf = nil,
  messages_win = nil,
  input_buf = nil,
  input_win = nil,

  -- Data
  channels = {},
  current_channel = nil,
  messages = {},
  message_timestamps = {}, -- Store timestamps for each message line
  thread_messages = {},
  thread_parent = nil,

  -- UI state
  channel_cursor = 1,
  message_cursor = 1,
  selected_message = nil,
  mode = 'normal',       -- normal, insert, thread
  view_mode = 'channel', -- channel or thread

  -- Polling state
  poll_timer = nil,
  last_message_count = 0,

  -- Newest message ts already loaded, keyed by channel or channel:thread.
  -- false means the view was loaded and had no messages.
  fresh_history = {},
  fresh_thread = {},

  -- What the message buffer is actually showing. A refetch is skipped only
  -- when this matches the channel or thread being refreshed.
  buffer_view = nil,
  buffer_channel_id = nil,
  buffer_thread_key = nil,

  -- nil means the sidebar is not filtering. An empty string shows every channel.
  filter_query = nil,
  filter_cursor = 1,
  filter_matches = nil,
  filter_win = nil,
  filter_buf = nil,

  -- Stay on the newest line until the reader moves up.
  follow_bottom = true,
  rendering = false,
}

local function newest_ts(messages)
  if not messages or #messages == 0 then
    return false
  end
  return messages[#messages].ts or false
end

-- Fixed buffer names collide when :Slack is opened again. Drop the previous
-- buffer so the new window can claim the name.
local function claim_buffer_name(buf, name)
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    if other ~= buf and vim.api.nvim_buf_is_valid(other) then
      local existing = vim.api.nvim_buf_get_name(other)
      if existing == name or existing:sub(-#name) == name then
        pcall(vim.api.nvim_buf_delete, other, { force = true })
      end
    end
  end
  vim.api.nvim_buf_set_name(buf, name)
end

-- Forward declaration
local start_polling

-- Create the main Slack layout
function M.open()
  -- Close existing windows if any
  M.close()

  -- Create main container
  vim.cmd('tabnew')
  state.win = vim.api.nvim_get_current_win()
  state.buf = vim.api.nvim_get_current_buf()

  -- Set buffer name
  claim_buffer_name(state.buf, '[Slack]')

  -- Calculate dimensions. equalalways would grow the one-line composer to
  -- half the tab, and it would grow again whenever the terminal is resized.
  local width = vim.o.columns
  local channel_width = math.min(30, math.floor(width * 0.25))
  local saved_equalalways = vim.o.equalalways
  vim.o.equalalways = false

  -- Create channel list window (left)
  vim.cmd('topleft ' .. channel_width .. 'vnew')
  state.channels_win = vim.api.nvim_get_current_win()
  state.channels_buf = vim.api.nvim_get_current_buf()
  M.setup_channel_buffer()

  -- Create message window (right top)
  vim.cmd('wincmd l')
  state.messages_win = vim.api.nvim_get_current_win()
  state.messages_buf = vim.api.nvim_get_current_buf()
  M.setup_message_buffer()

  -- Create input window (right bottom). One row for the placeholder.
  vim.cmd('rightbelow 1new')
  state.input_win = vim.api.nvim_get_current_win()
  state.input_buf = vim.api.nvim_get_current_buf()
  M.setup_input_buffer()
  M.keep_layout()
  vim.o.equalalways = saved_equalalways

  -- Go back to channels window
  vim.api.nvim_set_current_win(state.channels_win)

  -- Names first, then the channel list, so the first paint is not user ids.
  local users = require('nvim-slack.api.users')
  users.populate_cache(function()
    M.refresh_channels()
  end)

  -- Set up autocommands
  M.setup_autocmds()

  -- Start polling for updates
  start_polling()

  -- The new message buffer is empty. Paint the channel or thread that was
  -- open, using the loaded messages when they are already known.
  if state.view_mode == 'thread' and state.thread_parent and state.current_channel then
    M.refresh_thread()
  elseif state.current_channel then
    M.refresh_messages()
  end
end

-- Setup channel list buffer
function M.setup_channel_buffer()
  local buf = state.channels_buf

  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = buf })
  vim.api.nvim_set_option_value('modifiable', false, { buf = buf })
  vim.api.nvim_set_option_value('filetype', 'slack-channels', { buf = buf })

  if buf then
    claim_buffer_name(buf, '[Slack Channels]')
  end

  -- Window options
  if state.channels_win and vim.api.nvim_win_is_valid(state.channels_win) then
    vim.api.nvim_set_option_value('number', false, { win = state.channels_win })
    vim.api.nvim_set_option_value('relativenumber', false, { win = state.channels_win })
    vim.api.nvim_set_option_value('signcolumn', 'no', { win = state.channels_win })
    vim.api.nvim_set_option_value('wrap', false, { win = state.channels_win })
  end

  -- Keymaps
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', '<CR>', function()
    if state.filter_query ~= nil then
      M.accept_channel_filter()
    else
      M.open_channel()
    end
  end, opts)
  vim.keymap.set('n', 'l', function()
    if state.filter_query ~= nil then
      M.accept_channel_filter()
    else
      M.open_channel()
    end
  end, opts)
  vim.keymap.set('n', 'j', function()
    if state.filter_query ~= nil then
      M.move_filter(vim.v.count1)
    else
      M.move_channel_cursor(vim.v.count1)
    end
  end, opts)
  vim.keymap.set('n', 'k', function()
    if state.filter_query ~= nil then
      M.move_filter(-vim.v.count1)
    else
      M.move_channel_cursor(-vim.v.count1)
    end
  end, opts)
  vim.keymap.set('n', '/', function() M.open_channel_finder() end, opts)
  vim.keymap.set('n', 'r', function() M.refresh_channels() end, opts)
  vim.keymap.set('n', 'q', function() M.close() end, opts)
  vim.keymap.set('n', 'i', function() M.focus_input() end, opts)
  vim.keymap.set('n', 'I', function() M.focus_input() end, opts)
end

-- Setup message buffer
function M.setup_message_buffer()
  local buf = state.messages_buf

  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = buf })
  vim.api.nvim_set_option_value('modifiable', false, { buf = buf })
  vim.api.nvim_set_option_value('filetype', 'slack-messages', { buf = buf })

  if buf then
    claim_buffer_name(buf, '[Slack Messages]')
  end

  -- Window options
  if state.messages_win and vim.api.nvim_win_is_valid(state.messages_win) then
    vim.api.nvim_set_option_value('number', false, { win = state.messages_win })
    vim.api.nvim_set_option_value('relativenumber', false, { win = state.messages_win })
    vim.api.nvim_set_option_value('signcolumn', 'no', { win = state.messages_win })
    vim.api.nvim_set_option_value('wrap', true, { win = state.messages_win })
    vim.api.nvim_set_option_value('linebreak', true, { win = state.messages_win })
    -- The global scrolloff keeps the cursor centered. In this short pane that
    -- scrolls the whole chat on every j or k.
    vim.api.nvim_set_option_value('scrolloff', 0, { win = state.messages_win })
    pcall(vim.api.nvim_set_option_value, 'smoothscroll', true, { win = state.messages_win })
    vim.api.nvim_set_option_value('winbar', '%#SlackLocation# Slack', { win = state.messages_win })
  end

  vim.api.nvim_create_autocmd('CursorMoved', {
    buffer = buf,
    callback = function()
      M.sync_selected_message()
    end,
  })

  -- Keymaps
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', 'h', function()
    if state.channels_win and vim.api.nvim_win_is_valid(state.channels_win) then
      vim.api.nvim_set_current_win(state.channels_win)
    end
  end, opts)
  -- Screen lines, not the next message. Rebuilding the buffer here is what
  -- made the viewport jump.
  vim.keymap.set('n', 'j', function() M.move_message_cursor(vim.v.count1) end, opts)
  vim.keymap.set('n', 'k', function() M.move_message_cursor(-vim.v.count1) end, opts)
  vim.keymap.set('n', 'G', function()
    state.follow_bottom = true
    M.scroll_messages_bottom()
    M.sync_selected_message()
  end, opts)
  vim.keymap.set('n', 'r', function()
    if state.view_mode == 'thread' then
      M.refresh_thread({ force = true })
    else
      M.refresh_messages({ force = true })
    end
  end, opts)
  vim.keymap.set('n', 'q', function() M.close() end, opts)
  vim.keymap.set('n', 'i', function() M.focus_input() end, opts)
  vim.keymap.set('n', 'I', function() M.focus_input() end, opts)
  vim.keymap.set('n', 't', function() M.reply_to_thread() end, opts)
  vim.keymap.set('n', 'e', function() M.add_reaction() end, opts)
  vim.keymap.set('n', '<CR>', function() M.open_thread() end, opts)
  vim.keymap.set('n', 'b', function() M.go_back() end, opts)
end

-- Setup input buffer
function M.setup_input_buffer()
  local buf = state.input_buf

  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = buf })
  vim.api.nvim_set_option_value('modifiable', true, { buf = buf })
  vim.api.nvim_set_option_value('filetype', 'slack-input', { buf = buf })

  if buf then
    claim_buffer_name(buf, '[Slack Input]')
  end

  -- Window options
  if state.input_win and vim.api.nvim_win_is_valid(state.input_win) then
    vim.api.nvim_set_option_value('number', false, { win = state.input_win })
    vim.api.nvim_set_option_value('relativenumber', false, { win = state.input_win })
    vim.api.nvim_set_option_value('signcolumn', 'no', { win = state.input_win })
    vim.api.nvim_set_option_value('wrap', false, { win = state.input_win })
    vim.api.nvim_set_option_value('winfixheight', true, { win = state.input_win })
  end

  -- Initial prompt
  if buf then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Type your message...' })
  end

  -- Keymaps
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', '<Esc>', function()
    if state.messages_win and vim.api.nvim_win_is_valid(state.messages_win) then
      vim.api.nvim_set_current_win(state.messages_win)
    end
  end, opts)
  vim.keymap.set('i', '<C-Enter>', function() M.send_message() end, opts)
  vim.keymap.set('n', '<CR>', function() M.send_message() end, opts)
end

-- Refresh channel list
function M.refresh_channels()
  local conversations = require('nvim-slack.api.conversations')

  -- Silent loading

  conversations.list(function(channels, error)
    if error then
      vim.notify('Failed to load channels: ' .. error, vim.log.levels.ERROR)
      return
    end

    state.channels = channels
    M.render_channels()
    M.resolve_missing_dm_users()

    -- Auto-select first channel
    if #channels > 0 and not state.current_channel then
      state.channel_cursor = 1
      state.follow_bottom = true
      M.open_channel()
    end
  end)
end

-- One missing direct-message name per turn. users.list covers the usual case
-- before the first paint; this fills anyone that page did not include.
function M.resolve_missing_dm_users()
  local users = require('nvim-slack.api.users')
  if not users.is_loaded() then
    return
  end
  for _, channel in ipairs(state.channels) do
    if channel.is_im and channel.user and not users.is_cached(channel.user) and not users.is_failed(channel.user) then
      users.info(channel.user, function() end)
      if users.is_cached(channel.user) then
        return
      end
    end
  end
end

-- Sidebar label for a group DM. A shared name prefix must not be the only
-- visible text: keep the tail of the normalized name and the channel id.
local function mpim_row_label(channel)
  local full = '@' .. (channel.name_normalized or channel.name or 'group')
  local shown = full
  if #shown > 25 then
    shown = '...' .. shown:sub(-19)
  end
  if channel.id and channel.id ~= '' then
    shown = shown .. ' ' .. channel.id
  end
  return shown
end

-- Open-view title for a group DM. This is the full label, not a constant.
local function mpim_header(channel)
  local full = '@' .. (channel.name_normalized or channel.name or 'group')
  if channel.id and channel.id ~= '' then
    return full .. ' ' .. channel.id
  end
  return full
end

-- Direct-message title. Includes the unique handle from get_display_name.
local function im_title(channel, users)
  if channel.user then
    return users.get_display_name(channel.user)
  end
  return 'direct'
end

-- Keep the end of a label so a unique handle in parentheses is not cut off.
local function fit_keep_tail(label, limit)
  if #label <= limit then
    return label
  end
  return '...' .. label:sub(-(limit - 3))
end

local function im_row_label(channel, users)
  if not channel.user or channel.user == '' then
    return '@direct'
  end
  if users.is_cached(channel.user) then
    return fit_keep_tail('@' .. users.get_display_name(channel.user), 40)
  end
  if users.is_failed(channel.user) then
    return fit_keep_tail('@' .. channel.user, 40)
  end
  return '@...'
end

-- The composer stays one line. equalalways and a terminal resize must not
-- give the placeholder the same height as the chat.
function M.keep_layout()
  local win = state.input_win
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_option_value('winfixheight', true, { win = win })
    vim.api.nvim_win_set_height(win, 1)
  end
  local filter = state.filter_win
  local channels = state.channels_win
  if filter and channels and vim.api.nvim_win_is_valid(filter) and vim.api.nvim_win_is_valid(channels) then
    local width = math.max(1, vim.api.nvim_win_get_width(channels))
    vim.api.nvim_win_set_width(filter, width)
  end
end

local function row_label(channel, users)
  if channel.is_im then
    return im_row_label(channel, users)
  end
  if channel.is_mpim then
    return mpim_row_label(channel)
  end
  local name = '#' .. (channel.name or channel.id or 'channel')
  if #name > 25 then
    name = name:sub(1, 22) .. '...'
  end
  return name
end

local function channel_title(channel)
  local users = require('nvim-slack.api.users')
  if channel.is_im then
    if channel.user and users.is_cached(channel.user) then
      return im_title(channel, users)
    end
    if channel.user and users.is_failed(channel.user) then
      return channel.user
    end
    return '...'
  end
  if channel.is_mpim then
    return mpim_header(channel)
  end
  return '#' .. (channel.name or channel.id or 'channel')
end

function M.location_label()
  if not state.current_channel then
    return 'Slack'
  end
  local chat = channel_title(state.current_channel)
  if state.view_mode == 'thread' and state.thread_parent then
    local parent = state.thread_parent
    local users = require('nvim-slack.api.users')
    local who = parent.user and users.get_display_name(parent.user) or 'thread'
    local snippet = (parent.text or ''):gsub('%s+', ' ')
    snippet = vim.trim(snippet)
    if snippet == '' then
      snippet = 'thread'
    end
    if vim.fn.strchars(snippet) > 60 then
      snippet = vim.fn.strcharpart(snippet, 0, 59) .. '…'
    end
    return chat .. '  ›  ' .. who .. ': ' .. snippet
  end
  return chat
end

function M.update_location_bar()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local text = M.location_label()
  local width = vim.api.nvim_win_get_width(win)
  if width > 4 and vim.fn.strdisplaywidth(text) > width - 1 then
    while text ~= '' and vim.fn.strdisplaywidth(text) > width - 2 do
      text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
    end
    text = text .. '…'
  end
  text = text:gsub('%%', '%%%%')
  pcall(vim.api.nvim_set_option_value, 'winbar', '%#SlackLocation# ' .. text, { win = win })
end

local function lower_ascii(text)
  return (tostring(text):gsub('%a', string.lower))
end

-- Subsequence score. nil means the needle does not fit in the haystack.
local function fuzzy_score(needle, haystack)
  if needle == '' then
    return 1
  end
  local n = lower_ascii(needle)
  local h = lower_ascii(haystack)
  local score = 0
  local from = 1
  local prev = 0
  for i = 1, #n do
    local found = h:find(n:sub(i, i), from, true)
    if not found then
      return nil
    end
    score = score + 10
    if found == prev + 1 then
      score = score + 8
    end
    if found == 1 or h:sub(found - 1, found - 1):match('[%s%p]') then
      score = score + 6
    end
    prev = found
    from = found + 1
  end
  return score - #h
end

local function fuzzy_query_score(query, haystack)
  if query == nil or query == '' then
    return 1
  end
  local total = 0
  local saw = false
  for token in tostring(query):gmatch('%S+') do
    local score = fuzzy_score(token, haystack)
    if not score then
      return nil
    end
    total = total + score
    saw = true
  end
  if not saw then
    return 1
  end
  return total
end

local function channel_search_text(channel, label)
  local parts = { label or '', channel.name or '', channel.name_normalized or '', channel.id or '', channel.user or '' }
  if channel.is_im and channel.user then
    local users = require('nvim-slack.api.users')
    if users.is_cached(channel.user) then
      table.insert(parts, users.get_display_name(channel.user))
    end
  end
  return table.concat(parts, ' ')
end

local function ranked_channels(users)
  local ranked = {}
  for i, channel in ipairs(state.channels) do
    local label = row_label(channel, users)
    local score = fuzzy_query_score(state.filter_query, channel_search_text(channel, label))
    if score then
      table.insert(ranked, { index = i, channel = channel, label = label, score = score })
    end
  end
  table.sort(ranked, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    return a.index < b.index
  end)
  return ranked
end

function M.open_channel_finder()
  if not state.channels_win or not vim.api.nvim_win_is_valid(state.channels_win) then
    return
  end
  if state.filter_win and vim.api.nvim_win_is_valid(state.filter_win) then
    vim.api.nvim_set_current_win(state.filter_win)
    vim.cmd('startinsert')
    return
  end

  local buf = vim.api.nvim_create_buf(false, true)
  state.filter_buf = buf
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = buf })
  local width = math.max(1, vim.api.nvim_win_get_width(state.channels_win))
  state.filter_win = vim.api.nvim_open_win(buf, true, {
    relative = 'win',
    win = state.channels_win,
    width = width,
    height = 1,
    row = 0,
    col = 0,
    focusable = true,
    style = 'minimal',
    border = 'none',
  })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '' })
  local ns = vim.api.nvim_create_namespace('slack_filter')
  local function paint_prompt()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    local text = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ''
    if text == '' then
      vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
        virt_text = { { 'filter channels', 'Comment' } },
        virt_text_pos = 'overlay',
      })
    end
  end
  paint_prompt()
  state.filter_query = ''
  state.filter_cursor = 1
  M.render_channels()

  local opts = { buffer = buf, silent = true }
  vim.keymap.set({ 'i', 'n' }, '<CR>', function() M.accept_channel_filter() end, opts)
  vim.keymap.set({ 'i', 'n' }, '<Esc>', function() M.close_channel_filter() end, opts)
  vim.keymap.set({ 'i', 'n' }, '<C-c>', function() M.close_channel_filter() end, opts)
  vim.keymap.set({ 'i', 'n' }, '<Down>', function() M.move_filter(vim.v.count1) end, opts)
  vim.keymap.set({ 'i', 'n' }, '<C-n>', function() M.move_filter(vim.v.count1) end, opts)
  vim.keymap.set({ 'i', 'n' }, '<Up>', function() M.move_filter(-vim.v.count1) end, opts)
  vim.keymap.set({ 'i', 'n' }, '<C-p>', function() M.move_filter(-vim.v.count1) end, opts)

  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = buf,
    callback = function()
      if not state.filter_buf or not vim.api.nvim_buf_is_valid(state.filter_buf) then
        return
      end
      local line = vim.api.nvim_buf_get_lines(state.filter_buf, 0, 1, false)[1] or ''
      state.filter_query = line
      state.filter_cursor = 1
      paint_prompt()
      M.render_channels()
    end,
  })
  vim.cmd('startinsert')
end

function M.close_channel_filter()
  state.filter_query = nil
  state.filter_matches = nil
  state.filter_cursor = 1
  local win = state.filter_win
  state.filter_win = nil
  state.filter_buf = nil
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_close(win, true)
  end
  if state.channels_win and vim.api.nvim_win_is_valid(state.channels_win) then
    vim.api.nvim_set_current_win(state.channels_win)
  end
  M.render_channels()
end

function M.move_filter(delta)
  local matches = state.filter_matches or {}
  if #matches == 0 then
    return
  end
  state.filter_cursor = math.max(1, math.min(#matches, (state.filter_cursor or 1) + delta))
  M.render_channels()
  if state.filter_win and state.filter_buf and vim.api.nvim_win_is_valid(state.filter_win) then
    local line = vim.api.nvim_buf_get_lines(state.filter_buf, 0, 1, false)[1] or ''
    vim.api.nvim_win_set_cursor(state.filter_win, { 1, #line })
  end
end

function M.accept_channel_filter()
  local matches = state.filter_matches or {}
  local picked = matches[state.filter_cursor or 1]
  if not picked then
    return
  end
  state.channel_cursor = picked.index
  M.close_channel_filter()
  M.open_channel()
  if state.messages_win and vim.api.nvim_win_is_valid(state.messages_win) then
    vim.api.nvim_set_current_win(state.messages_win)
  end
end

-- Render channel list
function M.render_channels()
  if not state.channels_buf or not vim.api.nvim_buf_is_valid(state.channels_buf) then
    return
  end

  vim.api.nvim_set_option_value('modifiable', true, { buf = state.channels_buf })

  local lines = {}
  local highlights = {}
  local users = require('nvim-slack.api.users')

  table.insert(lines, state.filter_query ~= nil and ' FIND' or ' CHANNELS  /')
  table.insert(lines, ' ' .. string.rep('─', 28))

  local entries
  if state.filter_query ~= nil then
    entries = ranked_channels(users)
    state.filter_matches = entries
    if #entries == 0 then
      state.filter_cursor = 1
    else
      state.filter_cursor = math.max(1, math.min(state.filter_cursor or 1, #entries))
    end
  else
    state.filter_matches = nil
    entries = {}
    for i, channel in ipairs(state.channels) do
      table.insert(entries, { index = i, channel = channel, label = row_label(channel, users) })
    end
  end

  if state.filter_query ~= nil and #entries == 0 then
    table.insert(lines, '  no match')
  end

  for pos, entry in ipairs(entries) do
    local channel = entry.channel
    local name = entry.label
    local prefix = '  '
    if channel.has_unreads then
      prefix = '● '
    end

    local selected = state.filter_query ~= nil and pos == state.filter_cursor or entry.index == state.channel_cursor
    local line = prefix .. name
    if selected then
      line = '▸ ' .. name
      table.insert(highlights, { #lines + 1, 'SlackChannelSelected' })
    end

    table.insert(lines, line)
  end

  vim.api.nvim_buf_set_lines(state.channels_buf, 0, -1, false, lines)

  -- Apply highlights
  local ns = vim.api.nvim_create_namespace('slack_channels')
  vim.api.nvim_buf_clear_namespace(state.channels_buf, ns, 0, -1)

  for _, hl in ipairs(highlights) do
    vim.api.nvim_buf_set_extmark(state.channels_buf, ns, hl[1] - 1, 0,
      { end_row = hl[1] - 1, hl_eol = true, hl_group = hl[2] })
  end

  vim.api.nvim_set_option_value('modifiable', false, { buf = state.channels_buf })
end

-- Open selected channel
function M.open_channel()
  if state.channel_cursor < 1 or state.channel_cursor > #state.channels then
    return
  end

  local channel = state.channels[state.channel_cursor]
  state.current_channel = channel
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_messages = {}
  state.thread_ts = nil
  state.is_thread_reply = false
  state.selected_message = nil
  state.follow_bottom = true

  M.refresh_messages()
  M.update_location_bar()
end

-- Refresh messages for current channel.
-- A later call skips the history request and the buffer rebuild when the
-- newest loaded timestamp is unchanged. Pass force to fetch again.
function M.refresh_messages(opts)
  opts = opts or {}
  if not state.current_channel then
    return
  end

  local channel_id = state.current_channel.id
  local known = state.fresh_history[channel_id]
  local already_shown = state.buffer_view == 'channel' and state.buffer_channel_id == channel_id
  if not opts.force and already_shown and known ~= nil then
    return
  end

  -- Buffer was recreated, but this channel's messages are already loaded.
  if not opts.force and known ~= nil and state.loaded_channel_id == channel_id then
    M.render_messages()
    return
  end

  local conversations = require('nvim-slack.api.conversations')

  conversations.history(channel_id, function(messages, error)
    if not messages then
      vim.notify('Failed to load messages: ' .. tostring(error), vim.log.levels.ERROR)
      return
    end

    state.fresh_history[channel_id] = newest_ts(messages)
    state.messages = messages
    state.loaded_channel_id = channel_id
    M.render_messages()
  end)
end

-- Refresh the open thread. Same skip rule as refresh_messages, for replies.
function M.refresh_thread(opts)
  opts = opts or {}
  if not state.current_channel or not state.thread_parent then
    return
  end

  local thread_ts = state.thread_parent.thread_ts or state.thread_parent.ts
  local key = state.current_channel.id .. '\0' .. tostring(thread_ts)
  local known = state.fresh_thread[key]
  local already_shown = state.buffer_view == 'thread' and state.buffer_thread_key == key
  if not opts.force and already_shown and known ~= nil then
    return
  end

  if not opts.force and known ~= nil and state.loaded_thread_key == key then
    state.view_mode = 'thread'
    M.render_thread()
    return
  end

  local conversations = require('nvim-slack.api.conversations')
  conversations.replies(state.current_channel.id, thread_ts, function(messages, error)
    if not messages then
      vim.notify('Failed to load thread: ' .. tostring(error), vim.log.levels.ERROR)
      return
    end

    state.fresh_thread[key] = newest_ts(messages)
    state.thread_messages = messages
    state.loaded_thread_key = key
    state.view_mode = 'thread'
    M.render_thread()
  end)
end

local function saved_message_view()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(win)
  local topline = vim.api.nvim_win_call(win, function()
    return vim.fn.line('w0')
  end)
  return { cursor = cursor, topline = topline }
end

local function restore_message_view(saved)
  local win = state.messages_win
  if not saved or not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local count = vim.api.nvim_buf_line_count(state.messages_buf)
  local line = math.max(1, math.min(count, saved.cursor[1]))
  pcall(vim.api.nvim_win_set_cursor, win, { line, saved.cursor[2] or 0 })
  pcall(vim.api.nvim_win_call, win, function()
    vim.fn.winrestview({ topline = saved.topline, lnum = line })
  end)
end

function M.highlight_selected_message()
  local buf = state.messages_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local ns = vim.api.nvim_create_namespace('slack_messages')
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not state.selected_message then
    return
  end
  for line_num, msg_info in pairs(state.message_timestamps) do
    if msg_info.ts == state.selected_message.ts then
      vim.api.nvim_buf_set_extmark(buf, ns, line_num - 1, 0, {
        end_row = line_num - 1,
        hl_eol = true,
        hl_group = 'SlackMessageSelected',
      })
    end
  end
end

function M.sync_selected_message()
  if state.rendering then
    return
  end
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) or not state.messages_buf then
    return
  end
  local line = vim.api.nvim_win_get_cursor(win)[1]
  local best_line = nil
  local best = nil
  for start_line, info in pairs(state.message_timestamps) do
    if start_line <= line and (not best_line or start_line > best_line) then
      best_line = start_line
      best = info
    end
  end
  state.selected_message = best
  if best_line then
    state.message_cursor = best_line
  end
  local last = vim.api.nvim_buf_line_count(state.messages_buf)
  state.follow_bottom = line >= last
  M.highlight_selected_message()
end

-- Render messages
function M.render_messages(opts)
  opts = opts or {}
  if not state.messages_buf or not vim.api.nvim_buf_is_valid(state.messages_buf) then
    return
  end
  if not state.current_channel then
    return
  end

  local saved = saved_message_view()
  state.rendering = true
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })

  local lines = {}
  local users = require('nvim-slack.api.users')
  state.message_timestamps = {}

  -- The channel and thread stay in the window bar, so this buffer can scroll
  -- without losing the place.
  M.update_location_bar()

  -- Messages
  for i, msg in ipairs(state.messages) do
    if msg.type == 'message' and not msg.subtype then
      -- Store the line number for this message
      local message_start_line = #lines + 1
      state.message_timestamps[message_start_line] = {
        ts = msg.ts,
        user = msg.user,
        text = msg.text,
        index = i,
        reactions = msg.reactions,
        thread_ts = msg.thread_ts,
        reply_count = msg.reply_count,
      }

      -- Format timestamp
      local timestamp = os.date('%H:%M', tonumber(msg.ts))

      -- Get username
      local username = users.get_display_name(msg.user)

      -- Format message header with selection indicator
      local header = string.format('[%s] %s:', timestamp, username)
      if state.selected_message and state.selected_message.ts == msg.ts then
        header = '▸ ' .. header
      else
        header = '  ' .. header
      end

      table.insert(lines, header)

      -- Split message text by newlines
      local text_lines = vim.split(msg.text or '', '\n')
      for _, line in ipairs(text_lines) do
        table.insert(lines, '    ' .. line)
      end

      -- Show reactions if any
      if msg.reactions and #msg.reactions > 0 then
        local emoji_helper = require('nvim-slack.emoji')
        local reaction_line = '    '
        for _, reaction in ipairs(msg.reactions) do
          reaction_line = reaction_line .. emoji_helper.format_reaction(reaction.name, reaction.count) .. ' '
        end
        table.insert(lines, reaction_line)
      end

      -- Show thread indicator if any
      if msg.reply_count and msg.reply_count > 0 then
        table.insert(lines, '    💬 ' .. msg.reply_count .. ' replies')
      end

      table.insert(lines, '')
    end
  end

  if #lines == 0 then
    lines = { '' }
  end
  vim.api.nvim_buf_set_lines(state.messages_buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = state.messages_buf })

  state.buffer_view = 'channel'
  state.buffer_channel_id = state.current_channel and state.current_channel.id or nil
  state.buffer_thread_key = nil
  state.rendering = false
  M.highlight_selected_message()

  if opts.preserve_view then
    restore_message_view(saved)
  elseif state.follow_bottom ~= false then
    M.scroll_messages_bottom()
  else
    restore_message_view(saved)
  end
end

-- Navigation functions
function M.move_channel_cursor(delta)
  state.channel_cursor = math.max(1, math.min(#state.channels, state.channel_cursor + delta))
  M.render_channels()
end

function M.move_message_cursor(delta)
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end

  local count = math.abs(delta)
  if count < 1 then
    count = 1
  end
  local motion = delta < 0 and 'gk' or 'gj'
  vim.api.nvim_win_call(win, function()
    vim.cmd('normal! ' .. count .. motion)
  end)
  M.sync_selected_message()
end

function M.scroll_messages(delta)
  local win = state.messages_win
  if win and vim.api.nvim_win_is_valid(win) then
    local current = vim.api.nvim_win_get_cursor(win)[1]
    local new_pos = math.max(1, current + delta)
    vim.api.nvim_win_set_cursor(win, { new_pos, 0 })
  end
end

function M.scroll_messages_bottom()
  local win = state.messages_win
  if win and vim.api.nvim_win_is_valid(win) then
    local line_count = vim.api.nvim_buf_line_count(state.messages_buf)
    vim.api.nvim_win_set_cursor(win, { line_count, 0 })
  end
end

function M.focus_input()
  if state.input_win and vim.api.nvim_win_is_valid(state.input_win) then
    vim.api.nvim_set_current_win(state.input_win)
  else
    return
  end
  -- Clear default prompt on first focus
  if state.input_buf and vim.api.nvim_buf_is_valid(state.input_buf) then
    local lines = vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false)
    if #lines == 1 and lines[1] == 'Type your message...' then
      vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
    end
  end
  vim.cmd('startinsert')
end

-- Setup autocommands
function M.setup_autocmds()
  local group = vim.api.nvim_create_augroup('SlackUI', { clear = true })

  -- Auto-resize on window resize
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      M.keep_layout()
      M.update_location_bar()
    end,
  })

  -- Clean up on buffer delete
  for _, buf in ipairs({ state.channels_buf, state.messages_buf, state.input_buf }) do
    if buf then
      vim.api.nvim_create_autocmd('BufDelete', {
        group = group,
        buffer = buf,
        callback = function(ev)
          -- Reopening :Slack deletes the previous named buffers after the new
          -- windows are already stored. Only tear down if this buffer is still
          -- the live layout.
          local deleted = ev.buf
          if deleted ~= state.buf
              and deleted ~= state.channels_buf
              and deleted ~= state.messages_buf
              and deleted ~= state.input_buf then
            return
          end
          M.stop_polling()
          M.close()
        end,
      })
    end
  end
end

-- Start polling for updates
start_polling = function()
  if state.poll_timer then
    return -- Already polling
  end

  local config = require('nvim-slack.config').get()
  local interval = config.sync_interval * 1000 -- Convert to milliseconds

  state.poll_timer = vim.uv.new_timer()
  if state.poll_timer then
    ---@diagnostic disable-next-line: undefined-field
    state.poll_timer:start(interval, interval, function()
      -- Schedule the update in the main thread
      vim.schedule(function()
        -- Only poll if windows are still valid
        if not state.messages_win or not vim.api.nvim_win_is_valid(state.messages_win) then
          M.stop_polling()
          return
        end

        -- Check if the Slack buffer is currently visible in any window
        local slack_visible = false
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          local buf = vim.api.nvim_win_get_buf(win)
          if buf == state.messages_buf or buf == state.channels_buf then
            slack_visible = true
            break
          end
        end

        if not slack_visible then
          return -- Don't poll if not visible
        end

        -- Store current cursor position and selected message
        local cursor_pos = nil
        if vim.api.nvim_win_is_valid(state.messages_win) and
            vim.api.nvim_get_current_win() == state.messages_win then
          cursor_pos = vim.api.nvim_win_get_cursor(state.messages_win)
        end

        -- Refresh the open view. Unchanged newest timestamps do not refetch.
        if state.view_mode == 'thread' and state.thread_parent then
          M.refresh_thread()
          if cursor_pos and vim.api.nvim_win_is_valid(state.messages_win) then
            pcall(vim.api.nvim_win_set_cursor, state.messages_win, cursor_pos)
          end
        elseif state.current_channel then
          M.refresh_messages()
        end
      end)
    end)
  end
end

-- Stop polling for updates
M.stop_polling = function()
  if state.poll_timer then
    ---@diagnostic disable-next-line: undefined-field
    state.poll_timer:stop()
    ---@diagnostic disable-next-line: undefined-field
    state.poll_timer:close()
    state.poll_timer = nil
  end
end

-- Close all Slack windows
function M.close()
  -- Stop polling first
  M.stop_polling()

  if state.filter_win and vim.api.nvim_win_is_valid(state.filter_win) then
    vim.api.nvim_win_close(state.filter_win, true)
  end
  state.filter_win = nil
  state.filter_buf = nil
  state.filter_query = nil
  state.filter_matches = nil

  for _, win in ipairs({ state.channels_win, state.messages_win, state.input_win }) do
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  state.channels_win = nil
  state.messages_win = nil
  state.input_win = nil
  -- The message buffer is gone. A later open must paint again instead of
  -- treating the old buffer id as still on screen.
  state.buffer_view = nil
  state.buffer_channel_id = nil
  state.buffer_thread_key = nil
end

-- Get current state (for debugging)
function M.get_state()
  return state
end

-- Reply to thread
function M.reply_to_thread()
  if not state.selected_message then
    vim.notify('No message selected. Use j/k to select a message.', vim.log.levels.WARN)
    return
  end

  -- Store the thread timestamp
  state.thread_ts = state.selected_message.thread_ts or state.selected_message.ts
  state.is_thread_reply = true

  -- Focus input without prepopulating
  M.focus_input()
end

-- Add reaction to message
function M.add_reaction()
  if not state.selected_message then
    vim.notify('No message selected. Use j/k to select a message.', vim.log.levels.WARN)
    return
  end

  -- Prompt for emoji
  vim.ui.input({ prompt = 'Enter emoji name (without colons): ' }, function(emoji)
    if not emoji or emoji == '' then
      return
    end

    local reactions = require('nvim-slack.api.reactions')
    local api_state = require('nvim-slack.api')
    local user_info = api_state.get_user_info()
    local current_user_id = user_info.user_id

    -- Check if user already reacted with this emoji
    local has_reacted = false
    if state.selected_message.reactions then
      for _, reaction in ipairs(state.selected_message.reactions) do
        if reaction.name == emoji and reaction.users then
          for _, user_id in ipairs(reaction.users) do
            if user_id == current_user_id then
              has_reacted = true
              break
            end
          end
        end
      end
    end

    -- If we can't determine from the message data, try adding first
    if not has_reacted then
      -- Try to add reaction
      reactions.add(state.current_channel.id, state.selected_message.ts, emoji, function(_, error)
        if error then
          -- If error is "already_reacted", then remove it
          if error:match('already_reacted') then
            reactions.remove(state.current_channel.id, state.selected_message.ts, emoji, function(_, error2)
              if error2 then
                vim.notify('Failed to remove reaction: ' .. error2, vim.log.levels.ERROR)
                return
              end

              -- Reaction removed successfully
              M.refresh_messages({ force = true })
            end)
          else
            vim.notify('Failed to add reaction: ' .. error, vim.log.levels.ERROR)
          end
          return
        end

        -- Reaction added successfully
        M.refresh_messages({ force = true })
      end)
    else
      -- Remove reaction
      reactions.remove(state.current_channel.id, state.selected_message.ts, emoji, function(_, error)
        if error then
          vim.notify('Failed to remove reaction: ' .. error, vim.log.levels.ERROR)
          return
        end

        -- Reaction removed successfully
        M.refresh_messages({ force = true })
      end)
    end
  end)
end

-- Open thread view
function M.open_thread()
  if not state.selected_message then
    vim.notify('No message selected. Use j/k to select a message.', vim.log.levels.WARN)
    return
  end

  -- Can open thread for any message, not just those with replies
  state.thread_parent = state.selected_message
  state.view_mode = 'thread'
  state.follow_bottom = true
  M.refresh_thread({ force = true })
end

-- Render thread view
function M.render_thread(opts)
  opts = opts or {}
  if not state.messages_buf or not vim.api.nvim_buf_is_valid(state.messages_buf) then
    return
  end
  if not state.current_channel then
    return
  end

  local saved = saved_message_view()
  state.rendering = true
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })

  local lines = {}
  local users = require('nvim-slack.api.users')
  state.message_timestamps = {}

  M.update_location_bar()

  -- Thread messages
  for i, msg in ipairs(state.thread_messages) do
    if msg.type == 'message' then
      -- Store the line number for this message
      local message_start_line = #lines + 1
      state.message_timestamps[message_start_line] = {
        ts = msg.ts,
        user = msg.user,
        text = msg.text,
        index = i,
        reactions = msg.reactions,
      }

      -- Format timestamp
      local timestamp = os.date('%H:%M', tonumber(msg.ts))

      -- Get username
      local username = users.get_display_name(msg.user)

      -- Format message header
      local header = string.format('[%s] %s:', timestamp, username)
      if i == 1 then
        header = '● ' .. header .. ' (original)'
      elseif state.selected_message and state.selected_message.ts == msg.ts then
        header = '▸ ' .. header
      else
        header = '  ' .. header
      end

      table.insert(lines, header)

      -- Split message text by newlines
      local text_lines = vim.split(msg.text or '', '\n')
      for _, line in ipairs(text_lines) do
        table.insert(lines, '    ' .. line)
      end

      -- Show reactions if any
      if msg.reactions and #msg.reactions > 0 then
        local emoji_helper = require('nvim-slack.emoji')
        local reaction_line = '    '
        for _, reaction in ipairs(msg.reactions) do
          reaction_line = reaction_line .. emoji_helper.format_reaction(reaction.name, reaction.count) .. ' '
        end
        table.insert(lines, reaction_line)
      end

      table.insert(lines, '')
    end
  end

  if #lines == 0 then
    lines = { '' }
  end
  vim.api.nvim_buf_set_lines(state.messages_buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = state.messages_buf })

  local parent = state.thread_parent
  local thread_ts = parent and (parent.thread_ts or parent.ts) or nil
  state.buffer_view = 'thread'
  state.buffer_channel_id = state.current_channel and state.current_channel.id or nil
  state.buffer_thread_key = thread_ts and (state.buffer_channel_id .. '\0' .. tostring(thread_ts)) or nil
  state.rendering = false
  M.highlight_selected_message()
  M.update_location_bar()

  if opts.preserve_view then
    restore_message_view(saved)
  elseif state.follow_bottom ~= false then
    M.scroll_messages_bottom()
  else
    restore_message_view(saved)
  end
end

-- Go back from thread view
function M.go_back()
  if state.view_mode == 'thread' then
    state.view_mode = 'channel'
    state.thread_messages = {}
    state.thread_parent = nil
    state.thread_ts = nil
    state.is_thread_reply = false
    state.selected_message = nil
    state.follow_bottom = true
    M.render_messages()
  end
end

-- Send message (handles threads)
function M.send_message()
  if not state.current_channel then
    vim.notify('No channel selected', vim.log.levels.WARN)
    return
  end

  -- Get input text
  if not state.input_buf or not vim.api.nvim_buf_is_valid(state.input_buf) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false)
  local text = table.concat(lines, '\n')

  -- Remove default prompt
  if text == 'Type your message...' then
    text = ''
  end

  text = vim.trim(text)

  if text == '' then
    return
  end

  local chat = require('nvim-slack.api.chat')

  -- Silent sending

  local options = {}
  if state.thread_ts then
    options.thread_ts = state.thread_ts
  elseif state.view_mode == 'thread' and state.thread_parent then
    -- If in thread view, default to replying to that thread
    options.thread_ts = state.thread_parent.thread_ts or state.thread_parent.ts
  end

  chat.post_message(state.current_channel.id, text, function(_, error)
    if error then
      vim.notify('Failed to send message: ' .. error, vim.log.levels.ERROR)
      return
    end

    -- Message sent successfully

    -- Clear input and thread state
    if state.input_buf and vim.api.nvim_buf_is_valid(state.input_buf) then
      vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
    end
    state.thread_ts = nil
    state.is_thread_reply = false

    -- The sent message is newer than the cached cursor, so fetch again.
    if state.view_mode == 'thread' then
      M.refresh_thread({ force = true })
    else
      M.refresh_messages({ force = true })
    end
  end, options)
end

-- Define highlight groups
vim.api.nvim_set_hl(0, 'SlackChannelSelected', { bold = true, fg = '#00ff00' })
vim.api.nvim_set_hl(0, 'SlackMessageSelected', { bg = '#333333' })
vim.api.nvim_set_hl(0, 'SlackLocation', { bold = true })

require('nvim-slack.api.users').set_cache_listener(function()
  if state.channels_buf and vim.api.nvim_buf_is_valid(state.channels_buf) then
    M.render_channels()
  end
  M.update_location_bar()
  if state.messages_buf and vim.api.nvim_buf_is_valid(state.messages_buf) and state.current_channel and not state.rendering then
    local paint = { preserve_view = true }
    if state.view_mode == 'thread' and state.thread_parent then
      M.render_thread(paint)
    elseif state.view_mode == 'channel' then
      M.render_messages(paint)
    end
  end
  M.resolve_missing_dm_users()
end)

return M
