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

if not vim.api.nvim_get_option_value('relativenumber', { win = state.messages_win }) then
  fail('chat pane has no relative numbers')
end

-- Slack must not own Ctrl-hjkl. vim-tmux-navigator moves to the next Neovim
-- window and, when that window does not change, forwards the key to tmux.
local function captures_ctrl_move(win)
  vim.api.nvim_set_current_win(win)
  for _, mode in ipairs({ 'n', 'i' }) do
    for _, dir in ipairs({ 'h', 'j', 'k', 'l' }) do
      local map = vim.fn.maparg('<C-' .. dir .. '>', mode, false, true)
      if map.buffer == 1 then
        return mode .. ' <C-' .. dir .. '>'
      end
    end
  end
end

for _, win in ipairs({ state.channels_win, state.messages_win, state.input_win }) do
  local owned = captures_ctrl_move(win)
  if owned then
    fail('slack captured ' .. owned)
  end
end

vim.api.nvim_set_current_win(state.messages_win)
local plain_h = vim.fn.maparg('h', 'n', false, true)
if plain_h.buffer == 1 then
  fail('h still leaves the chat')
end
local back = vim.fn.maparg('n', 'n', false, true)
if back.buffer ~= 1 then
  fail('n no longer leaves a thread')
end
local old_back = vim.fn.maparg('b', 'n', false, true)
if old_back.buffer == 1 then
  fail('b still leaves a thread')
end

local function go(dir)
  vim.cmd('wincmd ' .. dir)
  return vim.api.nvim_get_current_win()
end

vim.api.nvim_set_current_win(state.messages_win)
if go('h') ~= state.channels_win then
  fail('left from the chat did not land on the channel list')
end
if go('h') ~= state.channels_win then
  fail('left from the channel list is not the Neovim edge')
end
vim.api.nvim_set_current_win(state.messages_win)
if go('j') ~= state.input_win then
  fail('down from the chat did not land on the composer')
end
if go('j') ~= state.input_win then
  fail('down from the composer is not the Neovim edge')
end
if go('k') ~= state.messages_win then
  fail('up from the composer did not land on the chat')
end
if go('l') ~= state.messages_win then
  fail('right from the chat is not the Neovim edge')
end
line('panel_nav=true')

vim.api.nvim_set_current_win(state.messages_win)
for _, key in ipairs({ 'i', 'a', 'I', 'A', 'o', 'O', '<Insert>' }) do
  local map = vim.fn.maparg(key, 'n', false, true)
  if map.buffer ~= 1 then
    fail(key .. ' in the chat does not open the composer')
  end
end
-- Headless Neovim stays in normal mode, so record the insert command itself.
local requested_insert = false
local original_cmd = vim.cmd
vim.cmd = setmetatable({}, {
  __call = function(_, command)
    if type(command) == 'string' and command:find('startinsert', 1, true) then
      requested_insert = true
    end
    return original_cmd(command)
  end,
  __index = original_cmd,
})
vim.api.nvim_feedkeys('i', 'x', false)
vim.cmd = original_cmd
if vim.api.nvim_get_current_win() ~= state.input_win then
  fail('i in the chat stayed in the chat')
end
if not requested_insert then
  fail('composer was not put into insert mode')
end
local drafted = table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
if drafted ~= '' then
  fail('opening the composer inserted text: ' .. drafted)
end
vim.cmd('stopinsert')
line('chat_insert_opens_composer=true')

local typed = table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
if typed:find('Type your message', 1, true) then
  fail('placeholder is real input text: ' .. typed)
end
local prompt_ns = vim.api.nvim_create_namespace('slack_input')
local prompt_marks = vim.api.nvim_buf_get_extmarks(state.input_buf, prompt_ns, 0, -1, { details = true })
local saw_prompt = false
for _, mark in ipairs(prompt_marks) do
  local virt = mark[4].virt_text
  if virt and virt[1] and virt[1][1] == 'Type your message...' then
    saw_prompt = true
  end
end
if not saw_prompt then
  fail('empty composer is missing the placeholder hint')
end
vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'df' })
vim.api.nvim_exec_autocmds('TextChangedI', { buffer = state.input_buf })
typed = table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
if typed ~= 'df' then
  fail('typing kept the placeholder: ' .. typed)
end
prompt_marks = vim.api.nvim_buf_get_extmarks(state.input_buf, prompt_ns, 0, -1, { details = true })
for _, mark in ipairs(prompt_marks) do
  local virt = mark[4].virt_text
  if virt and virt[1] and tostring(virt[1][1]):find('Type your message', 1, true) then
    fail('placeholder stayed on screen after typing')
  end
end
vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
line('placeholder_is_hint=true')

local function channel_width()
  return vim.api.nvim_win_get_width(state.channels_win)
end
if channel_width() ~= 30 then
  fail('channel column opened at width ' .. channel_width())
end
line('channel_width=' .. channel_width())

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

local mentions = require('nvim-slack.ui.mentions')
local zed_item = nil
for _, item in ipairs(mentions.items()) do
  if item.user_data == 'U_ZED' and item.word == '@Zed' then
    zed_item = item
  end
end
if not zed_item then
  fail('mention menu is missing @Zed')
end
if users.resolve_mention('zed') ~= 'U_ZED' or users.resolve_mention('Zed') ~= 'U_ZED' then
  fail('typed name did not resolve to Zed')
end
if users.resolve_mention('here') ~= '!here' then
  fail('@here did not resolve')
end
if users.resolve_mention('nope') ~= nil then
  fail('unknown mention resolved')
end

local function mention_autocmd(event)
  return #vim.api.nvim_get_autocmds({ event = event, buffer = state.input_buf }) > 0
end
if not mention_autocmd('InsertCharPre') then
  fail('typing @ does not open mention completion')
end

vim.api.nvim_set_current_win(state.input_win)
vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'ping @Zed' })
vim.api.nvim_win_set_cursor(state.input_win, { 1, #'ping @Zed' })
mentions.remember(state.input_buf, 'U_ZED', '@Zed')
local expanded = mentions.expand(state.input_buf)
if expanded ~= 'ping <@U_ZED>' then
  fail('picked mention was not sent as a Slack mention: ' .. expanded)
end
vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'ping @zed and @here mail a@zed.com @nope' })
expanded = mentions.expand(state.input_buf)
if expanded ~= 'ping <@U_ZED> and <!here> mail a@zed.com @nope' then
  fail('typed mentions were not converted: ' .. expanded)
end
vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
ui.paint_input_prompt()
line('mention_complete=true')

local function hl_groups(buf, ns_name)
  local found = {}
  local ns = vim.api.nvim_create_namespace(ns_name)
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    local group = mark[4].hl_group
    if group then
      found[group] = true
    end
  end
  return found
end

local function hl_fg(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false }).fg
end

local channel_hl = hl_groups(state.channels_buf, 'slack_channels')
if not channel_hl.SlackDm then
  fail('direct messages are not colored')
end
if not hl_fg('SlackDm') or hl_fg('SlackDm') == hl_fg('Normal') then
  fail('direct message color matches the body text')
end
line('channel_colors=true')

state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.view_mode = 'channel'
state.thread_parent = nil
state.messages = {
  {
    type = 'message',
    user = 'U_ZED',
    text = "<@U_ZED> please review the notes against <#C_ALPHA|alpha>",
    ts = '1.000',
  },
}
ui.render_messages()
local mentioned = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
line('MENTION ' .. mentioned)
if mentioned:find('<@U_ZED>', 1, true) or mentioned:find('<#C_ALPHA', 1, true) then
  fail('chat left a raw Slack reference: ' .. mentioned)
end
if not mentioned:find('@Zed', 1, true) then
  fail('user mention did not become the display name: ' .. mentioned)
end
if not mentioned:find('#alpha', 1, true) then
  fail('channel mention did not become the channel name: ' .. mentioned)
end
local labeled = require('nvim-slack.utils').format_references("<@U_OTHER|ada> please review the notes")
if labeled ~= "@ada please review the notes" then
  fail('labeled mention did not use the Slack label: ' .. labeled)
end
line('mentions_resolved=true')

local spaced, _, spans = require('nvim-slack.utils').format_references('<@U_QUINN|Mina Cole> hello')
if spaced ~= '@Mina Cole hello' then
  fail('spaced display name was split: ' .. tostring(spaced))
end
if not spans or not spans[1] or spans[1][1] ~= 0 or spans[1][2] ~= #'@Mina Cole' then
  fail('spaced display name span is wrong')
end
state.messages = {
  {
    type = 'message',
    user = 'U_ZED',
    text = '<@U_QUINN|Mina Cole> hello',
    ts = '1.050',
  },
}
ui.render_messages()
local spaced_lines = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
local spaced_row, spaced_line
for i, row in ipairs(spaced_lines) do
  if row:find('@Mina Cole', 1, true) then
    spaced_row = i
    spaced_line = row
  end
end
if not spaced_row then
  fail('chat did not show @Mina Cole')
end
local mention_at = spaced_line:find('@Mina Cole', 1, true)
local mention_ns = vim.api.nvim_create_namespace('slack_messages')
local mention_marks = vim.api.nvim_buf_get_extmarks(state.messages_buf, mention_ns, 0, -1, { details = true })
local covered = false
for _, mark in ipairs(mention_marks) do
  local details = mark[4]
  if mark[2] == spaced_row - 1 and details.hl_group == 'SlackMention' then
    local start_col = mark[3]
    local end_col = details.end_col or start_col
    if start_col <= mention_at - 1 and end_col >= mention_at - 1 + #'@Mina Cole' then
      covered = true
    end
  end
end
if not covered then
  fail('mention color stopped before the space in @Mina Cole')
end
line('spaced_names_colored=true')

local utils = require('nvim-slack.utils')
local function expect_link(raw, want)
  local got = utils.format_references(raw)
  if got ~= want then
    fail('link text: ' .. tostring(got) .. ' from ' .. raw)
  end
end
expect_link(
  '<https://example.com/notes|example.com/notes>',
  'https://example.com/notes'
)
expect_link('<https://example.com/docs?x=1|the docs>', 'https://example.com/docs?x=1')
expect_link('<https://example.com/plain>', 'https://example.com/plain')
expect_link('<mailto:a@b.com|write me>', 'a@b.com')
state.messages = {
  {
    type = 'message',
    user = 'U_ZED',
    text = '<@U_OTHER|ada> <https://example.com/notes|example.com/notes>',
    ts = '1.100',
  },
}
ui.render_messages()
local linked = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
if not linked:find('https://example.com/notes', 1, true) then
  fail('chat hid the url behind its label: ' .. linked)
end
if linked:find('<http', 1, true) or linked:find('|example', 1, true) then
  fail('chat left link markup in the message: ' .. linked)
end
line('links_are_urls=true')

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

local message_hl = hl_groups(state.messages_buf, 'slack_messages')
if not message_hl.SlackUser or not message_hl.SlackTime then
  fail('message names and times are not colored')
end
if not hl_fg('SlackUser') or not hl_fg('SlackTime') or hl_fg('SlackUser') == hl_fg('SlackTime') then
  fail('names and times use the same color')
end
if hl_fg('SlackUser') == hl_fg('Normal') then
  fail('names use the same color as the message text')
end
line('message_colors=true')

state.messages = {
  { type = 'message', user = 'U_SELF', text = 'mine', ts = '1.000' },
  { type = 'message', user = 'U_ZED', text = 'theirs', ts = '2.000' },
}
ui.render_messages()
local people = hl_groups(state.messages_buf, 'slack_messages')
if not people.SlackSelf or not people.SlackUser then
  fail('own messages and other people share one name color')
end
if not hl_fg('SlackSelf') or hl_fg('SlackSelf') == hl_fg('SlackUser') or hl_fg('SlackSelf') == hl_fg('Normal') then
  fail('own name color is not distinct')
end
line('self_color=true')

vim.api.nvim_set_current_win(state.channels_win)
local channel_j = vim.fn.maparg('j', 'n', false, true)
local channel_k = vim.fn.maparg('k', 'n', false, true)
if channel_j.buffer == 1 or channel_k.buffer == 1 then
  fail('channel list still maps j or k away from the cursor')
end
state.channels = {
  { id = 'C_ALPHA', name = 'alpha' },
  { id = 'C_BETA', name = 'beta' },
}
state.filter_query = nil
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
ui.render_channels()
local channel_rows = vim.api.nvim_buf_get_lines(state.channels_buf, 0, -1, false)
local beta_line = nil
for i, row in ipairs(channel_rows) do
  if row:find('▸', 1, true) then
    fail('channel list still draws a pointer: ' .. row)
  end
  if row:find('#beta', 1, true) then
    beta_line = i
  end
end
if not beta_line then
  fail('channel list is missing #beta')
end
vim.api.nvim_win_set_cursor(state.channels_win, { beta_line, 0 })
ui.open_channel_at_cursor()
if not state.current_channel or state.current_channel.id ~= 'C_BETA' then
  fail('enter did not open the channel under the cursor')
end
line('channel_cursor_is_nvim=true')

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
if found:find('▸', 1, true) then
  fail('finder still draws a pointer: ' .. found)
end
local first = nil
for _, row in ipairs(vim.split(found, '\n', { plain = true })) do
  if row:find('#', 1, true) then
    first = row
    break
  end
end
if not first or not first:find('#beta', 1, true) then
  fail('filter did not rank beta first: ' .. found)
end
for _, row in ipairs(vim.split(found, '\n', { plain = true })) do
  local name = row:match('#(%S+)')
  if name == 'alpha' then
    fail('filter kept alpha for query bet: ' .. found)
  end
end
local filter_cursor_line = vim.api.nvim_win_get_cursor(state.channels_win)[1]
local filter_cursor_text = vim.api.nvim_buf_get_lines(state.channels_buf, filter_cursor_line - 1, filter_cursor_line, false)[1] or ''
if not filter_cursor_text:find('#beta', 1, true) then
  fail('finder left the cursor off beta: ' .. filter_cursor_text)
end
ui.accept_channel_filter()
if channel_width() ~= 30 then
  fail('channel column grew to ' .. channel_width() .. ' after the finder closed')
end
if not vim.api.nvim_get_option_value('winfixwidth', { win = state.channels_win }) then
  fail('channel column is not width-locked')
end
line('channel_width_after_finder=' .. channel_width())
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

local function call_set()
  local seen = {}
  for _, name in ipairs(vim.fn.readdir(call_dir)) do
    seen[name] = true
  end
  return seen
end

local function new_calls(seen)
  local bodies = {}
  for _, name in ipairs(vim.fn.readdir(call_dir)) do
    if not seen[name] then
      table.insert(bodies, table.concat(vim.fn.readfile(call_dir .. '/' .. name), '\n'))
    end
  end
  return bodies
end

vim.api.nvim_set_current_win(state.messages_win)
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.view_mode = 'channel'
state.thread_parent = nil
state.selected_message = { ts = '10.000', user = 'U_ZED', text = 'hello' }
state.messages = {
  { type = 'message', user = 'U_ZED', text = 'stale-line', ts = '1.000' },
}
ui.render_messages()
local reload_ok, reload_err = pcall(vim.cmd, 'edit')
if not reload_ok then
  fail(':e failed: ' .. tostring(reload_err))
end
local reloaded = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
if reloaded:find('stale-line', 1, true) or not reloaded:find('hello', 1, true) then
  fail(':e did not load the latest messages: ' .. reloaded)
end
if reloaded:find('▸', 1, true) then
  fail(':e drew a selection arrow: ' .. reloaded)
end
local function selection_bar(buf)
  local namespaces = {
    vim.api.nvim_create_namespace('slack_selection'),
    vim.api.nvim_create_namespace('slack_messages'),
  }
  for _, ns in ipairs(namespaces) do
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    for _, mark in ipairs(marks) do
      if mark[4].line_hl_group == 'SlackLine' then
        return true
      end
    end
  end
  return false
end
if selection_bar(state.messages_buf) then
  fail(':e left the reloaded message highlighted')
end
line('edit_reloads_chat=true')
line('reload_leaves_no_selection_mark=true')

state.view_mode = 'thread'
state.thread_parent = { ts = '1.000', user = 'U_ZED', text = 'parent snippet here' }
local seen = call_set()
reload_ok, reload_err = pcall(vim.cmd, 'edit')
if not reload_ok then
  fail(':e in a thread failed: ' .. tostring(reload_err))
end
local fetched_replies = false
for _, body in ipairs(new_calls(seen)) do
  if body:find('conversations.replies', 1, true) then
    fetched_replies = true
  end
end
if not fetched_replies then
  fail(':e in a thread did not fetch replies')
end
if state.view_mode ~= 'thread' then
  fail(':e left the thread')
end
line('edit_reloads_thread=true')

local picker = require('nvim-slack.ui.reactions')
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.view_mode = 'channel'
state.selected_message = {
  ts = '3.000',
  user = 'U_ZED',
  text = 'react to me',
  reactions = {
    { name = 'thumbsup', count = 1, users = { 'U_SELF' } },
    { name = 'eyes', count = 1, users = { 'U_OTHER' } },
  },
}
local function choice_names(rows)
  local names = {}
  for _, item in ipairs(rows) do
    table.insert(names, item.kind .. ':' .. item.name)
  end
  return table.concat(names, ',')
end
local empty_pick = picker.choices(state.selected_message, '')
if not empty_pick[1] or empty_pick[1].kind ~= 'remove' or empty_pick[1].name ~= 'thumbsup' then
  fail('remove is not the first reaction option: ' .. choice_names(empty_pick))
end
for _, item in ipairs(empty_pick) do
  if item.kind == 'remove' and item.name == 'eyes' then
    fail('someone else\'s reaction was offered as remove')
  end
end
local eye_pick = picker.choices(state.selected_message, 'eye')
if not eye_pick[1] or eye_pick[1].kind ~= 'add' or eye_pick[1].name ~= 'eyes' then
  fail('emoji search did not rank eyes first: ' .. choice_names(eye_pick))
end
local thumb_pick = picker.choices(state.selected_message, 'thumb')
if not thumb_pick[1] or thumb_pick[1].kind ~= 'remove' or thumb_pick[1].name ~= 'thumbsup' then
  fail('emoji search did not keep remove first: ' .. choice_names(thumb_pick))
end
vim.api.nvim_set_current_win(state.messages_win)
picker.open()
local shown = picker.visible_labels()
if not shown[1] or not shown[1]:find('remove', 1, true) or not shown[1]:find('thumbsup', 1, true) then
  fail('picker did not show remove first: ' .. tostring(shown[1]))
end
local seen_calls = call_set()
picker.accept()
local removed = false
for _, body in ipairs(new_calls(seen_calls)) do
  if body:find('reactions.remove', 1, true) and body:find('name=thumbsup', 1, true) then
    removed = true
  end
end
if not removed then
  fail('enter did not remove the reaction')
end
line('reaction_picker=true')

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
