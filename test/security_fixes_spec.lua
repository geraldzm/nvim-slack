-- Drives the shipped debug connection, utils.curl (plenary installed or not), channel list,
-- channel view, and send paths. A curl stub on PATH records the child cmdline
-- and stdin so the bearer never has to reach slack.com.
--
-- Run:
--   nvim --clean --headless -u NONE --cmd 'set rtp^=<plugin-root>' \
--     -c 'luafile test/security_fixes_spec.lua'

local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':h:h')
local out_path = vim.env.NVIM_SLACK_TEST_OUT
local scratch = vim.env.NVIM_SLACK_TEST_SCRATCH
if not scratch or scratch == '' then
  scratch = vim.fn.tempname()
  vim.fn.mkdir(scratch, 'p')
end

local dummy = 'xoxp-dummy-not-a-secret'
local report = {}
local function line(s)
  table.insert(report, s)
end

local function fail(msg)
  line('FAIL ' .. msg)
  local text = table.concat(report, '\n') .. '\n'
  if out_path and out_path ~= '' then
    vim.fn.writefile(vim.split(text, '\n', { plain = true }), out_path)
  end
  io.stdout:write(text)
  io.stdout:flush()
  vim.cmd('cquit 1')
end

local stub_dir = scratch .. '/bin'
local call_dir = scratch .. '/calls'
vim.fn.mkdir(stub_dir, 'p')
vim.fn.mkdir(call_dir, 'p')

local stub = stub_dir .. '/curl'
local stub_src = [[
#!/usr/bin/python3
import os, sys
call_dir = os.environ["NVIM_SLACK_CURL_CALLS"]
os.makedirs(call_dir, exist_ok=True)
n = len(os.listdir(call_dir))
argv = open("/proc/self/cmdline", "rb").read().split(b"\0")
stdin = sys.stdin.buffer.read()
text_argv = "\n".join(a.decode("utf-8", "replace") for a in argv)
text_in = stdin.decode("utf-8", "replace")
open(os.path.join(call_dir, "call-%d.txt" % n), "w").write(
    "ARGV\n" + text_argv + "\nSTDIN\n" + text_in + "\n"
)
joined = text_argv
body = '{"ok":true,"user_id":"U_SELF","user":"self","team_id":"T1","team":"Team"}'
if "users.list" in joined:
    body = """{"ok":true,"members":[
      {"id":"U_ALICE","name":"alice","real_name":"Alice Smith","profile":{"display_name":"Alice Display"}},
      {"id":"U_MALLORY","name":"mallory","real_name":"Alice Smith","profile":{"display_name":"Mallory Display"}}
    ]}"""
elif "conversations.history" in joined:
    older, newer = "older", "newer"
    if "channel=C_ALPHA" in joined:
        older, newer = "alpha-older", "alpha-newer"
    elif "channel=C_BETA" in joined:
        older, newer = "beta-older", "beta-newer"
    body = (
        '{"ok":true,"has_more":true,"messages":['
        '{"type":"message","user":"U_MALLORY","text":"%s","ts":"200.000200"},'
        '{"type":"message","user":"U_ALICE","text":"%s","ts":"100.000100"}]}'
    ) % (newer, older)
elif "conversations.replies" in joined:
    body = '{"ok":true,"has_more":true,"messages":[{"type":"message","user":"U_ALICE","text":"older","ts":"100.000100"},{"type":"message","user":"U_MALLORY","text":"newer","ts":"200.000200"}]}'
sys.stdout.write(body + "\n200")
]]
vim.fn.writefile(vim.split(stub_src, '\n', { plain = true }), stub)
vim.fn.setfperm(stub, 'rwxr-xr-x')

vim.env.NVIM_SLACK_CURL_CALLS = call_dir
vim.env.PATH = stub_dir .. ':' .. vim.env.PATH

local expect_plenary = vim.env.NVIM_SLACK_EXPECT_PLENARY == '1'
local plenary_loaded = pcall(require, 'plenary.curl')
if expect_plenary and not plenary_loaded then
  fail('expected plenary.curl to load')
end
if not expect_plenary and plenary_loaded then
  fail('plenary.curl is loaded; this run is the unloaded case')
end
line('plenary_loaded=' .. tostring(plenary_loaded))

local function calls()
  local names = vim.fn.readdir(call_dir)
  table.sort(names)
  local found = {}
  for _, name in ipairs(names) do
    local text = table.concat(vim.fn.readfile(call_dir .. '/' .. name), '\n')
    table.insert(found, text)
  end
  return found
end

local function argv_of(text)
  local stdin_at = string.find(text, '\nSTDIN\n', 1, true)
  return text:sub(1, stdin_at - 1)
end

local function stdin_of(text)
  local marker = '\nSTDIN\n'
  local at = string.find(text, marker, 1, true)
  return text:sub(at + #marker)
end

-- Token comes only from the environment. Do not read ~/.config/nvim/slack-token.
vim.env.SLACK_APP_TOKEN = dummy
local plugin = require('nvim-slack')
plugin.setup({})
local config = require('nvim-slack.config')
if config.get().token ~= nil then
  fail('setup({}) stored a token; the env token must be the only source')
end
if config.get_token() ~= dummy then
  fail('SLACK_APP_TOKEN was not the token get_token() returned')
end

local health_ok, health_err = pcall(vim.cmd, 'checkhealth nvim-slack')
if not health_ok then
  fail('checkhealth raised: ' .. tostring(health_err))
end
local health_text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
if health_text:find('Failed to run healthcheck', 1, true) or health_text:find('report_start', 1, true) then
  fail('health check failed: ' .. health_text)
end
if not health_text:find('Slack app token found', 1, true) then
  fail('health check did not report the env token')
end
if health_text:find(dummy, 1, true) then
  fail('health check printed the token')
end
line('health_ok=true')
line('health_token_from_env=true')

local api = require('nvim-slack.api')
api.connect(config.get_token(), function() end)
if not api.is_connected() then
  fail('api.connect did not mark the client connected')
end
if config.get().token ~= nil then
  fail('connect stored the token on setup() config')
end
local requested = false
api.api_request('api.test', { foo = 'bar' }, function(data, err)
  requested = true
  if err or not data then
    fail('api_request failed: ' .. tostring(err))
  end
end)
if not requested then
  fail('api_request did not call back')
end
local request_call = calls()[#calls()]
if argv_of(request_call):find(dummy, 1, true) then
  fail('api_request cmdline contains the dummy bearer')
end
if not stdin_of(request_call):find('Authorization: Bearer ' .. dummy, 1, true) then
  fail('api_request stdin is missing the Authorization header')
end
if not argv_of(request_call):find('/api.test', 1, true) then
  fail('api_request did not call api.test')
end
line('api_request_uses_resolved_token=true')

local chat = require('nvim-slack.api.chat')
local function assert_chat(method, invoke)
  local before = #calls()
  local done = false
  invoke(function(data, err)
    done = true
    if err or not data then
      fail(method .. ' failed: ' .. tostring(err))
    end
  end)
  if not done then
    fail(method .. ' did not call back')
  end
  local found = false
  local recorded = calls()
  for i = before + 1, #recorded do
    local argv = argv_of(recorded[i])
    if argv:find(method, 1, true) then
      found = true
      if argv:find('as_user', 1, true) then
        fail(method .. ' sent as_user')
      end
      if argv:find(dummy, 1, true) then
        fail(method .. ' cmdline contains the dummy bearer')
      end
      if not stdin_of(recorded[i]):find('Authorization: Bearer ' .. dummy, 1, true) then
        fail(method .. ' stdin is missing the Authorization header')
      end
    end
  end
  if not found then
    fail(method .. ' was not requested')
  end
end

assert_chat('chat.postMessage', function(cb)
  chat.post_message('C_CHAT', 'hello', cb)
end)
assert_chat('chat.update', function(cb)
  chat.update('C_CHAT', '200.000200', 'edited', cb)
end)
assert_chat('chat.delete', function(cb)
  chat.delete('C_CHAT', '200.000200', cb)
end)
line('chat_omits_as_user=true')

local conversations = require('nvim-slack.api.conversations')
local history_ok = false
conversations.history('C_HIST', function(messages, err)
  if err ~= nil then
    fail('history treated has_more as an error: ' .. tostring(err))
  end
  history_ok = type(messages) == 'table'
    and messages[1] and messages[1].text == 'older'
    and messages[2] and messages[2].text == 'newer'
  if not history_ok then
    fail('history callback did not return the message list')
  end
end)
if not history_ok then
  fail('history callback did not run')
end
local replies_ok = false
conversations.replies('C_HIST', '100.000100', function(messages, err)
  if err ~= nil then
    fail('replies treated has_more as an error: ' .. tostring(err))
  end
  replies_ok = type(messages) == 'table'
    and messages[1] and messages[1].text == 'older'
    and messages[2] and messages[2].text == 'newer'
  if not replies_ok then
    fail('replies callback did not return the message list')
  end
end)
if not replies_ok then
  fail('replies callback did not run')
end
line('history_has_more_is_not_an_error=true')
line('replies_has_more_is_not_an_error=true')

plugin.setup({ token = dummy })
local debug_mod = require('nvim-slack.debug')
local api = require('nvim-slack.api')
local utils = require('nvim-slack.utils')

local before_debug = #calls()
debug_mod.test_connection()
local after_debug = calls()
if #after_debug <= before_debug then
  fail('SlackDebug test_connection did not execute curl')
end
local debug_call = after_debug[#after_debug]
if argv_of(debug_call):find(dummy, 1, true) then
  fail('debug curl cmdline contains the dummy bearer')
end
if not stdin_of(debug_call):find('Authorization: Bearer ' .. dummy, 1, true) then
  fail('debug curl stdin is missing the Authorization header')
end
line('debug_cmdline_has_bearer=false')
line('debug_stdin_has_authorization=true')

local before_fallback = #after_debug
api.connect(require('nvim-slack.config').get_token(), function() end)
local after_fallback = calls()
if #after_fallback <= before_fallback then
  fail('api.connect did not execute the curl fallback')
end
local fallback_call = after_fallback[#after_fallback]
if argv_of(fallback_call):find(dummy, 1, true) then
  fail('curl fallback cmdline contains the dummy bearer')
end
if not stdin_of(fallback_call):find('Authorization: Bearer ' .. dummy, 1, true) then
  fail('curl fallback stdin is missing the Authorization header')
end
if not api.is_connected() then
  fail('api.connect did not mark the client connected')
end
line('fallback_cmdline_has_bearer=false')
line('fallback_stdin_has_authorization=true')

-- The fallback function itself, with the same header map connect uses.
local direct_done = false
utils.curl({
  url = 'https://slack.com/api/auth.test',
  method = 'POST',
  headers = {
    ['Authorization'] = 'Bearer ' .. dummy,
    ['Content-Type'] = 'application/x-www-form-urlencoded',
  },
  data = '',
  callback = function()
    direct_done = true
  end,
})
if not direct_done then
  fail('utils.curl callback did not run')
end
local direct_call = calls()
direct_call = direct_call[#direct_call]
if argv_of(direct_call):find(dummy, 1, true) then
  fail('utils.curl cmdline contains the dummy bearer')
end
if not stdin_of(direct_call):find('header = "Authorization: Bearer ' .. dummy .. '"', 1, true) then
  fail('utils.curl stdin config is missing the Authorization header')
end
line('utils_curl_cmdline_has_bearer=false')
line('utils_curl_stdin_has_authorization=true')

local users = require('nvim-slack.api.users')
local listed = false
users.list(function(members, err)
  listed = true
  if err then
    fail('users.list error: ' .. tostring(err))
  end
  if not members or #members < 2 then
    fail('users.list did not return the two fixture members')
  end
end)
if not listed then
  fail('users.list did not call back')
end

local alice = users.get_display_name('U_ALICE')
local mallory = users.get_display_name('U_MALLORY')
if alice == mallory then
  fail('display names for alice and mallory are identical: ' .. alice)
end
if not alice:find('alice', 1, true) or not mallory:find('mallory', 1, true) then
  fail('display names lost the unique handle: ' .. alice .. ' | ' .. mallory)
end

local ui = require('nvim-slack.ui.buffer')
local state
local idx = 1
while true do
  local name, value = debug.getupvalue(ui.render_channels, idx)
  if not name then
    break
  end
  if name == 'state' then
    state = value
    break
  end
  idx = idx + 1
end
if not state then
  fail('could not reach UI state used by render_channels')
end

vim.o.columns = 120
vim.cmd('new')
state.channels_win = vim.api.nvim_get_current_win()
state.channels_buf = vim.api.nvim_get_current_buf()
ui.setup_channel_buffer()
vim.cmd('vnew')
state.messages_win = vim.api.nvim_get_current_win()
state.messages_buf = vim.api.nvim_get_current_buf()
ui.setup_message_buffer()
vim.cmd('new')
state.input_win = vim.api.nvim_get_current_win()
state.input_buf = vim.api.nvim_get_current_buf()
ui.setup_input_buffer()

local g_one = {
  id = 'G_ONE',
  name = 'mpdm-alice--bob--carol--dave-1',
  name_normalized = 'mpdm-alice--bob--carol--dave-1',
  is_mpim = true,
  has_unreads = false,
}
local g_two = {
  id = 'G_TWO',
  name = 'mpdm-alice--bob--carol--erin-1',
  name_normalized = 'mpdm-alice--bob--carol--erin-1',
  is_mpim = true,
  has_unreads = false,
}
local d_alice = { id = 'D_ALICE', name = 'alice', is_im = true, user = 'U_ALICE', has_unreads = false }
local d_mallory = { id = 'D_MALLORY', name = 'mallory', is_im = true, user = 'U_MALLORY', has_unreads = false }
state.channels = { g_one, g_two, d_alice, d_mallory }
state.channel_cursor = 1
ui.render_channels()
local rows = vim.api.nvim_buf_get_lines(state.channels_buf, 0, -1, false)
line('ROWS')
for _, row in ipairs(rows) do
  line(row)
end

local function row_with(fragment)
  for _, row in ipairs(rows) do
    if row:find(fragment, 1, true) then
      return row
    end
  end
  return nil
end

local row_one = row_with('dave')
local row_two = row_with('erin')
if not row_one or not row_two or row_one == row_two then
  fail('group-DM sidebar rows are missing or identical')
end
if row_one:find('mpdm', 1, true) or row_two:find('mpdm', 1, true) then
  fail('group-DM rows still show the slug')
end
line('mpim_rows_differ=true')

local function header_for(channel, message)
  state.current_channel = channel
  state.messages = message and { message } or {}
  state.view_mode = 'channel'
  state.thread_parent = nil
  ui.render_messages()
  local lines = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
  local bar = ''
  if state.messages_win and vim.api.nvim_win_is_valid(state.messages_win) then
    bar = vim.api.nvim_get_option_value('winbar', { win = state.messages_win })
  end
  return bar, lines
end

local msg = { type = 'message', user = 'U_MALLORY', text = 'hello', ts = '1700000000.000100' }
local msg_alice = { type = 'message', user = 'U_ALICE', text = 'hello', ts = '1700000000.000100' }
local header_one = header_for(g_one)
local header_two = header_for(g_two)
line('MPIM_HEADER_ONE ' .. header_one)
line('MPIM_HEADER_TWO ' .. header_two)
if header_one == header_two then
  fail('group-DM open headers are identical')
end
if not header_one:find('dave', 1, true) or header_one:find('mpdm', 1, true) then
  fail('group-DM header lost dave or kept the slug: ' .. header_one)
end
if not header_two:find('erin', 1, true) or header_two:find('mpdm', 1, true) then
  fail('group-DM header lost erin or kept the slug: ' .. header_two)
end
line('mpim_headers_differ=true')

local header_mallory, lines_mallory = header_for(d_mallory, msg)
local header_alice, lines_alice = header_for(d_alice, msg_alice)
line('IM_HEADER_ALICE ' .. header_alice)
line('IM_HEADER_MALLORY ' .. header_mallory)
if header_alice == header_mallory then
  fail('IM open titles are identical')
end
if not header_alice:find('alice', 1, true) or not header_mallory:find('mallory', 1, true) then
  fail('IM open titles lost the unique handle')
end
line('im_titles_differ=true')

local function author_line(lines, handle)
  for _, text in ipairs(lines) do
    if text:find(handle, 1, true) and text:find(':', 1, true) then
      return text
    end
  end
  return nil
end

local author_alice = author_line(lines_alice, 'alice')
local author_mallory = author_line(lines_mallory, 'mallory')
line('IM_AUTHOR_ALICE ' .. tostring(author_alice))
line('IM_AUTHOR_MALLORY ' .. tostring(author_mallory))
if not author_alice or not author_mallory or author_alice == author_mallory then
  fail('IM author lines are missing or identical')
end
line('im_authors_differ=true')

local row_alice = row_with('alice')
local row_mallory = row_with('mallory')
if not row_alice or not row_mallory or row_alice == row_mallory then
  fail('IM sidebar rows are missing or identical')
end
line('im_rows_differ=true')

local function send(channel, text)
  state.current_channel = channel
  state.view_mode = 'channel'
  state.thread_ts = nil
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { text })
  ui.send_message()
  -- The post is a background curl so the progress line can move. The draft
  -- stays until that curl's callback has refreshed the channel.
  local posted = vim.wait(4000, function()
    local pending = table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
    if pending ~= '' then
      return false
    end
    for _, call in ipairs(calls()) do
      local argv = argv_of(call)
      if argv:find('chat.postMessage', 1, true) and argv:find('channel=' .. channel.id, 1, true) then
        return true
      end
    end
    return false
  end, 20)
  if not posted then
    fail('send_message did not post channel=' .. channel.id)
  end
  local found = nil
  for _, call in ipairs(calls()) do
    local argv = argv_of(call)
    if argv:find('chat.postMessage', 1, true) and argv:find('channel=' .. channel.id, 1, true) then
      if argv:find(dummy, 1, true) then
        fail('postMessage cmdline contains the dummy bearer for ' .. channel.id)
      end
      if not stdin_of(call):find('Authorization: Bearer ' .. dummy, 1, true) then
        fail('postMessage stdin is missing Authorization for ' .. channel.id)
      end
      found = channel.id
    end
  end
  if not found then
    fail('send_message did not post channel=' .. channel.id)
  end
  return found
end

local posted_one = send(g_one, 'wire the token')
local posted_two = send(g_two, 'wire the token')
local posted_im = send(d_mallory, 'secretreply')
line('mpim_posts=' .. posted_one .. ',' .. posted_two)
line('im_post=' .. posted_im)

local function count_method(method)
  local n = 0
  for _, call in ipairs(calls()) do
    if argv_of(call):find(method, 1, true) then
      n = n + 1
    end
  end
  return n
end

state.current_channel = { id = 'C_SKIP', name = 'skip-me', has_unreads = false }
state.view_mode = 'channel'
state.messages = {}
local history_before = count_method('conversations.history')
ui.refresh_messages()
local history_once = count_method('conversations.history')
if history_once ~= history_before + 1 then
  fail('first channel refresh did not fetch history')
end
if not state.messages[1] or state.messages[1].text ~= 'older' then
  fail('channel refresh dropped the history messages')
end
local message_tick = vim.api.nvim_buf_get_changedtick(state.messages_buf)
local message_text = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
ui.refresh_messages()
if count_method('conversations.history') ~= history_once then
  fail('second channel refresh issued conversations.history')
end
if vim.api.nvim_buf_get_changedtick(state.messages_buf) ~= message_tick then
  fail('second channel refresh rebuilt the message buffer')
end
local message_text_after = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
if message_text_after ~= message_text then
  fail('second channel refresh changed the message buffer')
end
line('channel_refresh_skips_unchanged=true')

local replies_before = count_method('conversations.replies')
state.current_channel = { id = 'C_THREAD', name = 'threads', has_unreads = false }
state.thread_parent = { ts = '100.000100', text = 'older' }
state.view_mode = 'thread'
state.thread_messages = {}
ui.refresh_thread()
local replies_once = count_method('conversations.replies')
if replies_once ~= replies_before + 1 then
  fail('first thread refresh did not fetch replies')
end
if count_method('conversations.history') ~= history_once then
  fail('thread refresh issued conversations.history')
end
local thread_tick = vim.api.nvim_buf_get_changedtick(state.messages_buf)
ui.refresh_thread()
if count_method('conversations.replies') ~= replies_once then
  fail('second thread refresh issued conversations.replies')
end
if count_method('conversations.history') ~= history_once then
  fail('second thread refresh issued conversations.history')
end
if vim.api.nvim_buf_get_changedtick(state.messages_buf) ~= thread_tick then
  fail('second thread refresh rebuilt the message buffer')
end
line('thread_refresh_skips_unchanged=true')

local channel_a = { id = 'C_ALPHA', name = 'alpha', has_unreads = false }
local channel_b = { id = 'C_BETA', name = 'beta', has_unreads = false }
state.channels = { channel_a, channel_b }
state.view_mode = 'channel'
state.channel_cursor = 1
ui.open_channel()
local function message_text()
  return table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
end
local shown_a = message_text()
if not shown_a:find('alpha-older', 1, true) or shown_a:find('beta-older', 1, true) then
  fail('open_channel did not show channel A: ' .. shown_a)
end
state.channel_cursor = 2
ui.open_channel()
local shown_b = message_text()
if not shown_b:find('beta-older', 1, true) or shown_b:find('alpha-older', 1, true) then
  fail('open_channel did not show channel B: ' .. shown_b)
end
if state.messages[1].text ~= 'beta-older' then
  fail('state.messages stayed on channel A')
end
state.channel_cursor = 1
ui.open_channel()
local shown_back = message_text()
if state.current_channel.id ~= 'C_ALPHA' then
  fail('current channel is not A after switching back')
end
if not shown_back:find('alpha-older', 1, true) or shown_back:find('beta-older', 1, true) then
  fail('switching back to A left B on screen: ' .. shown_back)
end
if state.messages[1].text ~= 'alpha-older' then
  fail('state.messages stayed on channel B after switching back')
end
local history_on_a = count_method('conversations.history')
local back_tick = vim.api.nvim_buf_get_changedtick(state.messages_buf)
ui.refresh_messages()
if count_method('conversations.history') ~= history_on_a then
  fail('same-channel refresh after a switch issued conversations.history')
end
if vim.api.nvim_buf_get_changedtick(state.messages_buf) ~= back_tick then
  fail('same-channel refresh after a switch rebuilt the message buffer')
end
if message_text() ~= shown_back then
  fail('same-channel refresh after a switch changed the message buffer')
end
line('channel_switch_restores_messages=true')

if plugin.get_state().connected then
  plugin.disconnect()
end
plugin.open()
local opened = false
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf):find('[Slack]', 1, true) then
    opened = true
    break
  end
end
if not opened then
  fail('open() returned before the Slack UI existed')
end
if not plugin.get_state().connected then
  fail('open() did not finish authentication before returning')
end
line('open_waits_for_auth_not_a_timer=true')

local function assert_slack_windows(label)
  local live = ui.get_state()
  for _, key in ipairs({ 'channels_win', 'messages_win', 'input_win' }) do
    local win = live[key]
    if type(win) ~= 'number' or not vim.api.nvim_win_is_valid(win) then
      fail(label .. ' left ' .. key .. ' invalid')
    end
  end
end
assert_slack_windows('first ui.open')
local function reopen_message_text()
  local live = ui.get_state()
  if not live.messages_buf or not vim.api.nvim_buf_is_valid(live.messages_buf) then
    return ''
  end
  return table.concat(vim.api.nvim_buf_get_lines(live.messages_buf, 0, -1, false), '\n')
end
local reopen_history = count_method('conversations.history')
local reopened = reopen_message_text()
if not reopened:find('alpha-older', 1, true) then
  fail('ui.open left the new message buffer empty: [' .. reopened .. ']')
end
ui.open()
assert_slack_windows('second ui.open')
reopened = reopen_message_text()
if not reopened:find('alpha-older', 1, true) then
  fail('second ui.open left the message buffer empty: [' .. reopened .. ']')
end
state.channels = { channel_a }
state.channel_cursor = 1
state.current_channel = channel_a
ui.open_channel()
reopened = reopen_message_text()
if not reopened:find('alpha-older', 1, true) or reopened:find('beta-older', 1, true) then
  fail('open_channel after reopen did not keep channel A: [' .. reopened .. ']')
end
ui.refresh_messages()
if count_method('conversations.history') ~= reopen_history then
  fail('refresh of the channel already on screen issued conversations.history')
end
if reopen_message_text() ~= reopened then
  fail('refresh of the channel already on screen changed the message buffer')
end
line('reopen_keeps_windows=true')
line('reopen_shows_open_channel=true')

for _, call in ipairs(calls()) do
  if argv_of(call):find(dummy, 1, true) then
    fail('a curl child cmdline contains the dummy bearer')
  end
end
line('all_cmdlines_lack_bearer=true')
line('OK')

local text = table.concat(report, '\n') .. '\n'
if out_path and out_path ~= '' then
  vim.fn.writefile(vim.split(text, '\n', { plain = true }), out_path)
end
io.stdout:write(text)
io.stdout:flush()
vim.cmd('qa!')
