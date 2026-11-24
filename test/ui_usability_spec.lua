-- Channel names, composer height, fuzzy finder, location bar, and j/k motion.
-- A curl stub stands in for Slack. The real token file is not read.
--
-- Run:
--   nvim --clean --headless -u NONE --cmd 'set rtp^=<plugin-root>' \
--     -c 'luafile test/ui_usability_spec.lua'

local dummy = 'xoxp-dummy-not-a-secret'
local report = {}

local function line(s)
  table.insert(report, s)
end

local function finish(ok)
  local text = table.concat(report, '\n') .. '\n'
  io.stdout:write(text)
  io.stdout:flush()
  if ok then
    vim.cmd('qa!')
  end
  vim.cmd('cquit 1')
end

local function fail(msg)
  line('FAIL ' .. msg)
  finish(false)
end

local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch, 'p')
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
open(os.path.join(call_dir, "call-%d.txt" % n), "w").write("ARGV\n" + text_argv + "\nSTDIN\n" + stdin.decode("utf-8", "replace") + "\n")
body = '{"ok":true,"user_id":"U_SELF","user":"self","team_id":"T1","team":"Team"}'
if "users.list" in text_argv:
    body = '{"ok":true,"members":[{"id":"U_ZED","name":"zed","real_name":"Zed Person","profile":{"display_name":"Zed"}}]}'
elif "conversations.history" in text_argv or "conversations.replies" in text_argv:
    body = '{"ok":true,"has_more":false,"messages":[{"type":"message","user":"U_ZED","text":"hello","ts":"10.000"}]}'
sys.stdout.write(body + "\n200")
]]
vim.fn.writefile(vim.split(stub_src, '\n', { plain = true }), stub)
vim.fn.setfperm(stub, 'rwxr-xr-x')
vim.env.NVIM_SLACK_CURL_CALLS = call_dir
vim.env.PATH = stub_dir .. ':' .. vim.env.PATH
vim.env.SLACK_APP_TOKEN = dummy

vim.o.columns = 120
vim.o.lines = 40
vim.o.equalalways = true

local plugin = require('nvim-slack')
plugin.setup({})
plugin.open()

local ui = require('nvim-slack.ui.buffer')
local state = ui.get_state()
if not state.input_win or not vim.api.nvim_win_is_valid(state.input_win) then
  fail('input window missing after open')
end
local input_height = vim.api.nvim_win_get_height(state.input_win)
line('input_height=' .. input_height)
if input_height ~= 1 then
  fail('composer opened at height ' .. input_height)
end
if not vim.api.nvim_get_option_value('winfixheight', { win = state.input_win }) then
  fail('composer is not height-locked')
end
vim.api.nvim_win_set_height(state.input_win, 12)
vim.api.nvim_exec_autocmds('VimResized', { modeline = false })
input_height = vim.api.nvim_win_get_height(state.input_win)
line('input_height_after_resize=' .. input_height)
if input_height ~= 1 then
  fail('composer grew to ' .. input_height .. ' when the window changed')
end
line('composer_stays_one_line=true')

local users = require('nvim-slack.api.users')
users.clear_cache()
state.channels = {
  { id = 'D_ZED', is_im = true, user = 'U_ZED', has_unreads = false },
}
state.channel_cursor = 1
state.filter_query = nil
ui.render_channels()
local function channel_text()
  return table.concat(vim.api.nvim_buf_get_lines(state.channels_buf, 0, -1, false), '\n')
end
local before = channel_text()
line('ROWS_BEFORE')
line(before)
if before:find('U_ZED', 1, true) then
  fail('sidebar showed the raw user id before names loaded')
end
if not before:find('@%.%.%.', 1, false) then
  fail('sidebar did not show a pending name: ' .. before)
end

users.populate_cache(function() end)
local named = false
vim.wait(1000, function()
  named = channel_text():find('zed', 1, true) ~= nil
  return named
end)
line('ROWS_AFTER')
line(channel_text())
if not named then
  fail('sidebar did not replace the pending name after users.list')
end
line('names_without_moving=true')

state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.view_mode = 'channel'
state.thread_parent = nil
state.follow_bottom = false
state.selected_message = nil
state.messages = {
  { type = 'message', user = 'U_ZED', text = 'line-one', ts = '1.000' },
  { type = 'message', user = 'U_ZED', text = 'line-two', ts = '2.000' },
}
ui.render_messages()
vim.api.nvim_set_current_win(state.messages_win)
vim.api.nvim_win_set_cursor(state.messages_win, { 1, 0 })
local tick = vim.api.nvim_buf_get_changedtick(state.messages_buf)
local before_line = vim.api.nvim_win_get_cursor(state.messages_win)[1]
ui.move_message_cursor(1)
local after_line = vim.api.nvim_win_get_cursor(state.messages_win)[1]
local moved = vim.api.nvim_buf_get_lines(state.messages_buf, after_line - 1, after_line, false)[1] or ''
line('cursor ' .. before_line .. ' -> ' .. after_line .. ' text=' .. moved)
if vim.api.nvim_get_option_value('scrolloff', { win = state.messages_win }) ~= 0 then
  fail('message pane still uses the global scrolloff')
end
if after_line ~= before_line + 1 then
  fail('j jumped ' .. (after_line - before_line) .. ' lines')
end
if vim.api.nvim_buf_get_changedtick(state.messages_buf) ~= tick then
  fail('j rebuilt the message buffer')
end
if not moved:find('line-one', 1, true) or moved:find('line-two', 1, true) then
  fail('j did not land on the next screen line: ' .. moved)
end
line('jk_moves_one_line=true')

state.channels = {
  { id = 'C_ALPHA', name = 'alpha' },
  { id = 'C_BETA', name = 'beta' },
  { id = 'C_ALPHABET', name = 'alphabet' },
}
state.current_channel = nil
ui.open_channel_finder()
if not state.filter_win or not vim.api.nvim_win_is_valid(state.filter_win) then
  fail('finder window did not open on the channel list')
end
if vim.api.nvim_win_get_height(state.filter_win) ~= 1 then
  fail('finder window is ' .. vim.api.nvim_win_get_height(state.filter_win) .. ' lines')
end
vim.api.nvim_buf_set_lines(state.filter_buf, 0, -1, false, { 'bet' })
vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.filter_buf })
local found = channel_text()
line('FILTER')
line(found)
local first = found:match('▸ ([^\n]+)')
if first ~= '#beta' then
  fail('filter did not rank beta first: ' .. found)
end
if found:find('#alpha\n', 1, true) or found:find('▸ #alpha', 1, true) then
  fail('filter kept alpha for query bet: ' .. found)
end
ui.accept_channel_filter()
if not state.current_channel or state.current_channel.id ~= 'C_BETA' then
  fail('enter did not open the filtered channel')
end
local shown = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
if not shown:find('hello', 1, true) then
  fail('opening the filtered channel did not show its chat')
end
line('finder_opens_chat=true')

state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.view_mode = 'thread'
state.thread_parent = { ts = '1.000', user = 'U_ZED', text = 'parent snippet here' }
state.thread_messages = {
  { type = 'message', user = 'U_ZED', text = 'parent snippet here', ts = '1.000' },
  { type = 'message', user = 'U_ZED', text = 'reply body', ts = '2.000' },
}
state.follow_bottom = true
ui.render_thread()
local bar = vim.api.nvim_get_option_value('winbar', { win = state.messages_win })
line('WINBAR ' .. bar)
if not bar:find('#alpha', 1, true) or not bar:find('parent snippet here', 1, true) or not bar:find('›', 1, true) then
  fail('location bar is missing the channel or the thread: ' .. bar)
end
line('location_bar=true')

for _, call in ipairs(vim.fn.readdir(call_dir)) do
  local body = table.concat(vim.fn.readfile(call_dir .. '/' .. call), '\n')
  if body:find(dummy, 1, true) and body:find('ARGV', 1, true) then
    local argv = body:match('ARGV\n(.-)\nSTDIN') or ''
    if argv:find(dummy, 1, true) then
      fail('curl argv contains the dummy bearer')
    end
  end
end

line('OK')
finish(true)
