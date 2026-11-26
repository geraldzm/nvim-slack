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
  message_records = {}, -- One entry per rendered message, with edit anchors.
  thread_messages = {},
  thread_parent = nil,

  -- UI state
  channel_cursor = 1,
  message_cursor = 1,
  selected_message = nil,
  mode = 'normal',       -- normal, insert, thread
  view_mode = 'channel', -- channel, thread, or threads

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

  -- Stay on the newest line until the reader moves up.
  follow_bottom = true,
  rendering = false,

  -- Timestamp to keep on screen after a search. Nil for an ordinary open.
  focus_ts = nil,
}

-- Assigned while the jump list is built below. M.open records the restored chat.
local remember_chat
local note_motion
local watch_cursor_jumps
local message_covering

local function newest_ts(messages)
  if not messages or #messages == 0 then
    return false
  end
  return messages[#messages].ts or false
end

-- Sidebar stays a column. equalalways would stretch it to half the tab
-- when the layout is created or a window closes.
local function channel_column_width()
  return math.max(1, math.min(30, math.floor(vim.o.columns * 0.25)))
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

  -- equalalways would grow the composer and the channel column to half the
  -- tab, and it would grow them again whenever a window closes.
  local channel_width = channel_column_width()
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

  -- Create input window (right bottom). A few rows, not one, and not half the tab.
  vim.cmd('rightbelow ' .. M.input_height .. 'new')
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
  remember_chat()
end

-- Ctrl-O / Ctrl-I walk places. The mapping runs after the key, so the key is
-- not typed into the chat or the composer. Count is read before the schedule.
local function map_chat_jumps(buf)
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', '<C-o>', function()
    local count = vim.v.count1
    vim.schedule(function()
      M.jump_chat(-count)
    end)
  end, opts)
  vim.keymap.set('n', '<C-i>', function()
    local count = vim.v.count1
    vim.schedule(function()
      M.jump_chat(count)
    end)
  end, opts)
end

local function map_message_search(buf)
  if not buf then
    return
  end
  -- Same chord as Telescope live grep. Buffer-local, so code search outside
  -- Slack is unchanged. Insert mode is left alone so the composer can type.
  vim.keymap.set('n', '<leader>fw', function()
    require('nvim-slack.ui.search').open()
  end, { buffer = buf, silent = true })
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
    vim.api.nvim_set_option_value('relativenumber', true, { win = state.channels_win })
    vim.api.nvim_set_option_value('numberwidth', 2, { win = state.channels_win })
    vim.api.nvim_set_option_value('signcolumn', 'no', { win = state.channels_win })
    vim.api.nvim_set_option_value('wrap', false, { win = state.channels_win })
    vim.api.nvim_set_option_value('winfixwidth', true, { win = state.channels_win })
    -- The cursor line is the selection.
    vim.api.nvim_set_option_value('cursorline', true, { win = state.channels_win })
  end

  -- Keymaps. / stays Neovim search.
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', '<CR>', function() M.open_channel_at_cursor() end, opts)
  vim.keymap.set('n', 'l', function() M.open_channel_at_cursor() end, opts)
  vim.keymap.set('n', 'r', function() M.refresh_channels() end, opts)
  vim.keymap.set('n', 'T', function()
    -- Open the dialog after the key is finished so T is not inserted into
    -- the buffer. The chat itself stays where it is.
    vim.schedule(M.toggle_threads)
  end, opts)
  vim.keymap.set('n', 'W', function()
    vim.schedule(function()
      require('nvim-slack.ui.workspace_picker').open()
    end)
  end, opts)
  vim.keymap.set('n', 'q', function() M.close() end, opts)
  map_chat_jumps(buf)
  map_message_search(buf)
  M.reload_on_edit(buf, 'channels')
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
    vim.api.nvim_set_option_value('relativenumber', true, { win = state.messages_win })
    vim.api.nvim_set_option_value('signcolumn', 'no', { win = state.messages_win })
    vim.api.nvim_set_option_value('wrap', true, { win = state.messages_win })
    vim.api.nvim_set_option_value('linebreak', true, { win = state.messages_win })
    -- The global scrolloff keeps the cursor centered. In this short pane that
    -- scrolls the whole chat on every j or k.
    vim.api.nvim_set_option_value('scrolloff', 0, { win = state.messages_win })
    pcall(vim.api.nvim_set_option_value, 'smoothscroll', true, { win = state.messages_win })
    vim.api.nvim_set_option_value('winbar', '%#SlackLocation# Slack', { win = state.messages_win })
  end

  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
    buffer = buf,
    callback = function()
      M.sync_selected_message()
      note_motion()
    end,
  })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = buf,
    callback = function()
      M.guard_message_edits()
    end,
  })

  -- :e reloads a file. On this buffer it fetches the open chat or thread.
  M.reload_on_edit(buf, 'messages')

  -- Keymaps
  local opts = { buffer = buf, silent = true }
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
    local reload = { force = true, focus_ts = state.focus_ts }
    if state.view_mode == 'thread' then
      M.refresh_thread(reload)
    else
      M.refresh_messages(reload)
    end
  end, opts)
  vim.keymap.set('n', 'q', function() M.close() end, opts)
  vim.keymap.set('n', 'T', function()
    vim.schedule(M.toggle_threads)
  end, opts)
  vim.keymap.set('n', 'W', function()
    vim.schedule(function()
      require('nvim-slack.ui.workspace_picker').open()
    end)
  end, opts)
  vim.keymap.set('n', 't', function()
    if state.view_mode ~= 'threads' then
      M.reply_to_thread()
    end
  end, opts)
  vim.keymap.set('n', 'e', function()
    if state.view_mode ~= 'threads' then
      require('nvim-slack.ui.reactions').open()
    end
  end, opts)
  vim.keymap.set('n', '<CR>', function()
    if state.view_mode == 'threads' then
      M.open_listed_thread()
      return
    end
    -- A file line downloads that file. A Slack archive link opens that
    -- message. Other message text still saves or opens the thread.
    if M.download_message_file() then
      return
    end
    if not M.message_dirty() and M.open_link_at_cursor() then
      return
    end
    if not M.save_message_edit() then
      M.open_thread()
    end
  end, opts)
  vim.keymap.set('v', '<CR>', function()
    local first = vim.fn.line('v')
    local last = vim.fn.line('.')
    M.download_files_in_range(first, last)
    M.sync_selected_message()
    local key = vim.api.nvim_replace_termcodes('<Esc>', true, false, true)
    vim.api.nvim_feedkeys(key, 'nx', false)
  end, opts)
  -- K previews a file. Enter still downloads it. The threads list has no file line.
  vim.keymap.set('n', 'K', function()
    M.preview_message_file()
  end, opts)
  vim.keymap.set('n', 'n', function() M.go_back() end, opts)
  -- Own messages are edited here. Anyone else's text still jumps to the composer.
  local edit_keys = { i = 'i', a = 'a', I = 'I', A = 'A', o = 'o', O = 'O', ['<Insert>'] = 'insert' }
  for key, how in pairs(edit_keys) do
    vim.keymap.set('n', key, function() M.begin_message_edit(how) end, opts)
  end
  map_chat_jumps(buf)
  map_message_search(buf)
  watch_cursor_jumps()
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
    vim.api.nvim_set_option_value('relativenumber', true, { win = state.input_win })
    vim.api.nvim_set_option_value('signcolumn', 'no', { win = state.input_win })
    vim.api.nvim_set_option_value('wrap', false, { win = state.input_win })
    vim.api.nvim_set_option_value('winfixheight', true, { win = state.input_win })
  end

  -- The hint is virtual text. Real text here is what gets sent.
  if buf then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '' })
    M.paint_input_prompt()
    vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
      buffer = buf,
      callback = function()
        M.paint_input_prompt()
      end,
    })
  end

  -- Keymaps
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('i', '<C-Enter>', function() M.send_message() end, opts)
  vim.keymap.set('n', '<CR>', function() M.send_message() end, opts)
  -- Literal text, so [Image #1] is inserted and not read as keys.
  vim.keymap.set('i', '<C-v>', function()
    return require('nvim-slack.ui.paste').take()
  end, { buffer = buf, silent = true, expr = true, replace_keycodes = false })
  map_chat_jumps(buf)
  map_message_search(buf)
  require('nvim-slack.ui.mentions').attach(buf)
  M.reload_on_edit(buf, 'input')
end

-- :e anywhere reloads the open chat or thread. :edit clears the buffer
-- first, so each pane puts its own text back before that reload.
function M.reload_on_edit(buf, kind)
  if not buf then
    return
  end
  local draft
  vim.api.nvim_create_autocmd('BufUnload', {
    buffer = buf,
    callback = function()
      if kind == 'input' and vim.api.nvim_buf_is_valid(buf) then
        draft = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      end
    end,
  })
  vim.api.nvim_create_autocmd('BufReadCmd', {
    buffer = buf,
    callback = function()
      if kind == 'channels' then
        M.render_channels()
      elseif kind == 'input' and draft and vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, draft)
        M.paint_input_prompt()
      end
      M.reload_chat()
    end,
  })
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
    -- The threads dialog reads this index. Build it now so T opens full.
    M.prefetch_threads()
  end)
end

-- Mentioned users who were not in the first users.list page.
local pending_mentions = {}

function M.resolve_missing_mentions()
  local users = require('nvim-slack.api.users')
  if not users.is_loaded() then
    return
  end
  for id in pairs(pending_mentions) do
    if users.is_cached(id) or users.is_failed(id) then
      pending_mentions[id] = nil
    else
      pending_mentions[id] = nil
      users.info(id, function() end)
      return
    end
  end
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

-- mpdm-mina--ada--omar-1 -> mina, ada, omar.
-- The trailing -N is Slack's collision suffix, not part of the last handle.
local function mpim_handles(channel)
  local slug = channel.name_normalized or channel.name or ''
  slug = slug:gsub('^mpdm%-', '')
  slug = slug:gsub('%-%d+$', '')
  local handles = {}
  if slug == '' then
    return handles
  end
  for handle in (slug .. '--'):gmatch('(.-)%-%-') do
    if handle ~= '' then
      table.insert(handles, handle)
    end
  end
  return handles
end

-- Slack's group title is the other people, by display name, not the mpdm slug.
local function mpim_title(channel, users)
  local info = require('nvim-slack.api').get_user_info()
  local self_handle = type(info.user) == 'string' and info.user:lower() or nil
  local self_id = info.user_id
  local names = {}
  for _, handle in ipairs(mpim_handles(channel)) do
    local id = users.find_id_by_handle(handle)
    local is_self = (self_handle and handle:lower() == self_handle) or (self_id and id == self_id)
    if not is_self then
      local label = id and users.person_name(id) or nil
      table.insert(names, label or handle)
    end
  end
  if #names == 0 then
    return nil
  end
  return table.concat(names, ', ')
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

-- Tall enough for a short draft. winfixheight keeps a resize from stretching it.
M.input_height = 3

-- The composer stays a few lines, and the channel list stays a sidebar.
-- equalalways and a terminal resize must not give either one half the tab.
function M.keep_layout()
  local win = state.input_win
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_option_value('winfixheight', true, { win = win })
    vim.api.nvim_win_set_height(win, M.input_height)
  end
  local channels = state.channels_win
  if channels and vim.api.nvim_win_is_valid(channels) then
    vim.api.nvim_set_option_value('winfixwidth', true, { win = channels })
    vim.api.nvim_win_set_width(channels, channel_column_width())
  end
end

local function row_label(channel, users)
  if channel.is_im then
    return im_row_label(channel, users)
  end
  if channel.is_mpim then
    return mpim_title(channel, users) or channel.name or 'group'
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
    return mpim_title(channel, users) or channel.name or 'group'
  end
  return '#' .. (channel.name or channel.id or 'channel')
end

local function channel_name_of(id)
  for _, channel in ipairs(state.channels) do
    if channel.id == id and channel.name and channel.name ~= '' then
      return channel.name
    end
  end
end

local function display_text(text)
  local formatted, missing, spans = require('nvim-slack.utils').format_references(text or '', channel_name_of)
  for _, id in ipairs(missing or {}) do
    pending_mentions[id] = true
  end
  return formatted, spans
end

function M.location_label()
  if state.view_mode == 'threads' then
    return 'Threads'
  end
  if not state.current_channel then
    return 'Slack'
  end
  local chat = channel_title(state.current_channel)
  if state.view_mode == 'thread' and state.thread_parent then
    local parent = state.thread_parent
    local users = require('nvim-slack.api.users')
    local who = parent.user and users.get_display_name(parent.user) or 'thread'
    local snippet = display_text(parent.text or ''):gsub('%s+', ' ')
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

-- The same id always picks the same slot, on a light or dark background.
local PERSON_DARK = {
  '#b1e18e',
  '#8ee1aa',
  '#8edae1',
  '#8e9ce1',
  '#bf8ee1',
  '#e18ec5',
  '#e18e9c',
}
local PERSON_LIGHT = {
  '#3f7b14',
  '#147b36',
  '#14727b',
  '#14257b',
  '#50147b',
  '#7b1459',
  '#7b1425',
}
local PERSON_COUNT = #PERSON_DARK

local function background_is_light()
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = 'Normal', link = false, create = false })
  local raw = ok and type(hl) == 'table' and hl.bg or nil
  if type(raw) ~= 'number' then
    return false
  end
  local r = math.floor(raw / 65536) % 256
  local g = math.floor(raw / 256) % 256
  local b = raw % 256
  return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 140
end

local function person_slot(user_id)
  local n = 0
  for i = 1, #user_id do
    n = (n * 33 + user_id:byte(i)) % 16777213
  end
  return (n % PERSON_COUNT) + 1
end

local function person_hl(user_id)
  local me = require('nvim-slack.api').get_user_info().user_id
  if me and user_id == me then
    return 'SlackSelf'
  end
  if type(user_id) ~= 'string' or user_id == '' then
    return 'SlackUser'
  end
  return 'SlackPerson' .. person_slot(user_id)
end

function M.update_location_bar()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local function esc(s)
    return (s:gsub('%%', '%%%%'))
  end
  local text = M.location_label()
  local width = vim.api.nvim_win_get_width(win)
  local truncated = false
  if width > 4 and vim.fn.strdisplaywidth(text) > width - 1 then
    truncated = true
    while text ~= '' and vim.fn.strdisplaywidth(text) > width - 2 do
      text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
    end
    text = text .. '…'
  end
  local bar
  local chat = state.current_channel and channel_title(state.current_channel) or 'Slack'
  if state.view_mode == 'threads' then
    bar = '%#SlackLocation# Threads'
  elseif not truncated and state.current_channel and state.view_mode == 'thread' and state.thread_parent then
    local parent = state.thread_parent
    local users = require('nvim-slack.api.users')
    local who = parent.user and users.get_display_name(parent.user) or 'thread'
    local snippet = vim.trim(display_text(parent.text or ''):gsub('%s+', ' '))
    if snippet == '' then
      snippet = 'thread'
    end
    if vim.fn.strchars(snippet) > 60 then
      snippet = vim.fn.strcharpart(snippet, 0, 59) .. '…'
    end
    local who_hl = person_hl(parent.user)
    bar = '%#SlackLocation# ' .. esc(chat)
      .. ' %#SlackRule#› %#' .. who_hl .. '#' .. esc(who)
      .. '%#SlackBody#: ' .. esc(snippet)
  else
    bar = '%#SlackLocation# ' .. esc(truncated and text or chat)
  end
  pcall(vim.api.nvim_set_option_value, 'winbar', bar, { win = win })
end


local function mark(marks, row, start_col, end_col, group)
  table.insert(marks, { row, start_col, end_col, group })
end

local function mark_mentions(marks, row, line, from, spans)
  local function overlaps(start_col, end_col)
    for _, span in ipairs(spans or {}) do
      local a = from + span[1]
      local b = from + span[2]
      if start_col < b and a < end_col then
        return true
      end
    end
    return false
  end
  for _, span in ipairs(spans or {}) do
    local start_col = from + span[1]
    local end_col = from + span[2]
    if end_col > start_col then
      mark(marks, row, start_col, end_col, 'SlackMention')
    end
  end
  local i = from + 1
  while i <= #line do
    local at_s, at_e = line:find('[@#][%w._%-]+', i)
    local url_s, url_e = line:find('https?://%S+', i)
    local s, e
    if at_s and (not url_s or at_s <= url_s) then
      s, e = at_s, at_e
    elseif url_s then
      s, e = url_s, url_e
    else
      break
    end
    local start_col = s - 1
    if not overlaps(start_col, e) then
      mark(marks, row, start_col, e, 'SlackMention')
    end
    i = e + 1
  end
end

local function apply_marks(buf, ns_name, marks)
  local ns = vim.api.nvim_create_namespace(ns_name)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, item in ipairs(marks) do
    local row, start_col, end_col, group = item[1], item[2], item[3], item[4]
    local opts = { priority = group == 'SlackMention' and 200 or 100 }
    if group then
      opts.hl_group = group
    end
    if item[5] then
      opts.line_hl_group = item[5]
    end
    if end_col and end_col > start_col then
      opts.end_col = end_col
    end
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, start_col, opts)
  end
end

-- The number column already separates the line number from the text.
-- header_indent spaces sit before the time. message_indent spaces sit before
-- the body, a file, a reaction, and the reply count. Defaults are 0 and 2.
local function indent_pads()
  local header_n, body_n = require('nvim-slack.config').indents()
  return string.rep(' ', header_n), string.rep(' ', body_n)
end

local function strip_indent(line, pad)
  if pad ~= '' and line:sub(1, #pad) == pad then
    return line:sub(#pad + 1)
  end
  return line
end

-- One message: colored time, name, body, mentions, reactions, and replies.
local function append_message(lines, marks, msg, users, opts)
  opts = opts or {}
  local seconds = tonumber(msg.ts) or os.time()
  local ui = require('nvim-slack.config').get().ui or {}
  -- Slack timestamps carry a fraction of a second. The stamp is whole minutes.
  local timestamp = os.date(ui.date_format or '%d/%m/%y %H:%M', math.floor(seconds))
  local username = users.get_display_name(msg.user)
  local header_pad, body_pad = indent_pads()
  -- The bullet stays in the first column. Header spaces follow it.
  local prefix = header_pad
  if opts.original then
    prefix = '● ' .. header_pad
  end
  local time = '[' .. timestamp .. ']'
  local name = username .. ':'
  local suffix = opts.original and ' (original)' or ''
  local header = prefix .. time .. ' ' .. name .. suffix
  table.insert(lines, header)
  local row = #lines
  if opts.original then
    mark(marks, row, 0, #prefix, 'SlackUnread')
  end
  local time_at = #prefix
  local time_mark = { row, time_at, time_at + #time, 'SlackTime' }
  table.insert(marks, time_mark)
  local name_at = time_at + #time + 1
  mark(marks, row, name_at, name_at + #name, person_hl(msg.user))
  if suffix ~= '' then
    local suffix_at = name_at + #name
    mark(marks, row, suffix_at, suffix_at + #suffix, 'SlackThread')
  end

  local raw = msg.text or ''
  local has_text = raw:gsub('%s', '') ~= ''
  local shown = {}
  local body_start, body_end
  if has_text then
    local text_lines = vim.split(raw, '\n')
    if #text_lines == 0 then
      text_lines = { '' }
    end
    body_start = #lines + 1
    for _, text in ipairs(text_lines) do
      local formatted, spans = display_text(text)
      table.insert(shown, formatted)
      local body = body_pad .. formatted
      table.insert(lines, body)
      if text ~= '' then
        local brow = #lines
        mark(marks, brow, #body_pad, #body, 'SlackBody')
        mark_mentions(marks, brow, body, #body_pad, spans)
      end
    end
    body_end = #lines
  end

  -- File lines stay outside the editable body, so updating the text does not
  -- send the filename back to Slack.
  local files = require('nvim-slack.ui.files').list(msg)
  for _, file in ipairs(files) do
    local row_text = body_pad .. file.line
    table.insert(lines, row_text)
    mark(marks, #lines, #body_pad, #row_text, 'SlackThread')
  end

  if msg.reactions and #msg.reactions > 0 then
    local emoji_helper = require('nvim-slack.emoji')
    local reaction_line = body_pad
    for _, reaction in ipairs(msg.reactions) do
      reaction_line = reaction_line .. emoji_helper.format_reaction(reaction.name, reaction.count) .. ' '
    end
    table.insert(lines, reaction_line)
    mark(marks, #lines, #body_pad, #reaction_line, 'SlackReaction')
  end

  if opts.show_replies and msg.reply_count and msg.reply_count > 0 then
    local reply = body_pad .. '💬 ' .. msg.reply_count .. ' replies'
    table.insert(lines, reply)
    mark(marks, #lines, #body_pad, #reply, 'SlackThread')
  end

  table.insert(lines, '')
  return body_start, body_end, table.concat(shown, '\n'), files
end

-- Chat-shaped lines for a telescope preview. Marks are { row, start, end, group }.
function M.transcript_lines(messages)
  local lines = {}
  local marks = {}
  local users = require('nvim-slack.api.users')
  for _, msg in ipairs(messages or {}) do
    if type(msg) == 'table' then
      append_message(lines, marks, msg, users, {})
    end
  end
  return lines, marks
end

-- Line number in the channel buffer -> index into state.channels.
-- The window cursor is the selection. There is no separate pointer.
local channel_lines = {}

local function channel_under_cursor()
  local win = state.channels_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return nil
  end
  local index = channel_lines[vim.api.nvim_win_get_cursor(win)[1]]
  if not index then
    return nil
  end
  return state.channels[index], index
end

function M.open_channel_at_cursor()
  local _, index = channel_under_cursor()
  if not index then
    return
  end
  state.channel_cursor = index
  M.open_channel()
end

-- Render channel list
function M.render_channels()
  if not state.channels_buf or not vim.api.nvim_buf_is_valid(state.channels_buf) then
    return
  end

  vim.api.nvim_set_option_value('modifiable', true, { buf = state.channels_buf })

  local lines = {}
  local marks = {}
  channel_lines = {}
  local users = require('nvim-slack.api.users')

  local info = require('nvim-slack.api').get_user_info()
  local workspace_name = info.workspace_label
  if type(workspace_name) ~= 'string' or workspace_name == '' then
    workspace_name = info.team
  end
  local title = ' CHANNELS'
  if type(workspace_name) == 'string' and workspace_name ~= '' then
    title = title .. '  ' .. workspace_name
  end
  table.insert(lines, title)
  mark(marks, #lines, 0, #lines[#lines], 'SlackTitle')
  table.insert(lines, ' ' .. string.rep('─', 28))
  mark(marks, #lines, 0, #lines[#lines], 'SlackRule')

  for i, channel in ipairs(state.channels) do
    local name = row_label(channel, users)
    local prefix = channel.has_unreads and '● ' or '  '
    local line = prefix .. name
    table.insert(lines, line)
    channel_lines[#lines] = i
    local group = (channel.is_im or channel.is_mpim) and 'SlackDm' or 'SlackChannel'
    if channel.has_unreads then
      group = 'SlackUnread'
    end
    mark(marks, #lines, 0, #line, group)
  end

  vim.api.nvim_buf_set_lines(state.channels_buf, 0, -1, false, lines)
  apply_marks(state.channels_buf, 'slack_channels', marks)

  vim.api.nvim_set_option_value('modifiable', false, { buf = state.channels_buf })
end

-- Places in a chat. Same rule as Neovim's jump list: the index is the place
-- on screen, older places sit behind it, newer places sit ahead of it.
-- A jump inside one chat (gg) is its own place. j and k are not.
-- Ctrl-O and Ctrl-I only move the index. Another visit drops the newer ones.
-- The threads dialog is not a chat, so opening it does not store a visit.
local chat_jumps = {}
local chat_jump_at = 0
local chat_jump_restore = false
local chat_jump_quiet = false
local chat_jump_mark = nil
local CHAT_JUMP_LIMIT = 100

local function chat_parent(parent)
  if not parent then
    return nil
  end
  local ts = parent.thread_ts or parent.ts
  if not ts or ts == '' then
    return nil
  end
  return {
    ts = parent.ts or ts,
    thread_ts = ts,
    text = parent.text,
    user = parent.user,
    latest_reply = parent.latest_reply,
  }
end

-- The message under the cursor. focus_ts is only a fallback before the
-- cursor has selected a message, so a later line in the same chat is kept.
local function place_focus()
  local ts = state.selected_message and state.selected_message.ts
  if ts and ts ~= '' then
    return tostring(ts)
  end
  if state.focus_ts and state.focus_ts ~= '' then
    return tostring(state.focus_ts)
  end
  return nil
end

-- Line inside the current message. The buffer is rewritten when the chat
-- changes, so a raw jumplist line number would point at the new chat.
local function cursor_spot()
  local win = state.messages_win
  local buf = state.messages_buf
  if not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(win)
  local line = cursor[1]
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ''
  local rec = state.selected_message
  local header = rec and rec.header_line
  local offset = line - 1
  if header and header >= 1 and header <= line then
    offset = line - header
  end
  return {
    line_offset = offset,
    line_text = text,
    col = cursor[2],
  }
end

local function chat_place()
  local focus_ts = place_focus()
  local spot = cursor_spot()
  if state.view_mode == 'thread' and state.current_channel and state.current_channel.id then
    local parent = chat_parent(state.thread_parent)
    if not parent then
      return nil
    end
    return {
      kind = 'thread',
      channel_id = state.current_channel.id,
      thread_ts = parent.thread_ts,
      channel = state.current_channel,
      parent = parent,
      origin = state.thread_origin,
      focus_ts = focus_ts,
      line_offset = spot and spot.line_offset or nil,
      line_text = spot and spot.line_text or nil,
      col = spot and spot.col or nil,
    }
  end
  if state.view_mode == 'channel' and state.current_channel and state.current_channel.id then
    return {
      kind = 'channel',
      channel_id = state.current_channel.id,
      channel = state.current_channel,
      focus_ts = focus_ts,
      line_offset = spot and spot.line_offset or nil,
      line_text = spot and spot.line_text or nil,
      col = spot and spot.col or nil,
    }
  end
  return nil
end

local function same_chat(a, b)
  if not a or not b or a.kind ~= b.kind or a.channel_id ~= b.channel_id then
    return false
  end
  if a.kind == 'thread' then
    return a.thread_ts == b.thread_ts
  end
  return true
end

-- Same chat at the same line. A second open of that line updates the entry.
-- A different line is a new place.
local function same_spot(a, b)
  if not same_chat(a, b) then
    return false
  end
  if (a.focus_ts or '') ~= (b.focus_ts or '') then
    return false
  end
  if (a.line_offset or 0) ~= (b.line_offset or 0) then
    return false
  end
  if (a.line_text or '') ~= (b.line_text or '') then
    return false
  end
  return true
end

local function push_place(place)
  for i = #chat_jumps, chat_jump_at + 1, -1 do
    chat_jumps[i] = nil
  end
  chat_jumps[#chat_jumps + 1] = place
  chat_jump_at = #chat_jumps
  while #chat_jumps > CHAT_JUMP_LIMIT do
    table.remove(chat_jumps, 1)
    chat_jump_at = chat_jump_at - 1
  end
end

-- The place names the message under the cursor. CursorMoved selects that
-- message in a real session. This timer also runs when CursorMoved does not,
-- and it leaves follow_bottom alone so a refresh can still stay at the bottom.
local function sync_place_message()
  if state.rendering or state.restoring or not message_covering then
    return
  end
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local line = vim.api.nvim_win_get_cursor(win)[1]
  local best, best_line = message_covering(line)
  if not best or best == state.selected_message then
    return
  end
  state.selected_message = best
  if best_line then
    state.message_cursor = best_line
  end
end

remember_chat = function()
  if chat_jump_restore then
    return
  end
  sync_place_message()
  local place = chat_place()
  if not place then
    return
  end
  if chat_jump_at >= 1 and same_spot(chat_jumps[chat_jump_at], place) then
    chat_jumps[chat_jump_at] = place
    return
  end
  push_place(place)
end

-- Neovim decides which motions are jumps. gg changes this mark. j does not.
local function jumplist_mark(win)
  local ok, result = pcall(vim.fn.getjumplist, win)
  if not ok or type(result) ~= 'table' or type(result[1]) ~= 'table' then
    return ''
  end
  local list = result[1]
  local parts = { tostring(result[2]), tostring(#list) }
  for _, item in ipairs(list) do
    parts[#parts + 1] = tostring(item.bufnr) .. ':' .. tostring(item.lnum) .. ':' .. tostring(item.col)
  end
  return table.concat(parts, ',')
end

local function capture_jump_mark()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  chat_jump_mark = jumplist_mark(win)
end

note_motion = function()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local mark = jumplist_mark(win)
  if chat_jump_quiet or state.rendering or state.restoring or chat_jump_restore then
    chat_jump_mark = mark
    return
  end
  local jumped = chat_jump_mark ~= nil and mark ~= chat_jump_mark
  chat_jump_mark = mark
  sync_place_message()
  local place = chat_place()
  if not place then
    return
  end
  if chat_jump_at < 1 then
    push_place(place)
    return
  end
  local current = chat_jumps[chat_jump_at]
  if not same_chat(current, place) then
    return
  end
  if jumped and not same_spot(current, place) then
    push_place(place)
    return
  end
  chat_jumps[chat_jump_at] = place
end

-- CursorMoved does not run inside a headless script, so a short timer samples
-- the same jumplist Neovim already updated. Interactive CursorMoved uses this
-- function too. A second sample of the same spot does not add a place.
local motion_timer
watch_cursor_jumps = function()
  if motion_timer then
    return
  end
  motion_timer = vim.uv.new_timer()
  motion_timer:start(40, 40, function()
    vim.schedule(note_motion)
  end)
end

local function stop_cursor_jumps()
  if not motion_timer then
    return
  end
  motion_timer:stop()
  motion_timer:close()
  motion_timer = nil
end

-- n can land on the chat you just left. Step back so Ctrl-I can open it
-- again, instead of storing that return as a new visit.
local function step_back_chat()
  if chat_jump_restore then
    return
  end
  local place = chat_place()
  if not place then
    return
  end
  if chat_jump_at >= 2 and same_chat(chat_jumps[chat_jump_at - 1], place) then
    chat_jump_at = chat_jump_at - 1
    chat_jumps[chat_jump_at] = place
    return
  end
  remember_chat()
end

-- A restored place names a line. An ordinary open does not, and stays at the bottom.
local function saved_place(opts)
  if type(opts) ~= 'table' then
    return false
  end
  if opts.focus_ts ~= nil and opts.focus_ts ~= '' then
    return true
  end
  if opts.line_offset ~= nil then
    return true
  end
  return false
end

local function hold_focus(opts)
  if not saved_place(opts) then
    return
  end
  state.follow_bottom = false
  if opts.focus_ts ~= nil and opts.focus_ts ~= '' then
    state.focus_ts = tostring(opts.focus_ts)
  end
end

local function with_place(opts, paint)
  opts = type(opts) == 'table' and opts or {}
  paint.focus_ts = paint.focus_ts or opts.focus_ts
  paint.line_offset = opts.line_offset
  paint.line_text = opts.line_text
  paint.col = opts.col
  return paint
end

local function activate_channel(channel, opts)
  state.current_channel = channel
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_messages = {}
  state.thread_ts = nil
  state.is_thread_reply = false
  state.selected_message = nil
  state.focus_ts = nil
  state.follow_bottom = true
  hold_focus(opts)
  M.refresh_messages(opts)
  M.update_location_bar()
end

local function activate_thread(channel, parent, origin, opts)
  state.current_channel = channel
  state.thread_origin = origin or 'channel'
  state.thread_parent = parent
  state.thread_messages = {}
  state.thread_ts = nil
  state.is_thread_reply = false
  state.selected_message = nil
  state.focus_ts = nil
  state.follow_bottom = true
  state.mark_thread_on_load = true
  state.view_mode = 'thread'
  local refresh = { force = true }
  if type(opts) == 'table' then
    refresh.oldest = opts.oldest
    refresh.latest = opts.latest
    refresh.inclusive = opts.inclusive
    refresh.limit = opts.limit
    refresh.focus_ts = opts.focus_ts
    refresh.line_offset = opts.line_offset
    refresh.line_text = opts.line_text
    refresh.col = opts.col
    hold_focus(opts)
  end
  M.refresh_thread(refresh)
end

local function search_channel(match)
  local raw = type(match.channel) == 'table' and match.channel or {}
  local id = raw.id or match.channel_id
  if type(id) ~= 'string' or id == '' then
    return nil
  end
  for _, item in ipairs(state.channels or {}) do
    if item.id == id then
      return item
    end
  end
  return {
    id = id,
    name = raw.name,
    is_im = raw.is_im,
    is_mpim = raw.is_mpim,
    is_channel = raw.is_channel,
    user = raw.user,
  }
end

-- A reply carries a parent timestamp that is not its own. The permalink is
-- the same fact when Slack omits thread_ts.
local function search_reply_parent(match)
  local ts = match.ts and tostring(match.ts) or ''
  local thread_ts = match.thread_ts and tostring(match.thread_ts) or ''
  if thread_ts ~= '' and thread_ts ~= ts then
    return thread_ts
  end
  local link = type(match.permalink) == 'string' and match.permalink or ''
  local from_link = link:match('[?&]thread_ts=([%d%.]+)')
  if from_link and from_link ~= ts then
    return from_link
  end
end

-- Enter on a Slack archive link. The cursor may sit on the indent when the
-- line is only that link. A link into a thread opens the thread on that
-- reply and keeps the messages sent after it.
function M.open_link_at_cursor()
  local win = state.messages_win
  local buf = state.messages_buf
  if not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(win)
  local row = vim.api.nvim_buf_get_lines(buf, cursor[1] - 1, cursor[1], false)[1] or ''
  local link = require('nvim-slack.utils').slack_message_link(row, cursor[2] + 1)
  if not link then
    return false
  end
  M.open_search_hit({
    channel = { id = link.channel_id },
    ts = link.ts,
    thread_ts = link.thread_ts,
  })
  return true
end

function M.open_search_hit(match)
  if type(match) ~= 'table' then
    return
  end
  local channel = search_channel(match)
  if not channel then
    vim.notify('That message is not in a chat', vim.log.levels.WARN)
    return
  end
  M.stop_thread_scan()
  -- The place being left is whatever line the cursor is on. The visit below
  -- is the message that was opened. Both sit on the same list as any jump.
  M.sync_selected_message()
  note_motion()
  remember_chat()
  local ts = match.ts and tostring(match.ts) or nil
  local parent_ts = search_reply_parent(match)
  if parent_ts then
    local origin = state.view_mode == 'threads' and 'threads' or 'channel'
    -- Load the thread from its start through the replies after this one,
    -- then put the cursor on the match. A single timestamp window would
    -- hide everything sent later.
    activate_thread(channel, {
      ts = parent_ts,
      thread_ts = parent_ts,
    }, origin, {
      force = true,
      focus_ts = ts,
    })
  else
    -- Load the latest history, and older pages until this message is
    -- included, then put the cursor on it. Stopping at its timestamp hides
    -- every message sent after it.
    activate_channel(channel, { force = true, focus_ts = ts })
  end
  remember_chat()
end

local function show_chat(place)
  M.stop_thread_scan()
  local opts = {
    focus_ts = place.focus_ts,
    line_offset = place.line_offset,
    line_text = place.line_text,
    col = place.col,
  }
  if place.kind == 'channel' and place.channel then
    local channel = place.channel
    for i, item in ipairs(state.channels or {}) do
      if item.id == place.channel_id then
        channel = item
        state.channel_cursor = i
        break
      end
    end
    activate_channel(channel, opts)
    return true
  end
  if place.kind == 'thread' and place.channel and place.parent then
    local channel = place.channel
    for _, item in ipairs(state.channels or {}) do
      if item.id == place.channel_id then
        channel = item
        break
      end
    end
    activate_thread(channel, place.parent, place.origin, opts)
    return true
  end
  return false
end

function M.jump_chat(delta)
  if type(delta) ~= 'number' or delta == 0 or chat_jump_at < 1 then
    return
  end
  if M.message_dirty() then
    vim.notify('Finish editing your message first', vim.log.levels.WARN)
    return
  end
  local target = chat_jump_at + delta
  if target < 1 then
    target = 1
  end
  if target > #chat_jumps then
    target = #chat_jumps
  end
  if target == chat_jump_at then
    return
  end
  chat_jump_restore = true
  local shown = show_chat(chat_jumps[target])
  chat_jump_restore = false
  if shown then
    chat_jump_at = target
  end
end

-- Open selected channel
function M.open_channel()
  if state.channel_cursor < 1 or state.channel_cursor > #state.channels then
    return
  end

  -- Commit a jump in this chat before the buffer is replaced.
  note_motion()
  activate_channel(state.channels[state.channel_cursor])
  remember_chat()
end

-- Refresh messages for current channel.
local function edit_ns()
  return vim.api.nvim_create_namespace('slack_edit')
end

local function extmark_pos(id, details)
  local buf = state.messages_buf
  if not buf or not id or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local ok, pos = pcall(vim.api.nvim_buf_get_extmark_by_id, buf, edit_ns(), id, details and { details = true } or {})
  if not ok or type(pos) ~= 'table' or pos[1] == nil then
    return nil
  end
  return pos
end

-- 0-based start inclusive, 0-based end exclusive.
local function body_bounds(rec)
  local pos = extmark_pos(rec and rec.body_mark, true)
  if not pos or not pos[3] or pos[3].end_row == nil then
    return nil
  end
  return pos[1], pos[3].end_row
end

local function body_text(rec)
  local start_row, end_row = body_bounds(rec)
  if not start_row then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(state.messages_buf, start_row, end_row, false)
  local _, body_pad = indent_pads()
  local parts = {}
  for _, line in ipairs(lines) do
    table.insert(parts, strip_indent(line, body_pad))
  end
  return table.concat(parts, '\n')
end

function M.message_dirty()
  for _, rec in ipairs(state.message_records or {}) do
    if rec.mine and rec.body_mark then
      local text = body_text(rec)
      if text and text ~= rec.display then
        return true
      end
    end
  end
  return false
end

local function remember_message(msg, header_line, body_start, body_end, display, files)
  local me = require('nvim-slack.api').get_user_info().user_id
  local rec = {
    ts = msg.ts,
    user = msg.user,
    text = msg.text,
    display = display,
    mine = me ~= nil and msg.user == me,
    header_line = header_line,
    body_start = body_start,
    body_end = body_end,
    files = files,
    reactions = msg.reactions,
    thread_ts = msg.thread_ts,
    reply_count = msg.reply_count,
  }
  table.insert(state.message_records, rec)
  state.message_timestamps[header_line] = rec
end

-- 0-based start inclusive, exclusive end. Saved so a rejected edit can put the
-- marks back after the live ones have moved.
local function body_range(rec)
  if rec.saved_body then
    return rec.saved_body[1], rec.saved_body[2]
  end
  if rec.mine and rec.body_start and rec.body_end then
    return rec.body_start - 1, rec.body_end
  end
end

local function header_row_of(rec)
  if rec.header_row then
    return rec.header_row
  end
  return rec.header_line - 1
end

local function place_edit_marks(buf)
  local ns = edit_ns()
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  state.edit_lock = {}
  local editable = {}
  local line_count = vim.api.nvim_buf_line_count(buf)
  for _, rec in ipairs(state.message_records or {}) do
    local header = header_row_of(rec)
    if header >= 0 and header < line_count then
      rec.header_mark = vim.api.nvim_buf_set_extmark(buf, ns, header, 0, {})
    end
    local start_row, end_row = body_range(rec)
    if rec.mine and start_row and end_row and start_row >= 0 and start_row < line_count then
      end_row = math.min(end_row, line_count)
      -- The start stays on the first body line when that line is replaced.
      -- The end follows a new line opened below the last body line.
      local ok, id = pcall(vim.api.nvim_buf_set_extmark, buf, ns, start_row, 0, {
        right_gravity = false,
        end_row = end_row,
        end_col = 0,
        end_right_gravity = true,
      })
      if ok then
        rec.body_mark = id
        for row = start_row + 1, end_row do
          editable[row] = true
        end
      end
    end
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, text in ipairs(lines) do
    if not editable[i] then
      local id = vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { right_gravity = true })
      state.edit_lock[id] = text
    end
  end
end

local function capture_color_marks(buf)
  local ns = vim.api.nvim_create_namespace('slack_messages')
  local saved = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    local details = mark[4] or {}
    saved[#saved + 1] = {
      mark[2] + 1,
      mark[3],
      details.end_col,
      details.hl_group,
      details.line_hl_group,
    }
  end
  state.good_marks = saved
end

local function capture_edit_state()
  local buf = state.messages_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  state.good_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  capture_color_marks(buf)
  for _, rec in ipairs(state.message_records or {}) do
    local pos = extmark_pos(rec.header_mark, false)
    if pos then
      rec.header_row = pos[1]
    end
    if rec.mine and rec.body_mark then
      local start_row, end_row = body_bounds(rec)
      if start_row then
        rec.saved_body = { start_row, end_row }
      end
    end
  end
end

local function restore_message_snapshot()
  local buf = state.messages_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) or not state.good_lines then
    return
  end
  state.restoring = true
  vim.api.nvim_set_option_value('modifiable', true, { buf = buf })
  local win = state.messages_win
  local cursor = nil
  if win and vim.api.nvim_win_is_valid(win) then
    cursor = vim.api.nvim_win_get_cursor(win)
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, state.good_lines)
  place_edit_marks(buf)
  if state.good_marks then
    apply_marks(buf, 'slack_messages', state.good_marks)
  end
  if cursor and win and vim.api.nvim_win_is_valid(win) then
    local count = vim.api.nvim_buf_line_count(buf)
    local line = math.max(1, math.min(cursor[1], count))
    local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ''
    local col = math.min(cursor[2], #text)
    pcall(vim.api.nvim_win_set_cursor, win, { line, col })
  end
  state.restoring = false
  M.sync_selected_message()
end

local function anchor_messages(buf)
  for _, rec in ipairs(state.message_records or {}) do
    rec.header_row = rec.header_line - 1
    rec.saved_body = nil
    if rec.mine and rec.body_start and rec.body_end then
      rec.saved_body = { rec.body_start - 1, rec.body_end }
    end
  end
  place_edit_marks(buf)
  capture_edit_state()
end

local function record_header(rec)
  local pos = extmark_pos(rec.header_mark, false)
  if pos then
    return pos[1] + 1
  end
  return rec.header_line
end

-- The message whose header is the greatest line at or above this row.
message_covering = function(line)
  local best_line = nil
  local best = nil
  for _, info in ipairs(state.message_records or {}) do
    local start_line = record_header(info)
    if start_line and start_line <= line and (not best_line or start_line > best_line) then
      best_line = start_line
      best = info
    end
  end
  return best, best_line
end

local function own_body_at(line)
  for _, rec in ipairs(state.message_records or {}) do
    if rec.mine then
      local start_row, end_row = body_bounds(rec)
      if start_row and line >= start_row + 1 and line <= end_row then
        return rec
      end
    end
  end
end

function M.begin_message_edit(how)
  if state.view_mode == 'threads' then
    return
  end
  M.sync_selected_message()
  local rec = state.selected_message
  if not rec or not rec.mine or not rec.body_mark then
    M.focus_input()
    return
  end
  local start_row, end_row = body_bounds(rec)
  local win = state.messages_win
  if not start_row or not win or not vim.api.nvim_win_is_valid(win) then
    M.focus_input()
    return
  end
  local buf = state.messages_buf
  vim.api.nvim_set_option_value('modifiable', true, { buf = buf })
  local cur = vim.api.nvim_win_get_cursor(win)
  local first = start_row + 1
  local last = math.max(first, end_row)
  local function place(line, col)
    local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ''
    vim.api.nvim_win_set_cursor(win, { line, math.min(col, #text) })
  end
  local _, body_pad = indent_pads()
  if cur[1] < first or cur[1] > last then
    place(first, #body_pad)
  elseif how == 'I' then
    place(cur[1], #body_pad)
  end
  if how == 'a' then
    vim.cmd('normal! a')
  elseif how == 'A' or how == 'insert' then
    vim.cmd('startinsert!')
  elseif how == 'o' then
    vim.cmd('normal! o')
  elseif how == 'O' then
    vim.cmd('normal! O')
  else
    vim.cmd('startinsert')
  end
end

function M.guard_message_edits()
  if state.rendering or state.restoring or state.view_mode == 'threads' or not state.edit_lock then
    return
  end
  local buf = state.messages_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  for id, expected in pairs(state.edit_lock) do
    local pos = extmark_pos(id, false)
    local line = pos and vim.api.nvim_buf_get_lines(buf, pos[1], pos[1] + 1, false)[1]
    if line ~= expected then
      -- Undo does not restore this change: it is still the open undo block.
      restore_message_snapshot()
      vim.notify('You can only edit your own messages', vim.log.levels.WARN)
      return
    end
  end
  capture_edit_state()
end

-- Saves the signed-in user's message when its text changed. Returns false
-- when there is nothing to update, so Enter can still open the thread.
function M.save_message_edit()
  M.sync_selected_message()
  local rec = state.selected_message
  if not rec or not rec.mine or not rec.body_mark then
    return false
  end
  local text = body_text(rec)
  if not text or text == rec.display then
    return false
  end
  local channel = state.current_channel and state.current_channel.id
  if not channel or not rec.ts then
    return false
  end
  local ts = rec.ts
  require('nvim-slack.api.chat').update(channel, ts, text, function(_, error)
    if error then
      vim.notify('Failed to update message: ' .. error, vim.log.levels.ERROR)
      return
    end
    local list = state.view_mode == 'thread' and state.thread_messages or state.messages
    for _, msg in ipairs(list or {}) do
      if msg.ts == ts then
        msg.text = text
      end
    end
    if state.view_mode == 'thread' and state.thread_parent then
      M.refresh_thread({ force = true })
    else
      M.refresh_messages({ force = true })
    end
  end)
  return true
end

-- A later call skips the history request and the buffer rebuild when the
-- newest loaded timestamp is unchanged. Pass force to fetch again.
-- :e on any Slack pane. Same fetch as r: the open thread, or the channel.
function M.reload_chat()
  local reload = { force = true, focus_ts = state.focus_ts }
  if state.view_mode == 'thread' and state.thread_parent then
    M.refresh_thread(reload)
  else
    M.refresh_messages(reload)
  end
end

-- Pages walked so a search hit older than the newest page still comes back
-- with every message sent after it. A busy channel does not load forever.
local SEARCH_HISTORY_PAGES = 20
local SEARCH_THREAD_PAGES = 30

local function message_ts(msg)
  if type(msg) ~= 'table' or msg.ts == nil or msg.ts == '' then
    return nil
  end
  return tostring(msg.ts)
end

local function list_has_ts(list, ts)
  for _, msg in ipairs(list) do
    if message_ts(msg) == ts then
      return true
    end
  end
  return false
end

-- History pages arrive newest first. Turn the whole walk oldest first.
local function chronological(newest_first)
  local out = {}
  local seen = {}
  for i = #newest_first, 1, -1 do
    local msg = newest_first[i]
    local ts = message_ts(msg)
    if not ts or not seen[ts] then
      if ts then
        seen[ts] = true
      end
      out[#out + 1] = msg
    end
  end
  return out
end

-- The first replies page is the parent plus the newest replies. The next
-- cursor page is older replies, still oldest-first inside the page. Appending
-- those pages leaves the older replies under the newest message.
local function ordered_messages(list)
  local out = {}
  local seen = {}
  for _, msg in ipairs(list or {}) do
    local ts = message_ts(msg)
    if not ts or not seen[ts] then
      if ts then
        seen[ts] = true
      end
      out[#out + 1] = msg
    end
  end
  table.sort(out, function(a, b)
    return (tonumber(message_ts(a)) or 0) < (tonumber(message_ts(b)) or 0)
  end)
  return out
end

local function focus_of(opts)
  if type(opts) ~= 'table' or opts.focus_ts == nil or opts.focus_ts == '' then
    return nil
  end
  return tostring(opts.focus_ts)
end

local function show_history(channel_id, messages, opts)
  if M.message_dirty() and not opts.force then
    return
  end
  state.fresh_history[channel_id] = newest_ts(messages)
  state.messages = messages
  state.loaded_channel_id = channel_id
  if state.view_mode == 'threads' then
    return
  end
  M.render_messages(with_place(opts, {
    ignore_edits = opts.force,
    scroll_bottom = opts.scroll_bottom,
    focus_ts = opts.focus_ts,
  }))
end

local function show_thread(key, thread_ts, messages, opts)
  if M.message_dirty() and not opts.force then
    return
  end
  state.fresh_thread[key] = newest_ts(messages)
  state.thread_messages = messages
  state.loaded_thread_key = key
  state.view_mode = 'thread'
  -- The first reply row is the parent. A search hit only knew the reply.
  local first = messages[1]
  if type(first) == 'table' and state.thread_parent and tostring(first.ts) == tostring(thread_ts) then
    state.thread_parent.text = first.text
    state.thread_parent.user = first.user
  end
  if state.mark_thread_on_load then
    state.mark_thread_on_load = false
    require('nvim-slack.ui.threads').mark_read(state.current_channel.id, thread_ts, newest_ts(messages) or thread_ts)
  end
  M.render_thread(with_place(opts, {
    ignore_edits = opts.force,
    scroll_bottom = opts.scroll_bottom,
    focus_ts = opts.focus_ts,
  }))
end

function M.refresh_messages(opts)
  opts = opts or {}
  if not state.current_channel then
    return
  end

  local channel_id = state.current_channel.id
  local known = state.fresh_history[channel_id]
  local already_shown = state.buffer_view == 'channel' and state.buffer_channel_id == channel_id
  if M.message_dirty() and not opts.force then
    return
  end
  local focus = focus_of(opts)
  local placed = saved_place(opts)
  -- Back from a link, or Ctrl-O to a line already loaded: scroll to that line.
  if focus and not opts.force and state.loaded_channel_id == channel_id and list_has_ts(state.messages, focus) then
    M.render_messages(with_place(opts, { ignore_edits = true, focus_ts = focus }))
    return
  end
  if not opts.force and placed and already_shown and known ~= nil then
    M.render_messages(with_place(opts, { ignore_edits = true }))
    return
  end
  if not opts.force and not placed and already_shown and known ~= nil then
    -- The open cleared the selection, but the lines did not change. Put the
    -- message back so a second open of this chat is the same place.
    M.sync_selected_message()
    return
  end

  -- Buffer was recreated, but this channel's messages are already loaded.
  if not opts.force and not placed and known ~= nil and state.loaded_channel_id == channel_id then
    M.render_messages()
    return
  end

  local conversations = require('nvim-slack.api.conversations')
  if focus then
    local collected = {}
    local seen = {}
    local function step(query, n)
      local request = { limit = opts.limit or 100 }
      if type(query) == 'table' then
        request.cursor = query.cursor
        request.latest = query.latest
      end
      conversations.history_page(channel_id, function(messages, error, info)
        if not messages then
          if #collected == 0 then
            vim.notify('Failed to load messages: ' .. tostring(error), vim.log.levels.ERROR)
            return
          end
        else
          for _, msg in ipairs(messages) do
            collected[#collected + 1] = msg
          end
        end
        if list_has_ts(collected, focus) or n >= SEARCH_HISTORY_PAGES or not info or not info.has_more then
          show_history(channel_id, chronological(collected), opts)
          return
        end
        local cursor = info.cursor
        if type(cursor) == 'string' and cursor ~= '' and not seen[cursor] then
          seen[cursor] = true
          step({ cursor = cursor }, n + 1)
          return
        end
        local oldest = messages and messages[#messages]
        local oldest_ts = message_ts(oldest)
        if oldest_ts and not seen['latest:' .. oldest_ts] then
          seen['latest:' .. oldest_ts] = true
          step({ latest = oldest_ts }, n + 1)
          return
        end
        show_history(channel_id, chronological(collected), opts)
      end, request)
    end
    step(nil, 1)
    return
  end

  conversations.history(channel_id, function(messages, error)
    if not messages then
      vim.notify('Failed to load messages: ' .. tostring(error), vim.log.levels.ERROR)
      return
    end

    show_history(channel_id, messages, opts)
  end, {
    latest = opts.latest,
    oldest = opts.oldest,
    inclusive = opts.inclusive,
    limit = opts.limit,
  })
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
  if M.message_dirty() and not opts.force then
    return
  end
  local focus = focus_of(opts)
  local placed = saved_place(opts)
  if focus and not opts.force and state.loaded_thread_key == key and list_has_ts(state.thread_messages, focus) then
    state.view_mode = 'thread'
    M.render_thread(with_place(opts, { ignore_edits = true, focus_ts = focus }))
    return
  end
  if not opts.force and placed and already_shown and known ~= nil then
    state.view_mode = 'thread'
    M.render_thread(with_place(opts, { ignore_edits = true }))
    return
  end
  if not opts.force and not placed and already_shown and known ~= nil then
    M.sync_selected_message()
    return
  end

  if not opts.force and not placed and known ~= nil and state.loaded_thread_key == key then
    state.view_mode = 'thread'
    M.render_thread()
    return
  end

  local conversations = require('nvim-slack.api.conversations')
  if focus then
    local collected = {}
    local seen_ts = {}
    local seen_cursor = {}
    local function step(cursor, n)
      conversations.replies(state.current_channel.id, thread_ts, function(messages, error, info)
        if not messages then
          if #collected == 0 then
            vim.notify('Failed to load thread: ' .. tostring(error), vim.log.levels.ERROR)
            return
          end
        else
          for _, msg in ipairs(messages) do
            local ts = message_ts(msg)
            if not ts or not seen_ts[ts] then
              if ts then
                seen_ts[ts] = true
              end
              collected[#collected + 1] = msg
            end
          end
        end
        local next_cursor = info and info.cursor
        if info and info.has_more and n < SEARCH_THREAD_PAGES and type(next_cursor) == 'string' and next_cursor ~= '' and not seen_cursor[next_cursor] then
          seen_cursor[next_cursor] = true
          step(next_cursor, n + 1)
          return
        end
        show_thread(key, thread_ts, ordered_messages(collected), opts)
      end, {
        limit = opts.limit or 100,
        cursor = cursor,
      })
    end
    step(nil, 1)
    return
  end

  conversations.replies(state.current_channel.id, thread_ts, function(messages, error)
    if not messages then
      vim.notify('Failed to load thread: ' .. tostring(error), vim.log.levels.ERROR)
      return
    end

    show_thread(key, thread_ts, messages, opts)
  end, {
    latest = opts.latest,
    oldest = opts.oldest,
    inclusive = opts.inclusive,
    limit = opts.limit,
  })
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
  -- The cursor is the only marker. Clear a bar left by an older render.
  local ns = vim.api.nvim_create_namespace('slack_selection')
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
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
  local best, best_line = message_covering(line)
  state.selected_message = best
  if best_line then
    state.message_cursor = best_line
  end
  local in_own_body = own_body_at(line) ~= nil
  vim.api.nvim_set_option_value('modifiable', in_own_body, { buf = state.messages_buf })
  local last = vim.api.nvim_buf_line_count(state.messages_buf)
  state.follow_bottom = line >= last
  M.highlight_selected_message()
end

-- Join/leave notices stay hidden. A shared file is a normal message with an
-- empty body, or an older file_share subtype.
local function visible_message(msg)
  if type(msg) ~= 'table' or msg.type ~= 'message' or msg.hidden then
    return false
  end
  if not msg.subtype or msg.subtype == 'file_share' then
    return true
  end
  return type(msg.files) == 'table' and #msg.files > 0
end

-- File rows use the body indent and are not part of the editable body.
local function file_on_line(row)
  if type(row) ~= 'number' or row < 1 then
    return nil
  end
  local rec = message_covering(row)
  local buf = state.messages_buf
  if not rec or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local text = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ''
  local _, body_pad = indent_pads()
  text = strip_indent(text, body_pad)
  for _, item in ipairs(rec.files or {}) do
    if text == item.line then
      return item
    end
  end
end

-- Downloads each file line in the inclusive range. Other lines are skipped.
-- Returns true when at least one file line was in the range.
function M.download_files_in_range(line_a, line_b, opts)
  if type(line_a) ~= 'number' or type(line_b) ~= 'number' then
    return false
  end
  local first = math.min(line_a, line_b)
  local last = math.max(line_a, line_b)
  local found = false
  local files_ui = require('nvim-slack.ui.files')
  for row = first, last do
    local file = file_on_line(row)
    if file then
      found = true
      files_ui.download(file, opts)
    end
  end
  return found
end

-- Downloads the file on the cursor line only. Returns false when that line
-- is not a file, so Enter can still save the message or open the thread.
function M.download_message_file(opts)
  M.sync_selected_message()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local row = vim.api.nvim_win_get_cursor(win)[1]
  return M.download_files_in_range(row, row, opts)
end

local preview_win

local function close_file_preview()
  if preview_win and vim.api.nvim_win_is_valid(preview_win) then
    vim.api.nvim_win_close(preview_win, true)
  end
  preview_win = nil
end

local function notify_preview_unavailable()
  vim.notify(
    'Image preview is unavailable without snacks.nvim. Enter still downloads the file.',
    vim.log.levels.WARN
  )
end

-- A scratch float. snacks draws into it. A terminal that cannot show images
-- stays inside snacks and does not touch the chat.
local function open_file_preview(path, kind)
  local files_ui = require('nvim-slack.ui.files')
  local image = files_ui.image_module()
  if not image then
    notify_preview_unavailable()
    return
  end
  close_file_preview()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = buf })
  vim.api.nvim_set_option_value('modifiable', true, { buf = buf })
  pcall(vim.api.nvim_buf_set_name, buf, path)
  local filename = vim.fn.fnamemodify(path, ':t')
  if kind == 'document' then
    local lines = { '' }
    local read_ok, read = pcall(vim.fn.readfile, path)
    if read_ok and type(read) == 'table' and #read > 0 then
      lines = read
    end
    if not pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines) then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '' })
    end
    local ft = files_ui.preview_filetype(filename)
    if ft then
      vim.api.nvim_set_option_value('filetype', ft, { buf = buf })
    end
  end
  local width = math.max(20, math.min(80, vim.o.columns - 4))
  local height = math.max(6, math.min(28, vim.o.lines - 6))
  local row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
  local col = math.max(0, math.floor((vim.o.columns - width) / 2))
  local opened, win = pcall(vim.api.nvim_open_win, buf, true, {
    relative = 'editor',
    width = width,
    height = height,
    row = row,
    col = col,
    style = 'minimal',
    border = 'rounded',
    title = ' ' .. filename .. ' ',
    title_pos = 'center',
    focusable = true,
    zindex = 80,
  })
  if not opened or not win then
    vim.notify('Could not open a preview for ' .. filename, vim.log.levels.ERROR)
    return
  end
  preview_win = win
  local attached = pcall(function()
    if kind == 'document' then
      image.doc.attach(buf)
    else
      image.buf.attach(buf, { src = path })
    end
  end)
  -- snacks may bind q on the image buffer. This viewer closes with Escape.
  pcall(vim.keymap.del, 'n', 'q', { buffer = buf })
  vim.keymap.set('n', '<Esc>', close_file_preview, { buffer = buf, silent = true, nowait = true })
  if not attached then
    notify_preview_unavailable()
  end
end

-- K on a file line. A plain text line does nothing. Zip and other types are
-- refused before any download. snacks is not required for the chat to load.
function M.preview_message_file()
  if state.view_mode == 'threads' then
    return false
  end
  M.sync_selected_message()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local file = file_on_line(row)
  if not file then
    return false
  end
  local files_ui = require('nvim-slack.ui.files')
  local kind = files_ui.preview_kind(file.name)
  if not kind then
    vim.notify(
      'No preview for ' .. tostring(file.name or 'this file') .. '. Enter still downloads it.',
      vim.log.levels.WARN
    )
    return true
  end
  if not files_ui.image_module() then
    notify_preview_unavailable()
    return true
  end
  if file.external then
    local link = file.permalink or file.url_private or file.name or 'file'
    link = tostring(link):gsub('%?.*', '')
    vim.notify('External file, not previewed: ' .. link, vim.log.levels.WARN)
    return true
  end
  files_ui.ensure_preview(file, function(saved)
    if saved then
      open_file_preview(saved, kind)
    end
  end)
  return true
end

-- Put the cursor back on the line a jump stored. The message timestamp finds
-- the block after a redraw; the offset finds the line inside that block.
local function restore_saved_line(opts)
  local win = state.messages_win
  local buf = state.messages_buf
  if not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local count = vim.api.nvim_buf_line_count(buf)
  if count < 1 then
    return
  end
  local start_line = 1
  local end_line = count
  if opts.focus_ts and opts.focus_ts ~= '' then
    local want = tostring(opts.focus_ts)
    local header = nil
    for _, rec in ipairs(state.message_records or {}) do
      if rec.header_line and tostring(rec.ts) == want then
        header = rec.header_line
        break
      end
    end
    if header then
      start_line = header
      local next_header = nil
      for _, rec in ipairs(state.message_records or {}) do
        if rec.header_line and rec.header_line > header and (not next_header or rec.header_line < next_header) then
          next_header = rec.header_line
        end
      end
      if next_header then
        end_line = next_header - 1
      end
    end
  end
  local line = start_line + (opts.line_offset or 0)
  if line < 1 then
    line = 1
  end
  if line > count then
    line = count
  end
  local wanted = opts.line_text
  if type(wanted) == 'string' and wanted ~= '' then
    local got = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ''
    if got ~= wanted then
      local found = nil
      for i = start_line, math.min(end_line, count) do
        local row = vim.api.nvim_buf_get_lines(buf, i - 1, i, false)[1] or ''
        if row == wanted then
          found = i
          break
        end
      end
      if not found then
        for i = 1, count do
          local row = vim.api.nvim_buf_get_lines(buf, i - 1, i, false)[1] or ''
          if row == wanted then
            found = i
            break
          end
        end
      end
      if found then
        line = found
      end
    end
  end
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ''
  local col = opts.col or 0
  if col < 0 or col > #text then
    col = math.max(0, math.min(#text, col))
  end
  pcall(vim.api.nvim_win_set_cursor, win, { line, col })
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
  if M.message_dirty() and not opts.ignore_edits then
    return
  end

  local saved = saved_message_view()
  state.rendering = true
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })

  local lines = {}
  local marks = {}
  local users = require('nvim-slack.api.users')
  state.message_timestamps = {}
  state.message_records = {}

  -- The channel and thread stay in the window bar, so this buffer can scroll
  -- without losing the place.
  M.update_location_bar()

  -- Messages
  for _, msg in ipairs(state.messages) do
    if visible_message(msg) then
      local message_start_line = #lines + 1
      local body_start, body_end, display, files = append_message(lines, marks, msg, users, {
        show_replies = true,
      })
      remember_message(msg, message_start_line, body_start, body_end, display, files)
    end
  end

  if #lines == 0 then
    lines = { '' }
  end
  vim.api.nvim_buf_set_lines(state.messages_buf, 0, -1, false, lines)
  anchor_messages(state.messages_buf)
  vim.api.nvim_set_option_value('modifiable', false, { buf = state.messages_buf })
  apply_marks(state.messages_buf, 'slack_messages', marks)
  capture_color_marks(state.messages_buf)

  state.buffer_view = 'channel'
  state.buffer_channel_id = state.current_channel and state.current_channel.id or nil
  state.buffer_thread_key = nil
  state.rendering = false
  M.highlight_selected_message()

  chat_jump_quiet = true
  if opts.view then
    restore_message_view(opts.view)
  elseif saved_place(opts) then
    state.follow_bottom = false
    if opts.focus_ts and opts.focus_ts ~= '' then
      M.scroll_to_ts(opts.focus_ts)
    end
    if opts.line_offset ~= nil or (type(opts.line_text) == 'string' and opts.line_text ~= '') then
      restore_saved_line(opts)
    end
  elseif opts.preserve_view then
    restore_message_view(saved)
  elseif opts.scroll_bottom or state.follow_bottom ~= false then
    -- A message you just sent should be on screen even if the cursor was
    -- reading higher up in a full pane.
    if opts.scroll_bottom then
      state.follow_bottom = true
    end
    M.scroll_messages_bottom()
  else
    restore_message_view(saved)
  end
  M.sync_selected_message()
  chat_jump_quiet = false
  capture_jump_mark()
  M.resolve_missing_mentions()
end

-- Navigation functions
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
  local buf = state.messages_buf
  if not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  if line_count < 1 then
    return
  end
  -- Column at the end of the line so a wrapped last row is in the window,
  -- including when the composer is the current window.
  local text = vim.api.nvim_buf_get_lines(buf, line_count - 1, line_count, false)[1] or ''
  pcall(vim.api.nvim_win_set_cursor, win, { line_count, #text })
end

-- Put a search hit on screen. Messages after it stay in the buffer.
function M.scroll_to_ts(ts)
  local want = tostring(ts or '')
  local win = state.messages_win
  local buf = state.messages_buf
  if want == '' or not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    M.scroll_messages_bottom()
    return
  end
  local line
  for _, rec in ipairs(state.message_records or {}) do
    if tostring(rec.ts) == want and rec.header_line then
      line = rec.header_line
      break
    end
  end
  if not line then
    M.scroll_messages_bottom()
    return
  end
  local count = vim.api.nvim_buf_line_count(buf)
  line = math.max(1, math.min(count, line))
  pcall(vim.api.nvim_win_set_cursor, win, { line, 0 })
  pcall(vim.api.nvim_win_call, win, function()
    vim.cmd('normal! zz')
  end)
end

function M.paint_input_prompt()
  local buf = state.input_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local ns = vim.api.nvim_create_namespace('slack_input')
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local empty = #lines == 0 or (#lines == 1 and lines[1] == '')
  if not empty then
    return
  end
  vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
    virt_text = { { 'Type your message...', 'SlackPrompt' } },
    virt_text_pos = 'overlay',
  })
end

function M.focus_input()
  if state.input_win and vim.api.nvim_win_is_valid(state.input_win) then
    vim.api.nvim_set_current_win(state.input_win)
  else
    return
  end
  -- Continue at the end of a draft. An empty line is the same either way.
  vim.cmd('startinsert!')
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
        elseif state.view_mode ~= 'threads' and state.current_channel then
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
  M.stop_thread_scan()
  stop_cursor_jumps()

  require('nvim-slack.ui.reactions').close({ shutdown = true })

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
  chat_jumps = {}
  chat_jump_at = 0
  chat_jump_restore = false
  chat_jump_mark = nil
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

-- Open thread view
function M.open_thread()
  if not state.selected_message then
    vim.notify('No message selected. Use j/k to select a message.', vim.log.levels.WARN)
    return
  end
  note_motion()

  -- Can open thread for any message, not just those with replies
  state.thread_parent = state.selected_message
  state.thread_origin = 'channel'
  state.mark_thread_on_load = true
  state.view_mode = 'thread'
  state.follow_bottom = true
  M.refresh_thread({ force = true })
  remember_chat()
end

local thread_scanned_at = {}
local thread_scan_id = 0
local thread_scan_jobs = {}
local thread_scan_listener = nil
local thread_scan_settled = false
local thread_scan_signature = nil
-- A few histories at a time. One at a time is what made the dialog sit empty.
local THREAD_FETCHES = 4
-- After a workspace search, look up this many threads at once. The history
-- fallback stays at one lookup so the newest request is the one that starts.
local THREAD_PROBES = 8
-- One search page holds 100 thread messages. A few pages cover the newest
-- threads even when some are ones you do not follow. Then the scan stops.
local SEARCH_PAGES = 3
local SEARCH_KEEP = 40

local function clip_snippet(text, limit)
  local snippet = vim.trim(display_text(text or ''):gsub('%s+', ' '))
  if snippet == '' then
    return ''
  end
  if vim.fn.strchars(snippet) > limit then
    return vim.fn.strcharpart(snippet, 0, limit - 1) .. '…'
  end
  return snippet
end

function M.thread_picker_label(entry)
  entry = type(entry) == 'table' and entry or {}
  local channel
  for _, item in ipairs(state.channels or {}) do
    if item.id == entry.channel_id then
      channel = item
      break
    end
  end
  local where = channel and channel_title(channel) or (entry.channel_id or 'thread')
  local threads = require('nvim-slack.ui.threads')
  local line = where
  if threads.is_unread(entry) then
    local count = threads.unread_count(entry)
    local fresh = count == 1 and '1 new' or (tostring(count) .. ' new')
    line = line .. '  ' .. fresh
  end
  local snippet = clip_snippet(entry.text, 80)
  if snippet ~= '' then
    line = line .. '  ' .. snippet
  end
  return line
end

local function thread_list_signature()
  local threads = require('nvim-slack.ui.threads')
  local parts = {}
  for _, entry in ipairs(threads.reveal()) do
    local fresh = threads.is_unread(entry) and tostring(threads.unread_count(entry)) or 'read'
    parts[#parts + 1] = table.concat({
      entry.channel_id or '',
      entry.thread_ts or '',
      fresh,
      entry.latest_reply or '',
      entry.text or '',
    }, '\0')
  end
  return table.concat(parts, '\n')
end

function M.render_threads(opts)
  opts = opts or {}
  local buf = state.messages_buf
  local win = state.messages_win
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  state.rendering = true
  -- The chat guard must not put the channel back over this list. That restore
  -- keeps the words and drops the colors, and it leaves the cursor on line 1.
  state.edit_lock = nil
  state.good_lines = nil
  vim.api.nvim_set_option_value('modifiable', true, { buf = buf })
  vim.api.nvim_buf_clear_namespace(buf, vim.api.nvim_create_namespace('slack_edit'), 0, -1)
  state.message_records = {}
  state.selected_message = nil

  local thread_index = require('nvim-slack.ui.threads')
  local rows = thread_index.reveal()
  local lines = {}
  local marks = {}
  state.thread_rows = {}
  if #rows == 0 then
    lines[1] = '  No recent threads'
    mark(marks, 1, 0, #lines[1], 'SlackBody')
  else
    for i, entry in ipairs(rows) do
      local channel
      for _, item in ipairs(state.channels or {}) do
        if item.id == entry.channel_id then
          channel = item
          break
        end
      end
      local where = channel and channel_title(channel) or (entry.channel_id or 'thread')
      local snippet = clip_snippet(entry.text, 80)
      local where_at = 2
      local where_group = (channel and (channel.is_im or channel.is_mpim)) and 'SlackDm' or 'SlackChannel'
      mark(marks, i, where_at, where_at + #where, where_group)
      local next_at = where_at + #where
      local line = '  ' .. where
      if thread_index.is_unread(entry) then
        local count = thread_index.unread_count(entry)
        local fresh = count == 1 and '1 new' or (tostring(count) .. ' new')
        local fresh_at = next_at + 2
        mark(marks, i, fresh_at, fresh_at + #fresh, 'SlackUnread')
        next_at = fresh_at + #fresh
        line = line .. '  ' .. fresh
      end
      if snippet ~= '' then
        line = line .. '  ' .. snippet
        local snip_at = next_at + 2
        mark(marks, i, snip_at, snip_at + #snippet, 'SlackBody')
      end
      lines[i] = line
      state.thread_rows[i] = entry
    end
  end

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = buf })
  apply_marks(buf, 'slack_messages', marks)
  state.buffer_view = 'threads'
  state.buffer_channel_id = nil
  state.buffer_thread_key = nil
  state.thread_list_signature = thread_list_signature()
  state.rendering = false
  M.update_location_bar()

  -- A scan paints this buffer while the cursor is in another window. Moving
  -- it here yanks that window's view back onto the list.
  if opts.cursor ~= nil and win and vim.api.nvim_win_is_valid(win) then
    local cursor = math.max(1, math.min(opts.cursor, #lines))
    pcall(vim.api.nvim_win_set_cursor, win, { cursor, 0 })
  end
  M.sync_selected_message()
end

local function channel_signature(channels)
  local ids = {}
  for _, channel in ipairs(channels or {}) do
    if channel.id and channel.id ~= '' then
      ids[#ids + 1] = tostring(channel.id)
    end
  end
  table.sort(ids)
  return table.concat(ids, '\0')
end

-- The newest message on the channel, as a Slack timestamp string.
-- `updated` is when the topic or description changed, in milliseconds, so it
-- is not a bound on threads. `latest` is that message when Slack sends it.
local function channel_latest_ts(channel)
  local latest = channel and channel.latest
  if type(latest) == 'table' then
    latest = latest.ts
  end
  if type(latest) == 'number' then
    if latest > 1e12 then
      latest = latest / 1000
    end
    if latest <= 0 then
      return nil
    end
    return string.format('%.6f', latest)
  end
  if type(latest) ~= 'string' or latest == '' or not tonumber(latest) or tonumber(latest) <= 0 then
    return nil
  end
  return latest
end

local function remember_scan_job(job)
  if type(job) == 'number' and job > 0 then
    thread_scan_jobs[job] = true
  end
end

local function forget_scan_job(job)
  if type(job) == 'number' then
    thread_scan_jobs[job] = nil
  end
end

local function stop_scan_jobs()
  local jobs = thread_scan_jobs
  thread_scan_jobs = {}
  for job in pairs(jobs) do
    if type(job) == 'number' and job > 0 then
      pcall(vim.fn.jobstop, job)
    end
  end
end

-- The index matches the current channel list and the newest 20 have been
-- probed. Time passing does not make a filled index missing. The clock is
-- read so a later minute is not treated as a reason to fetch again.
function M.threads_ready()
  if state.thread_scanning or not thread_scan_settled then
    return false
  end
  if channel_signature(state.channels) ~= thread_scan_signature then
    return false
  end
  if require('nvim-slack.ui.threads').next_probe() ~= nil then
    return false
  end
  local now = vim.loop.now()
  if now < 0 then
    return false
  end
  for _, channel in ipairs(state.channels or {}) do
    if channel.id and channel.id ~= '' and not thread_scanned_at[channel.id] then
      return false
    end
  end
  return true
end

-- Drop an in-flight index scan. A later callback sees the new id and does nothing.
-- A scan that already finished stays usable, so opening a thread does not throw
-- the list away. This does not stop the search fallback's curl.
function M.stop_thread_scan()
  local running = state.thread_scanning
  thread_scan_id = thread_scan_id + 1
  state.thread_scanning = false
  state.thread_dialog = nil
  thread_scan_listener = nil
  if running then
    thread_scan_settled = false
  end
  stop_scan_jobs()
end

-- The dialog closed. Keep filling the index so the next T is already full.
function M.close_thread_dialog()
  state.thread_dialog = nil
  thread_scan_listener = nil
end

function M.prefetch_threads()
  if M.threads_ready() then
    return
  end
  if state.thread_scanning and thread_scan_signature == channel_signature(state.channels) then
    return
  end
  M.scan_threads({})
end

function M.scan_threads(opts)
  opts = opts or {}
  local signature = channel_signature(state.channels)
  if state.thread_scanning and not opts.force and signature == thread_scan_signature then
    if opts.on_rows then
      thread_scan_listener = opts.on_rows
      state.thread_dialog = thread_scan_id
    end
    return
  end
  if not opts.force and not opts.on_rows and M.threads_ready() then
    return
  end

  M.stop_thread_scan()
  local id = thread_scan_id
  local threads = require('nvim-slack.ui.threads')
  if opts.force then
    threads.invalidate()
    thread_scanned_at = {}
  end
  thread_scan_settled = false
  thread_scan_signature = signature
  if opts.on_rows then
    thread_scan_listener = opts.on_rows
    state.thread_dialog = id
  end

  local hot = {}
  local plain = {}
  for _, channel in ipairs(state.channels or {}) do
    if channel.id and channel.id ~= '' then
      if channel_latest_ts(channel) then
        hot[#hot + 1] = channel
      else
        plain[#plain + 1] = channel
      end
    end
  end
  table.sort(hot, function(a, b)
    local as = channel_latest_ts(a)
    local bs = channel_latest_ts(b)
    if as ~= bs then
      return threads.ts_after(as, bs)
    end
    return tostring(a.id) < tostring(b.id)
  end)
  -- Channels with no latest message stay in sidebar order and are always
  -- read. Their requests start in that order, so an older channel is requested
  -- before a newer one. Channels that publish latest are read newest first,
  -- and the tail is skipped once it cannot enter the 20.
  local queue = {}
  for _, channel in ipairs(hot) do
    queue[#queue + 1] = channel
  end
  for _, channel in ipairs(plain) do
    queue[#queue + 1] = channel
  end

  state.thread_scanning = true
  local scan = {
    inflight = 0,
    failed = false,
    done = false,
    fast = false,
    probe_width = 1,
    probe_left = 0,
    found = 0,
    seen_thread = {},
    started = {},
  }

  local function still()
    return id == thread_scan_id
  end

  local function finish()
    if not still() or scan.done then
      return
    end
    scan.done = true
    state.thread_scanning = false
    -- Search already covered the workspace. Mark every sidebar channel so a
    -- later open does not walk them again. A failed scan stays unmarked.
    if scan.fast and not scan.failed then
      local now = vim.loop.now()
      for _, channel in ipairs(state.channels or {}) do
        if channel.id and channel.id ~= '' then
          thread_scanned_at[channel.id] = now
        end
      end
    end
    if not scan.failed then
      thread_scan_settled = true
    end
    local listener = thread_scan_listener
    if listener then
      listener(threads.reveal())
    end
  end

  local function mark_seen(channel)
    thread_scanned_at[channel.id] = vim.loop.now()
  end

  local function skip_cached(channel)
    if opts.force then
      return false
    end
    local seen = thread_scanned_at[channel.id]
    return seen and (vim.loop.now() - seen) < 60000
  end

  local function behind_the_list(channel)
    if opts.force or not channel_latest_ts(channel) then
      return false
    end
    local floor = threads.coverage_floor()
    local latest = channel_latest_ts(channel)
    if not floor or not latest or latest == floor then
      return false
    end
    return not threads.ts_after(latest, floor)
  end

  local fill_history
  local fill_probes

  local function launch_probe(entry)
    local job
    scan.probe_left = scan.probe_left + 1
    job = require('nvim-slack.api.conversations').replies(entry.channel_id, entry.thread_ts, function(replies)
      forget_scan_job(job)
      if not still() then
        return
      end
      local parent = replies and replies[1]
      local got = parent and (parent.ts or parent.thread_ts)
      if not parent or tostring(got) ~= tostring(entry.thread_ts) then
        parent = {
          ts = entry.thread_ts,
          text = entry.text,
          user = entry.user,
          latest_reply = entry.latest_reply,
          subscribed = entry.subscribed,
        }
      end
      threads.observe_parent(entry.channel_id, parent)
      scan.probe_left = scan.probe_left - 1
      fill_probes()
    end, { limit = 1, detached = true })
    remember_scan_job(job)
  end

  -- Newest of the current 20 first. A workspace search looks up several at
  -- once. The channel walk stays at one, so the newest request starts first.
  -- A thread that drops out of the 20 after its lookup lets the next one
  -- start. Nothing older is looked up.
  fill_probes = function()
    if not still() then
      return
    end
    local pending = threads.unprobed()
    local width = scan.probe_width or 1
    local index = 1
    while scan.probe_left < width and pending[index] do
      local entry = pending[index]
      local key = tostring(entry.channel_id) .. '\0' .. tostring(entry.thread_ts)
      if not scan.started[key] then
        scan.started[key] = true
        launch_probe(entry)
      end
      index = index + 1
    end
    if scan.probe_left == 0 then
      finish()
    end
  end

  local function launch_history(channel)
    local job
    scan.inflight = scan.inflight + 1
    job = require('nvim-slack.api.conversations').history(channel.id, function(messages)
      forget_scan_job(job)
      if not still() then
        return
      end
      if messages then
        threads.observe_history(channel.id, messages)
        mark_seen(channel)
      else
        scan.failed = true
      end
      scan.inflight = scan.inflight - 1
      fill_history()
    end, { limit = 100, detached = true })
    remember_scan_job(job)
  end

  fill_history = function()
    if not still() then
      return
    end
    -- A channel with no latest message is read one at a time, in sidebar
    -- order, so an older chat is requested before a newer one. Chats that
    -- publish latest are read together, newest first, and the tail is skipped
    -- once it cannot enter the 20.
    while queue[1] and scan.inflight < THREAD_FETCHES do
      local parallel = channel_latest_ts(queue[1]) ~= nil
      if not parallel and scan.inflight > 0 then
        break
      end
      local channel = table.remove(queue, 1)
      if not opts.force and channel.id == state.loaded_channel_id and state.messages then
        threads.observe_history(channel.id, state.messages)
        mark_seen(channel)
      elseif skip_cached(channel) then
        -- The page from the last minute is already in the index.
      elseif behind_the_list(channel) then
        mark_seen(channel)
        while queue[1] and behind_the_list(queue[1]) do
          mark_seen(table.remove(queue, 1))
        end
      else
        launch_history(channel)
        if not parallel then
          break
        end
      end
    end
    if scan.inflight == 0 and not queue[1] then
      fill_probes()
    end
  end

  local function begin_probes()
    scan.fast = true
    scan.probe_width = THREAD_PROBES
    fill_probes()
  end

  -- A search hit is a reply (thread_ts set) or the parent (reply_count, or the
  -- same ts). Reply text is not the parent snippet. A permalink can carry the
  -- thread when the hit itself does not.
  local function note_match(match)
    if type(match) ~= 'table' then
      return
    end
    local channel_id = match.channel
    if type(channel_id) == 'table' then
      channel_id = channel_id.id
    end
    if type(channel_id) ~= 'string' or channel_id == '' then
      local permalink = match.permalink
      if type(permalink) == 'string' then
        channel_id = permalink:match('/archives/([^/?#]+)')
      end
    end
    if type(channel_id) ~= 'string' or channel_id == '' then
      return
    end
    local ts = match.ts
    if type(ts) ~= 'string' or ts == '' then
      ts = nil
    end
    local thread_ts = match.thread_ts
    if type(thread_ts) ~= 'string' or thread_ts == '' then
      thread_ts = nil
    end
    local parent = false
    if thread_ts and ts and thread_ts ~= ts then
      parent = false
    elseif thread_ts then
      parent = true
    else
      local replies = tonumber(match.reply_count) or 0
      if replies > 0 and ts then
        thread_ts = ts
        parent = true
      end
    end
    if not thread_ts then
      local permalink = match.permalink
      if type(permalink) == 'string' then
        thread_ts = permalink:match('thread_ts=([%d%.]+)')
        if thread_ts == '' then
          thread_ts = nil
        elseif ts and thread_ts == ts then
          parent = true
        end
      end
    end
    if not thread_ts or thread_ts == '' then
      return
    end
    local key = channel_id .. '\0' .. thread_ts
    if not scan.seen_thread[key] then
      scan.seen_thread[key] = true
      scan.found = scan.found + 1
    end
    local hint = {}
    if parent then
      if type(match.text) == 'string' then
        hint.text = match.text
      end
      if type(match.user) == 'string' then
        hint.user = match.user
      end
      hint.reply_count = match.reply_count
    end
    threads.observe_activity(channel_id, thread_ts, ts or thread_ts, hint)
  end

  -- The newest thread messages in the workspace. An empty or failed first page
  -- falls back to reading channels, which is what a token without search does.
  -- A later page that fails keeps the threads already found. This does not use
  -- the search fallback's curl, and it does not notify.
  local function discover(page)
    if not still() then
      return
    end
    local job
    job = require('nvim-slack.api.search').recent_threads(page, function(matches, err, paging)
      forget_scan_job(job)
      if not still() then
        return
      end
      matches = type(matches) == 'table' and matches or {}
      paging = type(paging) == 'table' and paging or {}
      if err then
        if scan.found == 0 then
          fill_history()
        else
          begin_probes()
        end
        return
      end
      for _, match in ipairs(matches) do
        note_match(match)
      end
      if page == 1 and #matches == 0 and scan.found == 0 then
        fill_history()
        return
      end
      local pages = tonumber(paging.pages) or 1
      if scan.found < SEARCH_KEEP and page < SEARCH_PAGES and page < pages and #matches > 0 then
        discover(page + 1)
        return
      end
      begin_probes()
    end)
    remember_scan_job(job)
  end

  -- No channels yet: do not search. A startup prefetch of an empty list must
  -- not leave a search running into a later quiet window.
  if not queue[1] then
    fill_history()
  else
    discover(1)
  end
end

local threads_return_view

-- Drop the previous workspace only after the new token authenticates.
-- A failed auth.test leaves the channels and the chat that are already open.
function M.switch_workspace(workspace)
  if type(workspace) ~= 'table' or type(workspace.token) ~= 'string' or workspace.token == '' then
    return
  end
  local label = workspace.label
  if type(label) ~= 'string' or label == '' then
    label = nil
  end
  require('nvim-slack.api').connect(workspace.token, function(success, err)
    if not success then
      vim.notify('Failed to switch workspace: ' .. (err or 'Unknown error'), vim.log.levels.ERROR)
      return
    end

    M.stop_thread_scan()
    require('nvim-slack.ui.threads').reset()
    local users = require('nvim-slack.api.users')
    users.clear_cache()
    -- Mentions from the previous workspace must not be looked up with the new token.
    pending_mentions = {}
    thread_scanned_at = {}
    chat_jumps = {}
    chat_jump_at = 0
    chat_jump_restore = false
    chat_jump_mark = nil
    threads_return_view = nil

    state.channels = {}
    state.current_channel = nil
    state.messages = {}
    state.message_timestamps = {}
    state.message_records = {}
    state.thread_messages = {}
    state.thread_parent = nil
    state.thread_ts = nil
    state.is_thread_reply = false
    state.selected_message = nil
    state.channel_cursor = 1
    state.message_cursor = 1
    state.mode = 'normal'
    state.view_mode = 'channel'
    state.thread_origin = nil
    state.fresh_history = {}
    state.fresh_thread = {}
    state.buffer_view = nil
    state.buffer_channel_id = nil
    state.buffer_thread_key = nil
    state.loaded_channel_id = nil
    state.follow_bottom = true
    state.edit_lock = nil
    state.good_lines = nil
    state.mark_thread_on_load = false
    state.last_message_count = 0
    state.thread_list_signature = nil
    state.threads_from_channel = nil

    if state.messages_buf and vim.api.nvim_buf_is_valid(state.messages_buf) then
      vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })
      vim.api.nvim_buf_set_lines(state.messages_buf, 0, -1, false, { '' })
      vim.api.nvim_set_option_value('modifiable', false, { buf = state.messages_buf })
    end
    M.update_location_bar()
    M.render_channels()
    -- Same order as open(): names before the channel list, so the first paint
    -- is not raw user ids or a pending DM.
    users.populate_cache(function()
      M.refresh_channels()
    end)
  end, { label = label })
end

function M.toggle_threads()
  M.open_threads()
end

function M.open_threads()
  if M.message_dirty() then
    vim.notify('Finish editing your message first', vim.log.levels.WARN)
    return
  end
  require('nvim-slack.ui.thread_picker').open()
end

function M.open_thread_entry(entry)
  if type(entry) ~= 'table' then
    return
  end
  note_motion()
  -- Leave the index scan running. Opening one thread does not need the others
  -- to be fetched again the next time the dialog opens.
  M.close_thread_dialog()
  local channel
  for _, item in ipairs(state.channels or {}) do
    if item.id == entry.channel_id then
      channel = item
      break
    end
  end
  if not channel then
    return
  end
  state.current_channel = channel
  state.thread_origin = 'channel'
  state.thread_parent = {
    ts = entry.thread_ts,
    thread_ts = entry.thread_ts,
    text = entry.text,
    user = entry.user,
    latest_reply = entry.latest_reply,
  }
  state.thread_messages = {}
  state.thread_ts = nil
  state.is_thread_reply = false
  state.selected_message = nil
  state.follow_bottom = true
  state.mark_thread_on_load = true
  state.view_mode = 'thread'
  M.refresh_thread({ force = true })
  remember_chat()
end

function M.open_listed_thread()
  local win = state.messages_win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local entry = state.thread_rows and state.thread_rows[row]
  if not entry then
    return
  end
  state.threads_cursor = row
  M.open_thread_entry(entry)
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
  if M.message_dirty() and not opts.ignore_edits then
    return
  end

  local saved = saved_message_view()
  state.rendering = true
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })

  local lines = {}
  local marks = {}
  local users = require('nvim-slack.api.users')
  state.message_timestamps = {}
  state.message_records = {}

  M.update_location_bar()

  -- Thread messages
  for i, msg in ipairs(state.thread_messages) do
    if msg.type == 'message' then
      local message_start_line = #lines + 1
      local body_start, body_end, display, files = append_message(lines, marks, msg, users, {
        original = i == 1,
      })
      remember_message(msg, message_start_line, body_start, body_end, display, files)
    end
  end

  if #lines == 0 then
    lines = { '' }
  end
  vim.api.nvim_buf_set_lines(state.messages_buf, 0, -1, false, lines)
  anchor_messages(state.messages_buf)
  vim.api.nvim_set_option_value('modifiable', false, { buf = state.messages_buf })
  apply_marks(state.messages_buf, 'slack_messages', marks)
  capture_color_marks(state.messages_buf)

  local parent = state.thread_parent
  local thread_ts = parent and (parent.thread_ts or parent.ts) or nil
  state.buffer_view = 'thread'
  state.buffer_channel_id = state.current_channel and state.current_channel.id or nil
  state.buffer_thread_key = thread_ts and (state.buffer_channel_id .. '\0' .. tostring(thread_ts)) or nil
  state.rendering = false
  M.highlight_selected_message()
  M.update_location_bar()

  chat_jump_quiet = true
  if opts.preserve_view then
    restore_message_view(saved)
  elseif saved_place(opts) then
    state.follow_bottom = false
    if opts.focus_ts and opts.focus_ts ~= '' then
      M.scroll_to_ts(opts.focus_ts)
    end
    if opts.line_offset ~= nil or (type(opts.line_text) == 'string' and opts.line_text ~= '') then
      restore_saved_line(opts)
    end
  elseif opts.scroll_bottom or state.follow_bottom ~= false then
    if opts.scroll_bottom then
      state.follow_bottom = true
    end
    M.scroll_messages_bottom()
  else
    restore_message_view(saved)
  end
  M.sync_selected_message()
  chat_jump_quiet = false
  capture_jump_mark()
  M.resolve_missing_mentions()
end

function M.leave_threads()
  M.stop_thread_scan()
  local back = threads_return_view
  threads_return_view = nil
  if state.threads_from_channel then
    state.current_channel = state.threads_from_channel
  end
  state.view_mode = 'channel'
  state.thread_origin = nil
  state.edit_lock = nil
  state.good_lines = nil
  local id = state.current_channel and state.current_channel.id
  local cached = id and state.loaded_channel_id == id and state.messages and state.fresh_history[id] ~= nil
  if cached then
    state.follow_bottom = back == nil
    M.render_messages({ ignore_edits = true, view = back })
    step_back_chat()
    return
  end
  state.follow_bottom = true
  if state.current_channel then
    M.refresh_messages()
  else
    M.render_messages({ ignore_edits = true })
  end
  step_back_chat()
end

-- Leave a thread and return to its channel. The thread index keeps filling
-- in the background; this does not cancel it.
function M.go_back()
  if state.view_mode == 'thread' then
    state.thread_messages = {}
    state.thread_parent = nil
    state.thread_ts = nil
    state.is_thread_reply = false
    state.selected_message = nil
    state.mark_thread_on_load = false
    state.view_mode = 'channel'
    state.thread_origin = nil
    state.focus_ts = nil
    state.follow_bottom = true
    -- A thread opened from search can belong to a channel whose history was
    -- never loaded. Rendering state.messages would paint the previous chat.
    local id = state.current_channel and state.current_channel.id
    local cached = id and state.loaded_channel_id == id and state.messages and state.fresh_history[id] ~= nil
    if cached then
      M.render_messages({ ignore_edits = true })
    elseif state.current_channel then
      M.refresh_messages({ force = true })
    else
      M.render_messages({ ignore_edits = true })
    end
    step_back_chat()
    return
  end
  if state.view_mode == 'threads' then
    M.leave_threads()
  end
end

-- Send message (handles threads)
function M.send_message()
  if state.view_mode == 'threads' then
    return
  end
  if not state.current_channel then
    vim.notify('No channel selected', vim.log.levels.WARN)
    return
  end

  -- Get input text
  if not state.input_buf or not vim.api.nvim_buf_is_valid(state.input_buf) then
    return
  end
  local text = require('nvim-slack.ui.mentions').expand(state.input_buf)
  local paste = require('nvim-slack.ui.paste')
  local comment, images = paste.outgoing(text)
  if comment == '' and #images == 0 then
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

  local function sent(_, error)
    if error then
      vim.notify('Failed to send message: ' .. error, vim.log.levels.ERROR)
      return
    end

    paste.reset()
    if state.input_buf and vim.api.nvim_buf_is_valid(state.input_buf) then
      vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
      M.paint_input_prompt()
    end
    state.thread_ts = nil
    state.is_thread_reply = false

    -- The sent message is newer than the cached cursor, so fetch again.
    -- Land on it. A full pane was keeping the old viewport.
    state.follow_bottom = true
    if state.view_mode == 'thread' then
      M.refresh_thread({ force = true, scroll_bottom = true })
    else
      M.refresh_messages({ force = true, scroll_bottom = true })
    end
  end

  if #images > 0 then
    require('nvim-slack.api.files').upload(state.current_channel.id, comment, images, sent, options)
    return
  end

  chat.post_message(state.current_channel.id, comment, sent, options)
end

-- Colors follow the active colorscheme. Fallbacks are the pastelbeans hues
-- so a theme with no syntax groups still is not one flat white.
local function scheme_color(name, key, fallback)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false, create = false })
  if ok and type(hl) == 'table' and hl[key] then
    return string.format('#%06x', hl[key])
  end
  return fallback
end

function M.setup_highlights()
  -- A theme often points several groups at one color. Keep the roles that
  -- sit next to each other on different colors, and never the body white.
  local body = scheme_color('Normal', 'fg', '#e8e8d3')
  local used = { [body] = true }
  local function distinct(color, fallback)
    if color and not used[color] then
      used[color] = true
      return color
    end
    if fallback and not used[fallback] then
      used[fallback] = true
      return fallback
    end
    for _, alt in ipairs({ '#bbdaff', '#d1f1a9', '#ebbbff', '#ffeb99', '#ff9da4', '#c0e9ff', '#ffb964' }) do
      if not used[alt] then
        used[alt] = true
        return alt
      end
    end
    return color or fallback or body
  end

  local user = distinct(scheme_color('Type', 'fg', '#ebbbff'), '#ebbbff')
  -- Peach, then orange, so "me" does not land on the purple used for others.
  local self_user = distinct(scheme_color('Identifier', 'fg', '#ffdab9'), '#ffb964')
  local time = distinct(scheme_color('Number', 'fg', '#ffeb99'), '#ffeb99')
  local channel = distinct(scheme_color('Directory', 'fg', '#bbdaff'), '#bbdaff')
  local dm = distinct(scheme_color('String', 'fg', '#d1f1a9'), '#d1f1a9')
  local mention = distinct(scheme_color('Keyword', 'fg', '#ff9da4'), '#ff9da4')
  local reaction = distinct(scheme_color('Special', 'fg', '#c0e9ff'), '#c0e9ff')
  local thread = distinct(scheme_color('MoreMsg', 'fg', '#d1f1a9'), '#d1f1a9')
  local title = scheme_color('Title', 'fg', '#bbdaff')
  local line = scheme_color('Visual', 'bg', nil) or scheme_color('CursorLine', 'bg', '#303030')
  local rule = scheme_color('Special', 'fg', '#668799')

  vim.api.nvim_set_hl(0, 'SlackChannel', { fg = channel })
  vim.api.nvim_set_hl(0, 'SlackDm', { fg = dm })
  vim.api.nvim_set_hl(0, 'SlackUnread', { fg = mention, bold = true })
  vim.api.nvim_set_hl(0, 'SlackUser', { fg = user, bold = true })
  vim.api.nvim_set_hl(0, 'SlackSelf', { fg = self_user, bold = true })
  local people = background_is_light() and PERSON_LIGHT or PERSON_DARK
  for i, color in ipairs(people) do
    vim.api.nvim_set_hl(0, 'SlackPerson' .. i, { fg = color, bold = true })
  end
  vim.api.nvim_set_hl(0, 'SlackTime', { fg = time })
  vim.api.nvim_set_hl(0, 'SlackPrompt', { fg = time })
  vim.api.nvim_set_hl(0, 'SlackMention', { fg = mention, bold = true })
  vim.api.nvim_set_hl(0, 'SlackReaction', { fg = reaction })
  vim.api.nvim_set_hl(0, 'SlackThread', { fg = thread })
  vim.api.nvim_set_hl(0, 'SlackTitle', { fg = title, bold = true })
  vim.api.nvim_set_hl(0, 'SlackLocation', { fg = title, bold = true })
  vim.api.nvim_set_hl(0, 'SlackBody', { fg = body })
  vim.api.nvim_set_hl(0, 'SlackRule', { fg = rule })
  vim.api.nvim_set_hl(0, 'SlackLine', { bg = line })
end

M.setup_highlights()
vim.api.nvim_create_autocmd('ColorScheme', {
  group = vim.api.nvim_create_augroup('SlackHighlights', { clear = true }),
  callback = function()
    M.setup_highlights()
  end,
})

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
  M.resolve_missing_mentions()
  M.resolve_missing_dm_users()
end)

return M
