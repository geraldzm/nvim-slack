-- Channel names, composer height, location bar, and j/k motion.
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
import json, os, sys, time, urllib.parse, base64
call_dir = os.environ["NVIM_SLACK_CURL_CALLS"]
os.makedirs(call_dir, exist_ok=True)
argv = open("/proc/self/cmdline", "rb").read().split(b"\0")
stdin = sys.stdin.buffer.read()
text_argv = "\n".join(a.decode("utf-8", "replace") for a in argv)
text_stdin = stdin.decode("utf-8", "replace")
# The upload URL is curl config on stdin. Image bytes are --data-binary @file.
raw = stdin
for i, arg in enumerate(argv):
    text = arg.decode("utf-8", "replace")
    if text == "--data-binary" and i + 1 < len(argv):
        src = argv[i + 1].decode("utf-8", "replace")
        if src.startswith("@") and src != "@-":
            try:
                raw = open(src[1:], "rb").read()
            except OSError:
                raw = b""
        break
# Two downloads can start together. A shared counter would drop one of them.
raw_b64 = base64.b64encode(raw).decode("ascii")
body = ("ARGV\n" + text_argv + "\nSTDIN\n" + text_stdin + "\nB64\n" + raw_b64 + "\n").encode("utf-8", "replace")
for seq in range(1000):
    path = os.path.join(call_dir, "call-%d-%d-%d.txt" % (os.getpid(), time.time_ns(), seq))
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        continue
    os.write(fd, body)
    os.close(fd)
    break
args = [a.decode("utf-8", "replace") for a in argv if a]
for i, arg in enumerate(args):
    if arg == "-o" and i + 1 < len(args):
        open(args[i + 1], "wb").write(b"PK\x03\x04zip")
def slack_form(name):
    for i, arg in enumerate(args):
        if arg == "-d" and i + 1 < len(args):
            found = urllib.parse.parse_qs(args[i + 1], keep_blank_values=True).get(name) or []
            if found:
                return found[0]
    return ""

def thread_fixture_body():
    path = os.environ.get("NVIM_SLACK_THREAD_FIXTURE") or ""
    if not path or not os.path.exists(path):
        return None
    try:
        fixture = json.load(open(path))
    except Exception:
        return None
    channel = slack_form("channel")
    msgs = fixture.get(channel)
    if not isinstance(msgs, list):
        return None
    if "conversations.replies" in text_argv:
        want = slack_form("ts")
        parent = None
        for msg in msgs:
            if str(msg.get("ts")) == want:
                parent = dict(msg)
                break
        if parent is None:
            return None
        parent["subscribed"] = True
        parent["unread_count"] = 1
        parent["last_read"] = str(parent.get("ts") or "")
        parent["thread_ts"] = str(parent.get("ts") or "")
        return json.dumps({"ok": True, "messages": [parent]})
    if "conversations.history" in text_argv:
        history = []
        for msg in msgs:
            item = dict(msg)
            item.pop("unread_count", None)
            item.pop("subscribed", None)
            item.pop("last_read", None)
            history.append(item)
        history.reverse()
        return json.dumps({"ok": True, "has_more": False, "messages": history})
    return None

body = '{"ok":true,"user_id":"U_SELF","user":"self","team_id":"T1","team":"Team"}'
fixed = thread_fixture_body()
if fixed is not None:
    body = fixed
elif "auth.test" in text_argv and "xoxp-dummy-workspace-beta" in text_stdin:
    body = '{"ok":true,"user_id":"U_BETA","user":"beta","team_id":"T_BETA","team":"Beta Team"}'
elif "auth.test" in text_argv and "xoxp-dummy-workspace-broken" in text_stdin:
    body = '{"ok":false,"error":"invalid_auth"}'
elif "auth.test" in text_argv:
    body = json.dumps({
        "ok": True,
        "user_id": "U_SELF",
        "user": "self",
        "team_id": "T1",
        "team": "Team",
        "url": "https://" + "team" + ".slack.com/",
    })
elif "conversations.list" in text_argv and "xoxp-dummy-workspace-beta" in text_stdin:
    body = '{"ok":true,"channels":[{"id":"C_BETAWS","name":"beta-room","has_unreads":true},{"id":"D_NIA","is_im":true,"user":"U_NIA"}]}'
elif "conversations.list" in text_argv and os.environ.get("NVIM_SLACK_LIST_THREADS") == "1":
    body = json.dumps({"ok": True, "channels": [
        {"id": "C_STALE", "name": "a-stale"},
        {"id": "C_MID", "name": "b-mid"},
        {"id": "C_FRESH", "name": "c-fresh"},
    ]})
elif "users.list" in text_argv and "xoxp-dummy-workspace-beta" in text_stdin:
    body = '{"ok":true,"members":[{"id":"U_NIA","name":"nia","real_name":"Nia West","profile":{"display_name":"Nia West"}}]}'
elif "users.list" in text_argv:
    body = '{"ok":true,"members":[{"id":"U_ZED","name":"zed","real_name":"Zed Person","profile":{"display_name":"Zed"}},{"id":"U_QUINN","name":"mina","real_name":"Mina Cole","profile":{"display_name":"Mina Cole"}},{"id":"U_OMAR","name":"omar","real_name":"Omar Hale","profile":{"display_name":"Omar Hale (Northwind)"}},{"id":"U_SELF","name":"self","real_name":"Self Person","profile":{"display_name":"Self Person"}}]}'
elif "files.info" in text_argv:
    body = '{"ok":true,"file":{"id":"F_ONLY","name":"alone.zip","size":5,"mode":"hosted","is_external":false,"url_private_download":"https://files.slack.com/files-pri/T1-F_ONLY/download/alone.zip"}}'
elif "conversations.replies" in text_argv and "C_UNREAD" in text_argv:
    if slack_form("cursor") == "lab-tail":
        body = json.dumps({"ok": True, "has_more": False, "messages": [
            {"type": "message", "user": "U_ZED", "text": "early lab note", "ts": "1700000003.000100", "thread_ts": "1700000000.000100"},
            {"type": "message", "subtype": "channel_join", "user": "U_ZED", "text": "joined the lab thread", "ts": "1700000004.000100", "thread_ts": "1700000000.000100"},
        ]})
    else:
        body = json.dumps({"ok": True, "has_more": True, "response_metadata": {"next_cursor": "lab-tail"}, "messages": [
            {"type": "message", "user": "U_SELF", "text": "the lab notes are in the bundle", "ts": "1700000000.000100", "thread_ts": "1700000000.000100", "reply_count": 2, "latest_reply": "1700000005.000100", "subscribed": True, "last_read": "1700000001.000100", "unread_count": 2},
            {"type": "message", "user": "U_QUINN", "text": "latest lab reply", "ts": "1700000005.000100", "thread_ts": "1700000000.000100"},
        ]})
elif "conversations.history" in text_argv and "C_UNREAD" in text_argv:
    body = '{"ok":true,"messages":[{"type":"message","user":"U_SELF","text":"the lab notes are in the bundle","ts":"1700000000.000100","thread_ts":"1700000000.000100","reply_count":2,"latest_reply":"1700000005.000100"}]}'
elif "conversations.replies" in text_argv and "C_OLDER" in text_argv:
    body = '{"ok":true,"messages":[{"type":"message","user":"U_ZED","text":"earlier question","ts":"1690000000.000100","thread_ts":"1690000000.000100","reply_count":1,"latest_reply":"1690000000.000200","subscribed":true,"last_read":"1690000000.000100","unread_count":1}]}'
elif "conversations.history" in text_argv and "C_OLDER" in text_argv:
    body = '{"ok":true,"messages":[{"type":"message","user":"U_ZED","text":"earlier question","ts":"1690000000.000100","thread_ts":"1690000000.000100","reply_count":1,"latest_reply":"1690000000.000200"}]}'
elif "conversations.replies" in text_argv and "C_QUIET" in text_argv:
    body = '{"ok":true,"messages":[{"type":"message","user":"U_ZED","text":"old thread","ts":"1600000000.000100","thread_ts":"1600000000.000100","reply_count":4,"latest_reply":"1600000009.000100","subscribed":false,"last_read":"1600000009.000100","unread_count":0}]}'
elif "conversations.history" in text_argv and "C_QUIET" in text_argv:
    body = '{"ok":true,"messages":[{"type":"message","user":"U_ZED","text":"old thread","ts":"1600000000.000100","thread_ts":"1600000000.000100","reply_count":4,"latest_reply":"1600000009.000100"}]}'
elif "search.messages" in text_argv:
    query = slack_form("query")
    if os.environ.get("NVIM_SLACK_RECENT_SEARCH") == "1" and query == "is:thread":
        body = json.dumps({"ok": True, "messages": {"matches": [
            {
                "type": "message",
                "user": "U_ZED",
                "text": "newer reply on the recent thread",
                "ts": "3000000002.000100",
                "thread_ts": "3000000000.000100",
                "channel": {"id": "C_RECENT", "name": "recent"},
            },
            {
                "type": "message",
                "user": "U_QUINN",
                "text": "older reply on the other thread",
                "ts": "3000000001.000100",
                "thread_ts": "2900000000.000100",
                "channel": "C_RECENT",
            },
            {
                "type": "message",
                "user": "U_ZED",
                "text": "linked reply only",
                "ts": "2800000001.000100",
                "channel": {"id": "C_RECENT", "name": "recent"},
                "permalink": "https://slack.example/archives/C_RECENT/p280?thread_ts=2800000000.000100&cid=C_RECENT",
            },
        ]}})
    elif query == "rejected-scope" or query == "ledger":
        body = '{"ok":false,"error":"missing_scope"}'
    elif query == "notes deploy":
        body = json.dumps({"ok": True, "messages": {"matches": [
            {
                "type": "message",
                "user": "U_ZED",
                "username": "zed",
                "text": "ship the deploy notes tonight",
                "ts": "1800000001.000100",
                "channel": {"id": "C_SEARCH", "name": "searchlab"},
            },
            {
                "type": "message",
                "user": "U_ZED",
                "username": "zed",
                "text": "unrelated beta line",
                "ts": "1800000003.000100",
                "channel": {"id": "C_BETA", "name": "beta"},
            },
        ]}})
    elif query == "reply billing":
        body = json.dumps({"ok": True, "messages": {"matches": [
            {
                "type": "message",
                "user": "U_QUINN",
                "username": "mina",
                "text": "the billing reply you wanted",
                "ts": "1800000011.000200",
                "thread_ts": "1800000010.000100",
                "channel": {"id": "C_THREAD", "name": "billing"},
                "permalink": "https://slack.example/archives/C_THREAD/p1?thread_ts=1800000010.000100&cid=C_THREAD",
            },
        ]}})
    else:
        body = '{"ok":true,"messages":{"matches":[]}}'
elif "conversations.history" in text_argv and slack_form("channel") == "C_SEARCH":
    if slack_form("latest") == "1800000001.000100" and slack_form("inclusive") == "true":
        body = json.dumps({"ok": True, "messages": [
            {"type": "message", "user": "U_ZED", "text": "ship the deploy notes tonight", "ts": "1800000001.000100"},
            {"type": "message", "user": "U_ZED", "text": "older search context", "ts": "1800000000.000100"},
        ]})
    else:
        newer = []
        for i in range(40, 0, -1):
            newer.append({"type": "message", "user": "U_ZED", "text": "newer deploy note %d" % i, "ts": "1800000003.%06d" % i})
        body = json.dumps({"ok": True, "has_more": False, "messages": newer + [
            {"type": "message", "user": "U_ZED", "text": "ship the deploy notes tonight", "ts": "1800000001.000100"},
            {"type": "message", "user": "U_ZED", "text": "older search context", "ts": "1800000000.000100"},
        ]})
elif "conversations.history" in text_argv and slack_form("channel") == "C_THREAD":
    body = '{"ok":true,"messages":[{"type":"message","user":"U_ZED","text":"billing channel root","ts":"1800000009.000100"}]}'
elif "conversations.replies" in text_argv and slack_form("channel") == "C_THREAD":
    parent_ts = "1800000010.000100"
    reply_ts = "1800000011.000200"
    if slack_form("ts") != parent_ts:
        body = '{"ok":true,"messages":[]}'
    else:
        parent = {"type": "message", "user": "U_ZED", "text": "billing thread started", "ts": parent_ts, "thread_ts": parent_ts}
        replies = []
        for i in range(1, 151):
            replies.append({
                "type": "message",
                "user": "U_ZED",
                "text": "filler reply %d" % i,
                "ts": "1800000010.%06d" % (i + 200),
                "thread_ts": parent_ts,
            })
        replies.append({
            "type": "message",
            "user": "U_QUINN",
            "text": "the billing reply you wanted",
            "ts": reply_ts,
            "thread_ts": parent_ts,
        })
        for i in range(1, 41):
            replies.append({
                "type": "message",
                "user": "U_ZED",
                "text": "later billing note %d" % i,
                "ts": "1800000012.%06d" % i,
                "thread_ts": parent_ts,
            })
        oldest = slack_form("oldest")
        latest = slack_form("latest")
        inclusive = slack_form("inclusive") == "true"
        thread = [parent] + replies
        # A window of only this reply hides everything sent after it.
        if oldest == reply_ts and latest == reply_ts and inclusive:
            target = replies[len(replies) - 41]
            body = json.dumps({"ok": True, "has_more": False, "messages": [parent, target]})
        elif slack_form("cursor") == "billing-tail":
            # The cursor page is the older replies. Slack's first page is the newest window.
            body = json.dumps({"ok": True, "has_more": False, "messages": [parent] + replies[:92]})
        else:
            body = json.dumps({
                "ok": True,
                "has_more": True,
                "response_metadata": {"next_cursor": "billing-tail"},
                "messages": [parent] + replies[92:],
            })
elif "files.slack.com/upload" in text_argv or "files.slack.com/upload" in text_stdin:
    body = "OK"
elif "files.getUploadURLExternal" in text_argv:
    name = slack_form("filename") or "image"
    length = slack_form("length")
    safe = "".join(ch if ch.isalnum() else "_" for ch in name)
    if length == "" or length == "0":
        body = '{"ok":false,"error":"invalid_arguments"}'
    else:
        body = json.dumps({
            "ok": True,
            "upload_url": "https://files.slack.com/upload/v1/" + safe,
            "file_id": "F_" + safe,
        })
elif "files.completeUploadExternal" in text_argv:
    if "reject-upload" in slack_form("initial_comment"):
        body = '{"ok":false,"error":"missing_scope"}'
    else:
        body = '{"ok":true,"files":[]}'
elif "conversations.history" in text_argv and slack_form("channel") == "C_SCROLL":
    msgs = []
    for i in range(40, 0, -1):
        msgs.append({"type": "message", "user": "U_ZED", "text": "scroll line %d" % i, "ts": "%d.000" % i})
    body = json.dumps({"ok": True, "has_more": False, "messages": msgs})
elif "conversations.history" in text_argv and slack_form("channel") == "C_BETAWS":
    body = '{"ok":true,"has_more":false,"messages":[{"type":"message","user":"U_NIA","text":"beta workspace chat","ts":"31.000"}]}'
elif "conversations.history" in text_argv and slack_form("channel") == "C_FALLBACK":
    body = '{"ok":true,"has_more":false,"messages":[{"type":"message","subtype":"channel_join","user":"U_ZED","text":"ledger joined","ts":"22.000"},{"type":"message","user":"U_ZED","text":"fallback ledger note","ts":"21.000"}]}'
elif "conversations.replies" in text_argv and slack_form("channel") == "C_RECENT":
    ts = slack_form("ts")
    parents = {
        "3000000000.000100": ("recent parent one", "3000000002.000100"),
        "2900000000.000100": ("recent parent two", "3000000001.000100"),
        "2800000000.000100": ("linked parent", "2800000001.000100"),
    }
    found = parents.get(ts)
    if not found:
        body = '{"ok":true,"messages":[]}'
    else:
        text, latest = found
        body = json.dumps({"ok": True, "messages": [{
            "type": "message",
            "user": "U_ZED",
            "text": text,
            "ts": ts,
            "thread_ts": ts,
            "reply_count": 2,
            "latest_reply": latest,
            "subscribed": True,
            "unread_count": 1,
        }]})
elif "conversations.history" in text_argv and slack_form("channel") == "C_PLACES":
    body = json.dumps({"ok": True, "has_more": False, "messages": [
        {"type": "message", "user": "U_ZED", "text": "place delta", "ts": "4.000"},
        {"type": "message", "user": "U_ZED", "text": "place gamma", "ts": "3.000"},
        {"type": "message", "user": "U_ZED", "text": "place beta", "ts": "2.000"},
        {"type": "message", "user": "U_ZED", "text": "place alpha", "ts": "1.000"},
    ]})
elif "conversations.history" in text_argv and slack_form("channel") == "C_OTHER":
    body = json.dumps({"ok": True, "has_more": False, "messages": [
        {"type": "message", "user": "U_ZED", "text": "other room", "ts": "9.000"},
    ]})
elif "conversations.history" in text_argv and slack_form("channel") == "C_EDITA":
    body = json.dumps({"ok": True, "has_more": False, "messages": [
        {"type": "message", "user": "U_ZED", "text": "zed note in a", "ts": "2.000"},
        {"type": "message", "user": "U_SELF", "text": "my note in a", "ts": "1.000"},
    ]})
elif "conversations.history" in text_argv and slack_form("channel") == "C_EDITB":
    body = json.dumps({"ok": True, "has_more": False, "messages": [
        {"type": "message", "user": "U_ZED", "text": "other chat text beta", "ts": "3.000"},
    ]})
elif "conversations.history" in text_argv or "conversations.replies" in text_argv:
    body = '{"ok":true,"has_more":false,"messages":[{"type":"message","user":"U_ZED","text":"hello","ts":"10.000"}]}'
sys.stdout.write(body + "\n200")
]]
vim.fn.writefile(vim.split(stub_src, '\n', { plain = true }), stub)
vim.fn.setfperm(stub, 'rwxr-xr-x')
vim.env.NVIM_SLACK_CURL_CALLS = call_dir
vim.env.PATH = stub_dir .. ':' .. vim.env.PATH
vim.env.SLACK_APP_TOKEN = dummy
-- Space is the leader, so <leader>fw is the same chord as Telescope live grep.
vim.g.mapleader = ' '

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
if input_height ~= ui.input_height then
  fail('composer opened at height ' .. input_height)
end
if not vim.api.nvim_get_option_value('winfixheight', { win = state.input_win }) then
  fail('composer is not height-locked')
end
vim.api.nvim_win_set_height(state.input_win, 12)
vim.api.nvim_exec_autocmds('VimResized', { modeline = false })
input_height = vim.api.nvim_win_get_height(state.input_win)
line('input_height_after_resize=' .. input_height)
if input_height ~= ui.input_height then
  fail('composer grew to ' .. input_height .. ' when the window changed')
end
line('composer_stays_fixed=true')

if not vim.api.nvim_get_option_value('relativenumber', { win = state.messages_win }) then
  fail('chat pane has no relative numbers')
end
if not vim.api.nvim_get_option_value('relativenumber', { win = state.channels_win }) then
  fail('channel list has no relative numbers')
end
if vim.api.nvim_get_option_value('number', { win = state.channels_win }) then
  fail('channel list shows absolute numbers')
end
if not vim.api.nvim_get_option_value('relativenumber', { win = state.input_win }) then
  fail('composer has no relative numbers')
end
if vim.api.nvim_get_option_value('number', { win = state.input_win }) then
  fail('composer shows absolute numbers')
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

state.channels = {
  {
    id = 'C_GROUP',
    name = 'mpdm-mina--self--omar-1',
    name_normalized = 'mpdm-mina--self--omar-1',
    is_mpim = true,
  },
}
ui.render_channels()
local group_row = channel_text()
if not group_row:find('Mina Cole, Omar Hale (Northwind)', 1, true) then
  fail('group DM did not use display names: ' .. group_row)
end
if group_row:find('mpdm', 1, true) or group_row:find('C_GROUP', 1, true) or group_row:find('self', 1, true) or group_row:find('Self', 1, true) then
  fail('group DM still shows the slug or you: ' .. group_row)
end
state.current_channel = state.channels[1]
state.view_mode = 'channel'
state.thread_parent = nil
ui.update_location_bar()
local group_bar = vim.api.nvim_get_option_value('winbar', { win = state.messages_win })
if not group_bar:find('Mina Cole, Omar Hale (Northwind)', 1, true) then
  fail('group DM title did not use display names: ' .. group_bar)
end
line('group_dm_names=true')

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

;(function()
  local slack_host = 'https://example' .. '.slack.com'
  local sample = slack_host .. '/archives/C_ARCHIVE/p1600000001000100?thread_ts=1600000000.000100&cid=C_ARCHIVE'
  local parsed = utils.slack_message_link('    ' .. sample, 1)
  if not parsed or parsed.channel_id ~= 'C_ARCHIVE' or parsed.ts ~= '1600000001.000100' or parsed.thread_ts ~= '1600000000.000100' then
    fail('a slack archive link was not the message: ' .. vim.inspect(parsed))
  end
  local escaped = sample:gsub('&', '&amp;')
  local from_escape = utils.slack_message_link(escaped, 8)
  if not from_escape or from_escape.thread_ts ~= '1600000000.000100' or from_escape.ts ~= '1600000001.000100' then
    fail('an escaped slack archive link was not the message')
  end
  local mixed = '    see ' .. sample .. ' please'
  if utils.slack_message_link(mixed, 1) then
    fail('words beside a link were treated as the link')
  end
  local on_url = utils.slack_message_link(mixed, mixed:find('https', 1, true))
  if not on_url or on_url.channel_id ~= 'C_ARCHIVE' then
    fail('the cursor on a link did not select it')
  end

  local thread_link = slack_host .. '/archives/C_THREAD/p1800000011000200?thread_ts=1800000010.000100&cid=C_THREAD'
  state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_messages = {}
  state.thread_ts = nil
  state.focus_ts = nil
  state.loaded_channel_id = 'C_ALPHA'
  state.follow_bottom = true
  state.messages = {
    {
      type = 'message',
      user = 'U_QUINN',
      text = thread_link .. '\nthe first two items on this list are done',
      ts = '12.000',
    },
  }
  ui.render_messages({ ignore_edits = true })
  vim.api.nvim_set_current_win(state.messages_win)
  local rows = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
  local link_row, prose_row
  for i, row in ipairs(rows) do
    if row:find(thread_link, 1, true) then
      link_row = i
    end
    if row:find('the first two items', 1, true) then
      prose_row = i
    end
  end
  if not link_row or not prose_row then
    fail('the slack link was not on its own line')
  end
  vim.api.nvim_win_set_cursor(state.messages_win, { prose_row, 0 })
  if ui.open_link_at_cursor() then
    fail('enter on the words followed the link on another line')
  end
  vim.api.nvim_win_set_cursor(state.messages_win, { link_row, 0 })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'x', false)
  if not vim.wait(20000, function()
    local text = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
    return state.view_mode == 'thread'
      and state.current_channel
      and state.current_channel.id == 'C_THREAD'
      and text:find('the billing reply you wanted', 1, true)
      and text:find('later billing note 1', 1, true)
      and text:find('billing thread started', 1, true)
      and state.selected_message
      and tostring(state.selected_message.ts) == '1800000011.000200'
  end, 20) then
    fail('enter on a thread link did not open that message: ' .. tostring(state.view_mode) .. ' ' .. table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), ' | '))
  end
  local opened = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  local early = opened:find('filler reply 1', 1, true)
  local hit = opened:find('the billing reply you wanted', 1, true)
  local later = opened:find('later billing note 1', 1, true)
  if not early or not hit or not later or early > hit or hit > later then
    fail('a thread link left older replies under the newest message')
  end
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-o>', true, false, true), 'x', false)
  local returned = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  if state.view_mode ~= 'channel' or not state.current_channel or state.current_channel.id ~= 'C_ALPHA' or not returned:find(thread_link, 1, true) then
    fail('ctrl-o after a link did not return to the chat: ' .. tostring(state.view_mode) .. ' ' .. returned)
  end
  if not state.selected_message or tostring(state.selected_message.ts) ~= '12.000' then
    fail('ctrl-o after a link did not return to that message: ' .. tostring(state.selected_message and state.selected_message.ts))
  end
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-i>', true, false, true), 'x', false)
  if not vim.wait(20000, function()
    local text = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
    return state.view_mode == 'thread'
      and state.current_channel
      and state.current_channel.id == 'C_THREAD'
      and text:find('the billing reply you wanted', 1, true)
      and text:find('later billing note 1', 1, true)
      and state.selected_message
      and tostring(state.selected_message.ts) == '1800000011.000200'
  end, 20) then
    fail('ctrl-i after a link did not return to that message: ' .. tostring(state.view_mode) .. ' ' .. table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), ' | '))
  end

  local channel_link = slack_host .. '/archives/C_SEARCH/p1800000001000100'
  state.messages = {
    { type = 'message', user = 'U_ZED', text = channel_link, ts = '13.000' },
  }
  state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_messages = {}
  state.thread_ts = nil
  state.focus_ts = nil
  state.follow_bottom = true
  ui.render_messages({ ignore_edits = true })
  rows = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
  link_row = nil
  for i, row in ipairs(rows) do
    if row:find(channel_link, 1, true) then
      link_row = i
    end
  end
  if not link_row then
    fail('the channel link was not shown')
  end
  vim.api.nvim_win_set_cursor(state.messages_win, { link_row, 0 })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'x', false)
  if not vim.wait(20000, function()
    local text = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
    return state.view_mode == 'channel'
      and state.current_channel
      and state.current_channel.id == 'C_SEARCH'
      and text:find('ship the deploy notes tonight', 1, true)
      and text:find('newer deploy note 1', 1, true)
      and state.selected_message
      and tostring(state.selected_message.ts) == '1800000001.000100'
  end, 20) then
    fail('enter on a channel link did not open that message: ' .. tostring(state.view_mode) .. ' ' .. table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), ' | '))
  end
  state.focus_ts = nil
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_messages = {}
  state.thread_ts = nil
  line('message_links=true')
end)()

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

;(function()
  local function author_group(label)
    local lines = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
    local row
    for i, text in ipairs(lines) do
      if text:find(label, 1, true) then
        row = i
        break
      end
    end
    if not row then
      return nil
    end
    local ns = vim.api.nvim_create_namespace('slack_messages')
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(state.messages_buf, ns, 0, -1, { details = true })) do
      if mark[2] + 1 == row then
        local group = mark[4].hl_group
        if group and group ~= 'SlackTime' and group ~= 'SlackUnread' and group ~= 'SlackBody' then
          return group
        end
      end
    end
  end

  local zed_first = author_group('Zed (zed)')
  if not zed_first or not zed_first:find('^SlackPerson%d+$') or not hl_groups(state.messages_buf, 'slack_messages').SlackTime then
    fail('message names and times are not colored: ' .. tostring(zed_first))
  end
  if not hl_fg(zed_first) or not hl_fg('SlackTime') or hl_fg(zed_first) == hl_fg('SlackTime') then
    fail('names and times use the same color')
  end
  if hl_fg(zed_first) == hl_fg('Normal') then
    fail('names use the same color as the message text')
  end
  line('message_colors=true')

  state.messages = {
    { type = 'message', user = 'U_SELF', text = 'mine', ts = '1.000' },
    { type = 'message', user = 'U_ZED', text = 'theirs', ts = '2.000' },
    { type = 'message', user = 'U_QUINN', text = 'third', ts = '3.000' },
  }
  ui.render_messages()
  local mine = author_group('Self Person (self)')
  local zed = author_group('Zed (zed)')
  local mina = author_group('Mina Cole (mina)')
  if mine ~= 'SlackSelf' or zed ~= zed_first or not mina or not mina:find('^SlackPerson%d+$') then
    fail('own messages and other people share one name color: ' .. tostring(mine) .. ' ' .. tostring(zed) .. ' ' .. tostring(mina))
  end
  if zed == mina or hl_fg(zed) == hl_fg(mina) then
    fail('different people share a name color: ' .. tostring(zed) .. ' ' .. tostring(mina))
  end
  if not hl_fg('SlackSelf') or hl_fg('SlackSelf') == hl_fg(zed) or hl_fg('SlackSelf') == hl_fg('Normal') then
    fail('own name color is not distinct')
  end
  if hl_fg(zed) == hl_fg('Normal') or hl_fg(mina) == hl_fg('Normal') then
    fail('other people use the message text color')
  end
  ui.render_messages()
  if author_group('Zed (zed)') ~= zed or author_group('Mina Cole (mina)') ~= mina or author_group('Self Person (self)') ~= 'SlackSelf' then
    fail('a person color did not stay')
  end
  line('self_color=true')
  line('person_colors=true')
end)()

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

vim.api.nvim_set_current_win(state.channels_win)
local slash = vim.fn.maparg('/', 'n', false, true)
if slash.buffer == 1 then
  fail('channel list still captures /')
end
local channel_header = vim.api.nvim_buf_get_lines(state.channels_buf, 0, 1, false)[1] or ''
if channel_header:find('FIND', 1, true) or channel_header:find('/', 1, true) then
  fail('channel list still advertises a finder: ' .. channel_header)
end
line('channel_search_is_native=true')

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

-- :e from any pane reloads the open chat and does not open a threads list.
;(function()
  local function message_text()
    return table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  end
  local saved_channels = state.channels
  local saved_current = state.current_channel
  state.channels = { { id = 'C_RELOAD', name = 'reload' } }
  state.current_channel = state.channels[1]
  state.loaded_channel_id = nil
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_messages = {}
  state.messages = {
    { type = 'message', user = 'U_ZED', text = 'stale before edit', ts = '1.000' },
  }
  state.follow_bottom = false
  ui.render_channels()
  ui.render_messages({ ignore_edits = true })
  if not message_text():find('stale before edit', 1, true) then
    fail(':e fixture did not render: ' .. message_text())
  end

  local function edit_from(win)
    vim.api.nvim_set_current_win(win)
    local seen = call_set()
    local ok, err = pcall(vim.cmd, 'edit')
    if not ok then
      fail(':e failed: ' .. tostring(err))
    end
    if state.view_mode ~= 'channel' then
      fail(':e opened a threads list: ' .. tostring(state.view_mode))
    end
    local kept = message_text()
    if kept:find('No recent threads', 1, true) or kept:find('reload me', 1, true) then
      fail(':e painted a threads list: ' .. kept)
    end
    if not kept:find('hello', 1, true) then
      fail(':e did not load the chat: ' .. kept)
    end
    local hit = false
    for _, body in ipairs(new_calls(seen)) do
      if body:find('conversations.history', 1, true) and body:find('C_RELOAD', 1, true) then
        hit = true
      end
    end
    if not hit then
      fail(':e did not reload the chat')
    end
  end

  edit_from(state.messages_win)
  edit_from(state.channels_win)
  local side = table.concat(vim.api.nvim_buf_get_lines(state.channels_buf, 0, -1, false), '\n')
  if not side:find('CHANNELS', 1, true) or not side:find('reload', 1, true) then
    fail(':e cleared the channel list: ' .. side)
  end
  vim.api.nvim_set_current_win(state.input_win)
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'keep this draft' })
  edit_from(state.input_win)
  local draft = table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
  if draft ~= 'keep this draft' then
    fail(':e cleared the draft: ' .. draft)
  end
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  ui.paint_input_prompt()
  state.channels = saved_channels
  state.current_channel = saved_current
  state.view_mode = 'channel'
  ui.render_channels()
  vim.api.nvim_set_current_win(state.messages_win)
  line('edit_reloads_threads=true')
end)()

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
;(function()
  local query_at, list_at
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local cfg = vim.api.nvim_win_get_config(win)
    if cfg.relative ~= '' and cfg.zindex == 61 then
      query_at = vim.fn.win_screenpos(win)[1]
    elseif cfg.relative ~= '' and cfg.zindex == 60 then
      list_at = vim.fn.win_screenpos(win)[1]
    end
  end
  if not query_at or not list_at or list_at < query_at + 3 then
    fail('the search box covers the first emoji: ' .. tostring(query_at) .. ' ' .. tostring(list_at))
  end
  local function mapped(lhs)
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(state.messages_buf, 'n')) do
      if map.lhs == lhs then
        return true
      end
    end
    return false
  end
  if not mapped('E') then
    fail('E is not mapped on the chat')
  end
  if mapped('e') then
    fail('e is mapped on the chat')
  end
end)()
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

local function chat_lines()
  return vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
end

local function line_with(fragment)
  for i, row in ipairs(chat_lines()) do
    if row:find(fragment, 1, true) then
      return i
    end
  end
end

local own_text = "the lab notes are in the bundle\n`pack notes into one file`"
local other_text = 'How large is the bundle?'
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.view_mode = 'channel'
state.thread_parent = nil
state.thread_messages = {}
state.follow_bottom = false
state.messages = {
  {
    type = 'message',
    user = 'U_SELF',
    text = own_text,
    ts = '4.000',
    reactions = { { name = 'eyes', count = 1, users = { 'U_ZED' } } },
  },
  { type = 'message', user = 'U_ZED', text = other_text, ts = '5.000' },
}
ui.render_messages({ ignore_edits = true })
vim.api.nvim_set_current_win(state.messages_win)

local cr = vim.fn.maparg('<CR>', 'n', false, true)
if cr.buffer ~= 1 then
  fail('enter is not mapped on the chat')
end
local insert_cr = vim.fn.maparg('<CR>', 'i', false, true)
if insert_cr.buffer == 1 then
  fail('enter while typing updates the message instead of inserting a line')
end

local own_line = line_with('the lab notes are in the bundle')
local other_line = line_with(other_text)
if not own_line or not other_line then
  fail('edit fixture did not render: ' .. table.concat(chat_lines(), ' | '))
end

vim.api.nvim_win_set_cursor(state.messages_win, { own_line, 4 })
ui.sync_selected_message()
if not vim.api.nvim_get_option_value('modifiable', { buf = state.messages_buf }) then
  fail('own message is not editable')
end
local seen_edit = call_set()
if ui.save_message_edit() then
  fail('enter updated a message that did not change')
end
for _, body in ipairs(new_calls(seen_edit)) do
  if body:find('chat.update', 1, true) then
    fail('unchanged message called chat.update')
  end
end

vim.api.nvim_win_set_cursor(state.messages_win, { other_line, 4 })
ui.sync_selected_message()
if vim.api.nvim_get_option_value('modifiable', { buf = state.messages_buf }) then
  fail("someone else's message is editable")
end
if ui.save_message_edit() then
  fail("enter updated someone else's message")
end

vim.api.nvim_win_set_cursor(state.messages_win, { own_line, 4 })
ui.sync_selected_message()
vim.api.nvim_buf_set_lines(state.messages_buf, own_line - 1, own_line, false, {
  '  the lab notes cover the relevant runs',
})
vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.messages_buf })
if not ui.message_dirty() then
  fail('edited message was not dirty')
end
local drafted = table.concat(chat_lines(), '\n')
ui.render_messages()
if table.concat(chat_lines(), '\n') ~= drafted then
  fail('refresh wiped an unsaved edit')
end

local their_row = line_with(other_text)
if not their_row then
  fail('could not find the other message after editing')
end
vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })
vim.api.nvim_buf_set_lines(state.messages_buf, their_row - 1, their_row, false, { '    CHANGED' })
vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.messages_buf })
local after_guard = table.concat(chat_lines(), '\n')
if after_guard:find('CHANGED', 1, true) then
  fail("edit of someone else's message stuck: " .. after_guard)
end
if not after_guard:find('the lab notes cover', 1, true) then
  fail('rejecting an edit wiped the draft: ' .. after_guard)
end
if not after_guard:find(other_text, 1, true) then
  fail("someone else's message was not restored")
end

own_line = line_with('the lab notes cover')
if not own_line then
  fail('edited line disappeared')
end
vim.api.nvim_win_set_cursor(state.messages_win, { own_line, 4 })
ui.sync_selected_message()
seen_edit = call_set()
if not ui.save_message_edit() then
  fail('enter did not update the edited message')
end
if state.view_mode ~= 'channel' then
  fail('updating a message opened the thread')
end
local function saw_update(calls, encoded)
  for _, body in ipairs(calls) do
    if body:find('chat.update', 1, true)
        and body:find(encoded, 1, true)
        and body:find('ts=4.000', 1, true)
        and body:find('channel=C_ALPHA', 1, true)
        and not body:find('How%20large', 1, true)
        and not body:find('%20%20%20%20the%20lab', 1, true) then
      return true
    end
  end
end
local encoded = 'the%20lab%20notes%20cover%20the%20relevant%20runs%0A%60pack%20notes%20into%20one%20file%60'
if not saw_update(new_calls(seen_edit), encoded) then
  fail('chat.update payload was wrong: ' .. table.concat(new_calls(seen_edit), '\n---\n'))
end

state.view_mode = 'thread'
state.thread_parent = { ts = '4.000', user = 'U_SELF', text = own_text }
state.thread_messages = {
  { type = 'message', user = 'U_SELF', text = own_text, ts = '4.000' },
  { type = 'message', user = 'U_ZED', text = other_text, ts = '5.000' },
}
state.follow_bottom = false
ui.render_thread({ ignore_edits = true })
vim.api.nvim_set_current_win(state.messages_win)
local command_line = line_with('pack notes into one file')
if not command_line then
  fail('thread did not render the message body')
end
vim.api.nvim_win_set_cursor(state.messages_win, { command_line, 4 })
ui.sync_selected_message()
local edit_insert = false
local edit_cmd = vim.cmd
vim.cmd = setmetatable({}, {
  __call = function(_, command)
    if type(command) == 'string' and command:find('startinsert', 1, true) then
      edit_insert = true
    end
    return edit_cmd(command)
  end,
  __index = edit_cmd,
})
ui.begin_message_edit('i')
vim.cmd = edit_cmd
if vim.api.nvim_get_current_win() ~= state.messages_win then
  fail('editing your own message jumped to the composer')
end
if not edit_insert then
  fail('editing your own message did not start insert')
end
vim.cmd('stopinsert')
ui.begin_message_edit('o')
vim.cmd('stopinsert')
local opened = vim.api.nvim_win_get_cursor(state.messages_win)[1]
vim.api.nvim_buf_set_lines(state.messages_buf, opened - 1, opened, false, { '  sent in the annex too' })
vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.messages_buf })
if not table.concat(chat_lines(), '\n'):find('sent in the annex too', 1, true) then
  fail('a new line in your message was rejected')
end
vim.api.nvim_win_set_cursor(state.messages_win, { opened, 4 })
ui.sync_selected_message()
seen_edit = call_set()
if not ui.save_message_edit() then
  fail('enter did not update the thread message')
end
if state.view_mode ~= 'thread' then
  fail('updating a thread message left the thread')
end
local thread_encoded = 'the%20lab%20notes%20are%20in%20the%20bundle%0A%60pack%20notes%20into%20one%20file%60%0Asent%20in%20the%20annex%20too'
if not saw_update(new_calls(seen_edit), thread_encoded) then
  fail('thread chat.update payload was wrong: ' .. table.concat(new_calls(seen_edit), '\n---\n'))
end
line('message_edit=true')

local stamp = '1700000000.000100'
local shown = os.date('%d/%m/%y %H:%M', math.floor(tonumber(stamp)))
state.view_mode = 'channel'
state.thread_parent = nil
state.follow_bottom = false
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.messages = {
  { type = 'message', user = 'U_ZED', text = 'dated', ts = stamp },
}
ui.render_messages({ ignore_edits = true })
local dated = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
if not dated:find('[' .. shown .. ']', 1, true) then
  fail('message time is not dd/mm/yy hh:mm: ' .. dated)
end
line('message_date=true')

vim.api.nvim_set_current_win(state.messages_win)
local cr = vim.fn.maparg('<CR>', 'n', false, true)
if cr.buffer ~= 1 then
  fail('enter does not act on the message under the cursor')
end
local visual_cr = vim.fn.maparg('<CR>', 'v', false, true)
if visual_cr.buffer ~= 1 then
  fail('enter on a selection does not download those files')
end
local gf = vim.fn.maparg('gf', 'n', false, true)
if type(gf) == 'table' and gf.buffer == 1 then
  fail('gf still downloads a file')
end
local zip_url = 'https://files.slack.com/files-pri/T1-F_ZIP/download/traces.zip'
state.view_mode = 'channel'
state.thread_parent = nil
state.follow_bottom = false
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.messages = {
  {
    type = 'message',
    subtype = 'file_share',
    user = 'U_SELF',
    text = '',
    ts = '6.000',
    files = {
      {
        id = 'F_ZIP',
        name = 'traces.zip',
        size = 19 * 1024 * 1024,
        mode = 'hosted',
        is_external = false,
        url_private_download = zip_url,
      },
    },
  },
  {
    type = 'message',
    user = 'U_ZED',
    text = 'here is the zip',
    ts = '7.000',
    files = {
      {
        id = 'F_NOTE',
        name = 'notes.txt',
        size = 12,
        mode = 'hosted',
        is_external = false,
        url_private_download = 'https://files.slack.com/files-pri/T1-F_NOTE/download/notes.txt',
      },
      {
        id = 'F_EXT',
        name = 'remote.bin',
        mode = 'external',
        is_external = true,
        filetype = 'remote',
        url_private = 'https://example.com/remote.bin?token=secret',
      },
    },
  },
  { type = 'message', subtype = 'channel_join', user = 'U_ZED', text = 'joined', ts = '8.000' },
}
ui.render_messages({ ignore_edits = true })
local filed = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
if not filed:find('File: traces.zip  19 MB', 1, true) then
  fail('a shared zip was not shown: ' .. filed)
end
if not filed:find('here is the zip', 1, true) or not filed:find('File: notes.txt  12 B', 1, true) then
  fail('a file comment lost its text or its file: ' .. filed)
end
if not filed:find('File: remote.bin', 1, true) then
  fail('an external file was hidden: ' .. filed)
end
if filed:find('joined', 1, true) then
  fail('a join notice was shown with the files')
end
vim.api.nvim_set_current_win(state.messages_win)
local zip_row = line_with('File: traces.zip')
if not zip_row then
  fail('zip line missing')
end
vim.api.nvim_win_set_cursor(state.messages_win, { zip_row, 4 })
ui.sync_selected_message()
local download_dir = scratch .. '/downloads'
vim.fn.mkdir(download_dir, 'p')
local files_ui = require('nvim-slack.ui.files')
local function wait_until(pred, what)
  local ok = vim.wait(4000, pred, 20)
  if not ok then
    fail(what)
  end
end
local function saw_bar(name, sample)
  local log = files_ui.progress_log()
  if not log:find(name, 1, true) or not log:find(sample, 1, true) or not log:find('[', 1, true) or not log:find('%', 1, true) then
    fail('download has no cli progress for ' .. name .. ': ' .. log)
  end
end
local seen_files = call_set()
ui.download_message_file({ dir = download_dir })
saw_bar('traces.zip', '0 B / 19 MB')
local saved = download_dir .. '/traces.zip'
wait_until(function()
  return vim.fn.filereadable(saved) == 1
end, 'traces.zip was not saved')
local blob = table.concat(vim.fn.readfile(saved, 'b'), '')
if blob:sub(1, 2) ~= 'PK' then
  fail('saved file is not the download')
end
local fetched = false
for _, body in ipairs(new_calls(seen_files)) do
  local argv = body:match('ARGV\n(.-)\nSTDIN') or ''
  local stdin = body:match('STDIN\n(.*)') or ''
  if argv:find(zip_url, 1, true) and stdin:find('Authorization: Bearer ' .. dummy, 1, true) then
    fetched = true
    if argv:find(dummy, 1, true) then
      fail('file download put the bearer on curl argv')
    end
  end
end
if not fetched then
  fail('enter did not fetch the Slack file: ' .. table.concat(new_calls(seen_files), '\n---\n'))
end
local zip_header = zip_row - 1
vim.api.nvim_win_set_cursor(state.messages_win, { zip_header, 0 })
ui.sync_selected_message()
if ui.download_message_file({ dir = download_dir }) then
  fail('enter off the file line downloaded the only file on the message')
end
local note_row = line_with('here is the zip')
vim.api.nvim_win_set_cursor(state.messages_win, { note_row, 4 })
ui.sync_selected_message()
if ui.download_message_file({ dir = download_dir }) then
  fail('enter on message text downloaded a file')
end
local after_note = vim.fn.readdir(download_dir)
for _, name in ipairs(after_note) do
  if name ~= 'traces.zip' and name ~= 'traces.zip.part' then
    fail('enter off a file line downloaded ' .. name)
  end
end
local external_row = line_with('File: remote.bin')
vim.api.nvim_win_set_cursor(state.messages_win, { external_row, 4 })
ui.sync_selected_message()
local seen_external = call_set()
ui.download_message_file({ dir = download_dir })
if files_ui.progress_log():find('remote.bin', 1, true) then
  fail('an external file was shown as a download')
end
if #new_calls(seen_external) ~= 0 then
  fail('an external file was fetched with the Slack token')
end
local id_only = { id = 'F_ONLY', name = 'alone.zip', line = 'File: alone.zip' }
local seen_info = call_set()
files_ui.download(id_only, { dir = download_dir })
saw_bar('alone.zip', '0 B / 5 B')
wait_until(function()
  return vim.fn.filereadable(download_dir .. '/alone.zip') == 1
end, 'alone.zip was not saved')
local informed = false
local downloaded_id = false
for _, body in ipairs(new_calls(seen_info)) do
  if body:find('files.info', 1, true) and body:find('F_ONLY', 1, true) then
    informed = true
  end
  if body:find('https://files.slack.com/files-pri/T1-F_ONLY/download/alone.zip', 1, true) then
    downloaded_id = true
  end
end
if not informed or not downloaded_id then
  fail('a file id was not resolved before download: ' .. table.concat(new_calls(seen_info), '\n---\n'))
end
local function hosted(id, name)
  return {
    id = id,
    name = name,
    size = 10,
    mode = 'hosted',
    is_external = false,
    url_private_download = 'https://files.slack.com/files-pri/T1-' .. id .. '/download/' .. name,
  }
end
state.messages = {
  {
    type = 'message',
    user = 'U_SELF',
    text = 'three files',
    ts = '9.000',
    files = { hosted('F_A', 'a.zip'), hosted('F_B', 'b.zip'), hosted('F_C', 'c.zip') },
  },
}
ui.render_messages({ ignore_edits = true })
local row_a = line_with('File: a.zip')
local row_b = line_with('File: b.zip')
local row_c = line_with('File: c.zip')
if not row_a or not row_b or not row_c then
  fail('three file lines were not shown: ' .. table.concat(chat_lines(), '\n'))
end
if not (row_a < row_b and row_b < row_c) then
  fail('file lines are out of order')
end
local picked = scratch .. '/picked'
vim.fn.mkdir(picked, 'p')
local seen_pick = call_set()
if not ui.download_files_in_range(row_a, row_b, { dir = picked }) then
  fail('a selection of two file lines found no files')
end
saw_bar('a.zip', '0 B / 10 B')
saw_bar('b.zip', '0 B / 10 B')
if files_ui.progress_log():find('c.zip', 1, true) then
  fail('the file outside the selection was shown as a download')
end
wait_until(function()
  return vim.fn.filereadable(picked .. '/a.zip') == 1 and vim.fn.filereadable(picked .. '/b.zip') == 1
end, 'the two selected files were not saved')
if vim.fn.filereadable(picked .. '/c.zip') == 1 then
  fail('the file outside the selection was downloaded')
end
local picked_urls = table.concat(new_calls(seen_pick), '\n')
if not picked_urls:find('/a.zip', 1, true) or not picked_urls:find('/b.zip', 1, true) then
  fail('the selection did not fetch both files: ' .. picked_urls)
end
if picked_urls:find('/c.zip', 1, true) then
  fail('the selection fetched the file that was not selected')
end
local text_row = line_with('three files')
if ui.download_files_in_range(text_row, text_row, { dir = picked }) then
  fail('a text line was treated as a file')
end
line('file_download=true')

-- The spec chunk is already at Lua's local limit, so this block is its own function.
;(function()
local image_exts = {
  'pdf', 'png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp', 'tiff', 'tif', 'heic', 'avif',
  'mp4', 'mov', 'avi', 'mkv', 'webm',
}
local doc_exts = {
  'md', 'markdown', 'html', 'htm', 'norg', 'tsx', 'js', 'javascript', 'css',
  'vue', 'svelte', 'scss', 'tex', 'latex', 'typ', 'typst',
}
for _, ext in ipairs(image_exts) do
  if files_ui.preview_kind('pic.' .. ext) ~= 'image' or files_ui.preview_extension('pic.' .. ext) ~= ext then
    fail('preview list missed image ' .. ext)
  end
end
for _, ext in ipairs(doc_exts) do
  if files_ui.preview_kind('notes.' .. ext) ~= 'document' or files_ui.preview_extension('notes.' .. ext) ~= ext then
    fail('preview list missed document ' .. ext)
  end
end
if files_ui.preview_kind('Photo.PNG') ~= 'image' or files_ui.preview_kind('Notes.MD') ~= 'document' then
  fail('preview extension check is case sensitive')
end
if files_ui.preview_kind('bundle.zip') or files_ui.preview_kind('bundle.ZIP') or files_ui.preview_extension('notes.txt') then
  fail('zip or txt was treated as a preview')
end
if files_ui.image_module() ~= nil then
  fail('snacks was required before it was installed')
end
if files_ui.preview_filetype('paper.latex') ~= 'latex' or files_ui.preview_filetype('notes.md') ~= 'markdown' then
  fail('document filetype was not one snacks can scan')
end

local function user_save_dir()
  local home = vim.loop.os_homedir() or vim.env.HOME or ''
  if home ~= '' and vim.fn.isdirectory(home .. '/Downloads') == 1 then
    return home .. '/Downloads'
  end
  return vim.fn.getcwd()
end
local function names_in(dir)
  local set = {}
  if vim.fn.isdirectory(dir) == 1 then
    for _, name in ipairs(vim.fn.readdir(dir)) do
      set[name] = true
    end
  end
  return set
end
local save_dir = user_save_dir()
local function close_floats()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= state.messages_win and win ~= state.channels_win and win ~= state.input_win then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  if state.messages_win and vim.api.nvim_win_is_valid(state.messages_win) then
    vim.api.nvim_set_current_win(state.messages_win)
  end
end
local function press(key)
  close_floats()
  vim.api.nvim_set_current_win(state.messages_win)
  if key == '<CR>' then
    local typed = vim.api.nvim_replace_termcodes('<CR>', true, false, true)
    vim.api.nvim_feedkeys(typed, 'x', false)
  else
    vim.cmd('normal ' .. key)
  end
end
vim.o.keywordprg = ''
state.view_mode = 'channel'
state.thread_parent = nil
state.follow_bottom = false
state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
state.messages = {
  {
    type = 'message',
    user = 'U_SELF',
    text = 'caption here',
    ts = '21.000',
    files = {
      {
        id = 'F_PNG',
        name = 'shot.png',
        size = 150 * 1024,
        mode = 'hosted',
        is_external = false,
        url_private_download = 'https://files.slack.com/files-pri/T1-F_PNG/download/shot.png',
      },
      hosted('F_MP4', 'clip.mp4'),
      hosted('F_PDF', 'paper.pdf'),
      hosted('F_MD', 'notes.md'),
      hosted('F_LATEX', 'paper.latex'),
      hosted('F_ZIP2', 'bundle.zip'),
      {
        name = 'noid.png',
        size = 10,
        mode = 'hosted',
        is_external = false,
        url_private_download = 'https://files.slack.com/files-pri/T1-NOID/download/noid.png',
      },
      {
        id = 'F_EXTIMG',
        name = 'outside.png',
        mode = 'external',
        is_external = true,
        url_private = 'https://example.com/outside.png?token=secret',
      },
    },
  },
}
ui.render_messages({ ignore_edits = true })
local preview_text = table.concat(chat_lines(), '\n')
if not preview_text:find('File: shot.png  150 KB', 1, true) then
  fail('image file line changed: ' .. preview_text)
end
local shot_row = line_with('File: shot.png  150 KB')
if not shot_row or chat_lines()[shot_row] ~= '  File: shot.png  150 KB' then
  fail('file line is not the same indented text')
end
vim.api.nvim_set_current_win(state.messages_win)
vim.api.nvim_win_set_cursor(state.messages_win, { shot_row, 4 })
local preview_key = vim.fn.maparg('K', 'n', false, true)
if preview_key.buffer ~= 1 or type(preview_key.callback) ~= 'function' then
  fail('K is not the preview key on the message buffer')
end
local seen_enter = call_set()
local before_enter = names_in(save_dir)
press('<CR>')
local shot_saved
wait_until(function()
  for name, _ in pairs(names_in(save_dir)) do
    if not before_enter[name] and name:find('shot', 1, true) and not name:find('.part', 1, true) then
      local full = save_dir .. '/' .. name
      if vim.fn.filereadable(full) == 1 then
        shot_saved = full
        return true
      end
    end
  end
end, 'enter did not save shot.png into the download folder')
if shot_saved:find('/tmp/', 1, true) then
  fail('enter saved the temporary preview copy: ' .. shot_saved)
end
if vim.fn.fnamemodify(shot_saved, ':h') ~= save_dir then
  fail('enter did not save into the download folder: ' .. shot_saved)
end
local shot_blob = table.concat(vim.fn.readfile(shot_saved, 'b'), '')
if shot_blob:sub(1, 2) ~= 'PK' then
  fail('enter saved something other than the hosted file')
end
os.remove(shot_saved)
local enter_bodies = new_calls(seen_enter)
local enter_fetched = false
for _, body in ipairs(enter_bodies) do
  local argv = body:match('ARGV\n(.-)\nSTDIN') or ''
  local stdin = body:match('STDIN\n(.*)') or ''
  if argv:find('/shot.png', 1, true) then
    enter_fetched = true
    if argv:find(dummy, 1, true) then
      fail('enter download put the bearer on curl argv')
    end
    if not stdin:find('Authorization: Bearer ' .. dummy, 1, true) then
      fail('enter download did not send the bearer on stdin')
    end
  end
  if argv:find('/clip.mp4', 1, true) or argv:find('/bundle.zip', 1, true) then
    fail('enter on one file fetched another: ' .. argv)
  end
end
if not enter_fetched then
  fail('enter did not fetch shot.png')
end
local caption_row = line_with('caption here')
vim.api.nvim_win_set_cursor(state.messages_win, { caption_row, 4 })
ui.sync_selected_message()
if ui.download_message_file({ dir = download_dir }) then
  fail('enter on message text treated it as a file')
end
local saved_names = names_in(save_dir)
local cwd_names = names_in(vim.fn.getcwd())

local snacks_root = scratch .. '/snacks-rtp'
vim.fn.mkdir(snacks_root .. '/lua/snacks', 'p')
vim.fn.writefile(vim.split([[
local shown = {}
local M = {
  image = {
    shown = shown,
    buf = {
      attach = function(_, opts)
        shown[#shown + 1] = { kind = 'image', src = (opts and opts.src) or '' }
      end,
    },
    doc = {
      attach = function(buf)
        shown[#shown + 1] = { kind = 'document', src = vim.api.nvim_buf_get_name(buf) }
      end,
    },
  },
}
return M
]], '\n'), snacks_root .. '/lua/snacks/init.lua')
vim.opt.runtimepath:prepend(snacks_root)
package.loaded['snacks'] = nil
local snacks = require('snacks')
if files_ui.image_module() ~= snacks.image then
  fail('preview did not use the installed snacks image module')
end
local function fetch_count(seen, fragment)
  local n = 0
  for _, body in ipairs(new_calls(seen)) do
    if body:find(fragment, 1, true) then
      n = n + 1
    end
  end
  return n
end
local function preview_named(line_fragment, name, id, expect_kind)
  if id then
    vim.fn.delete(files_ui.preview_root() .. '/' .. id, 'rf')
  end
  close_floats()
  local row = line_with(line_fragment)
  if not row then
    fail('missing preview line ' .. line_fragment)
  end
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_win_set_cursor(state.messages_win, { row, 4 })
  local before = #snacks.image.shown
  local seen = call_set()
  local log_before = files_ui.progress_log()
  press('K')
  wait_until(function()
    return #snacks.image.shown > before
  end, 'K did not open ' .. name)
  local item = snacks.image.shown[#snacks.image.shown]
  local cache = files_ui.preview_root()
  if item.kind ~= expect_kind or item.src:sub(1, #cache) ~= cache or not item.src:find(name, 1, true) then
    fail('K handed snacks the wrong file for ' .. name .. ': ' .. vim.inspect(item))
  end
  if item.src:find('/tmp/', 1, true) then
    fail('preview was written under /tmp: ' .. item.src)
  end
  if id and not item.src:find(id, 1, true) then
    fail('preview path has no slack file id: ' .. item.src)
  end
  if item.src:sub(1, #save_dir) == save_dir or item.src:sub(1, #vim.fn.getcwd()) == vim.fn.getcwd() then
    fail('preview was written into downloads: ' .. item.src)
  end
  local function perm(path)
    local st = vim.loop.fs_stat(path)
    if not st then
      return nil
    end
    return st.mode % 512
  end
  if perm(cache) ~= tonumber('0700', 8) or perm(vim.fn.fnamemodify(item.src, ':h')) ~= tonumber('0700', 8) then
    fail('preview directory is not private for ' .. name)
  end
  if perm(item.src) ~= tonumber('0600', 8) then
    fail('preview file is not private for ' .. name)
  end
  local stat = vim.loop.fs_stat(item.src)
  if not stat or stat.size <= 0 or vim.fn.filereadable(item.src) ~= 1 then
    fail('K did not leave a readable copy of ' .. name)
  end
  local seen_lines = {}
  for row in log_before:gmatch('[^\n]+') do
    seen_lines[row] = true
  end
  local fresh = {}
  for row in files_ui.progress_log():gmatch('[^\n]+') do
    if not seen_lines[row] then
      fresh[#fresh + 1] = row
    end
  end
  if #fresh > 0 then
    fail('preview was reported as a download: ' .. table.concat(fresh, ' | '))
  end
  local fetched = false
  for _, body in ipairs(new_calls(seen)) do
    local argv = body:match('ARGV\n(.-)\nSTDIN') or ''
    local stdin = body:match('STDIN\n(.*)') or ''
    if argv:find(name, 1, true) then
      fetched = true
      if argv:find(dummy, 1, true) then
        fail('preview fetch put the bearer on curl argv')
      end
      if not stdin:find('Authorization: Bearer ' .. dummy, 1, true) then
        fail('preview fetch did not send the bearer on stdin')
      end
    end
  end
  if not fetched then
    fail('K did not fetch ' .. name)
  end
  if fetch_count(seen, name) ~= 1 then
    fail('K fetched ' .. name .. ' more than once')
  end
  return item
end
local function preview_again(name, src)
  local row = line_with('File: ' .. name)
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_win_set_cursor(state.messages_win, { row, 4 })
  local before = #snacks.image.shown
  local seen = call_set()
  press('K')
  wait_until(function()
    return #snacks.image.shown > before
  end, 'cached K did not open ' .. name)
  local item = snacks.image.shown[#snacks.image.shown]
  if item.src ~= src then
    fail('cached K changed the path for ' .. name .. ': ' .. tostring(item.src))
  end
  if fetch_count(seen, name) ~= 0 then
    fail('cached K fetched ' .. name .. ' again')
  end
end
local shot = preview_named('File: shot.png', 'shot.png', 'F_PNG', 'image')
preview_again('shot.png', shot.src)
local preview, preview_buf
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_is_valid(win) then
    local buf = vim.api.nvim_win_get_buf(win)
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
      if map.lhs == '<Esc>' then
        preview = win
        preview_buf = buf
      end
    end
  end
end
if not preview then
  fail('the image preview has no Escape key')
end
for _, map in ipairs(vim.api.nvim_buf_get_keymap(preview_buf, 'n')) do
  if map.lhs == 'q' then
    fail('q still closes the image preview')
  end
end
vim.api.nvim_set_current_win(preview)
local typed = vim.api.nvim_replace_termcodes('<Esc>', true, false, true)
vim.api.nvim_feedkeys(typed, 'x', false)
if vim.api.nvim_win_is_valid(preview) then
  fail('Escape left the image preview open')
end

os.remove(shot.src)
local removed_seen = call_set()
local removed_before = #snacks.image.shown
vim.api.nvim_set_current_win(state.messages_win)
vim.api.nvim_win_set_cursor(state.messages_win, { shot_row, 4 })
press('K')
wait_until(function()
  return #snacks.image.shown > removed_before
end, 'K did not fetch a missing preview')
if snacks.image.shown[#snacks.image.shown].src ~= shot.src then
  fail('a missing copy was saved somewhere else')
end
if fetch_count(removed_seen, 'shot.png') ~= 1 then
  fail('a missing copy was fetched ' .. fetch_count(removed_seen, 'shot.png') .. ' times')
end
preview_again('shot.png', shot.src)

local empty = io.open(shot.src, 'w')
if not empty then
  fail('could not empty the preview copy')
end
empty:close()
local empty_seen = call_set()
local empty_before = #snacks.image.shown
press('K')
wait_until(function()
  return #snacks.image.shown > empty_before
end, 'K did not fetch an empty preview')
local emptied = vim.loop.fs_stat(shot.src)
if not emptied or emptied.size <= 0 then
  fail('an empty preview was not replaced')
end
if snacks.image.shown[#snacks.image.shown].src ~= shot.src then
  fail('an empty copy was saved somewhere else')
end
if fetch_count(empty_seen, 'shot.png') ~= 1 then
  fail('an empty copy was fetched ' .. fetch_count(empty_seen, 'shot.png') .. ' times')
end
preview_again('shot.png', shot.src)

vim.fn.setfperm(shot.src, '---------')
local unread_seen = call_set()
local unread_before = #snacks.image.shown
press('K')
wait_until(function()
  return #snacks.image.shown > unread_before
end, 'K did not fetch an unreadable preview')
if vim.fn.filereadable(shot.src) ~= 1 or snacks.image.shown[#snacks.image.shown].src ~= shot.src then
  pcall(vim.fn.setfperm, shot.src, 'rw-r--r--')
  os.remove(shot.src)
  fail('an unreadable copy was not replaced: ' .. tostring(snacks.image.shown[#snacks.image.shown].src))
end
if fetch_count(unread_seen, 'shot.png') ~= 1 then
  fail('an unreadable copy was fetched ' .. fetch_count(unread_seen, 'shot.png') .. ' times')
end
preview_again('shot.png', shot.src)

os.remove(shot.src)
local flight_seen = call_set()
local flight_before = #snacks.image.shown
vim.api.nvim_set_current_win(state.messages_win)
vim.api.nvim_win_set_cursor(state.messages_win, { shot_row, 4 })
ui.preview_message_file()
ui.preview_message_file()
wait_until(function()
  return #snacks.image.shown > flight_before
end, 'an in-flight preview did not open')
if fetch_count(flight_seen, 'shot.png') ~= 1 then
  fail('an in-flight K started ' .. fetch_count(flight_seen, 'shot.png') .. ' fetches')
end
if snacks.image.shown[#snacks.image.shown].src ~= shot.src then
  fail('an in-flight K did not reuse the same copy')
end

preview_named('File: clip.mp4', 'clip.mp4', 'F_MP4', 'image')
preview_named('File: paper.pdf', 'paper.pdf', 'F_PDF', 'image')
preview_named('File: notes.md', 'notes.md', 'F_MD', 'document')
preview_named('File: paper.latex', 'paper.latex', 'F_LATEX', 'document')
vim.fn.delete(files_ui.preview_root() .. '/no-id', 'rf')
local noid = preview_named('File: noid.png', 'noid.png', nil, 'image')
if noid.src:find('/Downloads/', 1, true) or vim.fn.fnamemodify(noid.src, ':h') == save_dir then
  fail('a preview without a file id was saved into Downloads: ' .. noid.src)
end

local function refused(line_fragment, notice_part)
  close_floats()
  local row = line_with(line_fragment)
  if not row then
    fail('missing refused line ' .. line_fragment)
  end
  vim.api.nvim_win_set_cursor(state.messages_win, { row, 4 })
  local before = #snacks.image.shown
  local seen = call_set()
  local notices = {}
  local old_notify = vim.notify
  vim.notify = function(msg, level)
    notices[#notices + 1] = tostring(msg)
    return old_notify(msg, level)
  end
  press('K')
  vim.notify = old_notify
  vim.wait(300, function()
    return #snacks.image.shown > before or #new_calls(seen) > 0
  end, 20)
  if #snacks.image.shown > before then
    fail(line_fragment .. ' called snacks')
  end
  if #new_calls(seen) > 0 then
    fail(line_fragment .. ' was fetched')
  end
  local said = false
  for _, msg in ipairs(notices) do
    if msg:find(notice_part, 1, true) then
      said = true
    end
  end
  if not said then
    fail(line_fragment .. ' did not explain itself: ' .. table.concat(notices, ' | '))
  end
end
refused('File: bundle.zip', 'No preview for bundle.zip')
refused('File: outside.png', 'not previewed')

close_floats()
local quiet_row = line_with('caption here')
vim.api.nvim_win_set_cursor(state.messages_win, { quiet_row, 0 })
local quiet_before = #snacks.image.shown
local quiet_seen = call_set()
local quiet_notices = {}
local quiet_notify = vim.notify
vim.notify = function(msg, level)
  quiet_notices[#quiet_notices + 1] = tostring(msg)
  return quiet_notify(msg, level)
end
press('K')
vim.notify = quiet_notify
if #snacks.image.shown > quiet_before or #new_calls(quiet_seen) > 0 or #quiet_notices > 0 then
  fail('K on message text previewed or downloaded it')
end

state.view_mode = 'threads'
vim.api.nvim_win_set_cursor(state.messages_win, { shot_row, 4 })
local list_before = #snacks.image.shown
local list_seen = call_set()
press('K')
if #snacks.image.shown > list_before or #new_calls(list_seen) > 0 then
  fail('K on the threads list previewed a file')
end

state.view_mode = 'thread'
state.thread_parent = { user = 'U_SELF', text = 'thread shot', ts = '22.000', thread_ts = '22.000' }
state.thread_messages = {
  {
    type = 'message',
    user = 'U_SELF',
    text = 'thread shot',
    ts = '22.000',
    thread_ts = '22.000',
    files = { hosted('F_TPNG', 'threadshot.png') },
  },
}
state.follow_bottom = false
ui.render_thread({ ignore_edits = true })
if not table.concat(chat_lines(), '\n'):find('File: threadshot.png', 1, true) then
  fail('a thread file line was not shown')
end
local thread_key = vim.fn.maparg('K', 'n', false, true)
if thread_key.buffer ~= 1 or type(thread_key.callback) ~= 'function' then
  fail('K is not the preview key in a thread')
end
preview_named('File: threadshot.png', 'threadshot.png', 'F_TPNG', 'image')

close_floats()
vim.opt.runtimepath:remove(snacks_root)
package.loaded['snacks'] = nil
if files_ui.image_module() ~= nil then
  fail('removing snacks left the image module in place')
end
state.view_mode = 'channel'
state.thread_parent = nil
state.thread_messages = {}
state.follow_bottom = false
ui.render_messages({ ignore_edits = true })
local missing_row = line_with('File: shot.png')
if not missing_row then
  fail('file line disappeared when snacks was removed')
end
vim.api.nvim_win_set_cursor(state.messages_win, { missing_row, 4 })
local missing_seen = call_set()
local missing = {}
local missing_notify = vim.notify
vim.notify = function(msg, level)
  missing[#missing + 1] = tostring(msg)
  return missing_notify(msg, level)
end
local missing_ok, missing_err = pcall(press, 'K')
vim.notify = missing_notify
if not missing_ok then
  fail('K without snacks raised an error: ' .. tostring(missing_err))
end
local unavailable = false
for _, msg in ipairs(missing) do
  if msg:find('unavailable', 1, true) and msg:find('snacks.nvim', 1, true) then
    unavailable = true
  end
end
if not unavailable then
  fail('K without snacks did not say preview is unavailable: ' .. table.concat(missing, ' | '))
end
vim.wait(300, function()
  return #new_calls(missing_seen) > 0
end, 20)
if #new_calls(missing_seen) > 0 then
  fail('K without snacks still downloaded the file')
end
local function leaked(dir, before, label)
  if vim.fn.isdirectory(dir) ~= 1 then
    return
  end
  for _, name in ipairs(vim.fn.readdir(dir)) do
    if not before[name] and (name:find('shot', 1, true) or name:find('clip', 1, true) or name:find('paper', 1, true) or name:find('notes', 1, true) or name:find('threadshot', 1, true) or name:find('noid', 1, true)) then
      os.remove(dir .. '/' .. name)
      fail('preview wrote ' .. name .. ' into ' .. label)
    end
  end
end
leaked(save_dir, saved_names, 'the download folder')
leaked(vim.fn.getcwd(), cwd_names, 'the current directory')
close_floats()
state.view_mode = 'channel'
state.thread_parent = nil
state.follow_bottom = false
line('file_preview=true')
end)()

;(function()
  local function mapped(buf, mode, lhs)
    for _, item in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
      if item.lhs == lhs then
        return true
      end
    end
    return false
  end
  if not mapped(state.messages_buf, 'n', 'T') then
    fail('T on the message pane does not open threads')
  end
  if mapped(state.messages_buf, 'i', 'T') then
    fail('T is mapped while typing in the chat')
  end
  if not mapped(state.channels_buf, 'n', 'T') then
    fail('T on the channel list does not open threads')
  end
  if mapped(state.channels_buf, 'i', 'T') then
    fail('T is mapped while typing in the channel list')
  end
  if mapped(state.input_buf, 'n', 'T') or mapped(state.input_buf, 'i', 'T') then
    fail('T is mapped in the composer')
  end
  local other = vim.api.nvim_create_buf(false, true)
  local foreign = mapped(other, 'n', 'T')
  vim.api.nvim_buf_delete(other, { force = true })
  if foreign then
    fail('T is mapped on an ordinary buffer')
  end

  state.messages = {
    { type = 'message', user = 'U_SELF', text = 'colored chat line', ts = '12.000' },
  }
  state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
  state.loaded_channel_id = 'C_ALPHA'
  state.fresh_history['C_ALPHA'] = '12.000'
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.follow_bottom = true
  ui.render_messages({ ignore_edits = true })
  vim.api.nvim_set_current_win(state.messages_win)
  local before = table.concat(chat_lines(), '\n')
  if not before:find('colored chat line', 1, true) then
    fail('thread dialog fixture did not render: ' .. before)
  end
  local before_hl = hl_groups(state.messages_buf, 'slack_messages')
  if not before_hl.SlackBody and not before_hl.SlackSelf and not before_hl.SlackTime then
    fail('chat has no color before opening threads')
  end
  local seen = call_set()
  local notices = {}
  local real_notify = vim.notify
  vim.notify = function(msg, level)
    notices[#notices + 1] = tostring(msg)
    return real_notify(msg, level)
  end
  vim.api.nvim_feedkeys('T', 'x', false)
  vim.wait(1000, function()
    return #notices > 0
  end, 20)
  vim.notify = real_notify
  vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.messages_buf })
  local said = false
  for _, msg in ipairs(notices) do
    if msg:find('Telescope', 1, true) and msg:find('required', 1, true) then
      said = true
    end
  end
  if not said then
    fail('T without telescope did not say it is required: ' .. table.concat(notices, ' | '))
  end
  if state.view_mode ~= 'channel' then
    fail('T without telescope replaced the chat: ' .. tostring(state.view_mode))
  end
  local after = table.concat(chat_lines(), '\n')
  if after ~= before or not after:find('colored chat line', 1, true) then
    fail('T without telescope changed the chat: ' .. after)
  end
  local after_hl = hl_groups(state.messages_buf, 'slack_messages')
  if not after_hl.SlackBody and not after_hl.SlackSelf and not after_hl.SlackTime then
    fail('T without telescope dropped the chat colors: ' .. after)
  end
  for _, body in ipairs(new_calls(seen)) do
    if body:find('conversations.history', 1, true) or body:find('conversations.replies', 1, true) then
      fail('T without telescope still loaded threads')
    end
  end
  if state.thread_scanning then
    fail('T without telescope started a thread scan')
  end

  if not mapped(state.messages_buf, 'n', 'W') then
    fail('W on the message pane does not open workspaces')
  end
  if mapped(state.messages_buf, 'i', 'W') then
    fail('W is mapped while typing in the chat')
  end
  if not mapped(state.channels_buf, 'n', 'W') then
    fail('W on the channel list does not open workspaces')
  end
  if mapped(state.channels_buf, 'i', 'W') then
    fail('W is mapped while typing in the channel list')
  end
  if mapped(state.input_buf, 'n', 'W') or mapped(state.input_buf, 'i', 'W') then
    fail('W is mapped in the composer')
  end
  local other_w = vim.api.nvim_create_buf(false, true)
  local foreign_w = mapped(other_w, 'n', 'W')
  vim.api.nvim_buf_delete(other_w, { force = true })
  if foreign_w then
    fail('W is mapped on an ordinary buffer')
  end

  local workspace_before = table.concat(chat_lines(), '\n')
  local channels_before = channel_text()
  local token_before = require('nvim-slack.api').get_token()
  local workspace_seen = call_set()
  local workspace_notices = {}
  vim.notify = function(msg, level)
    workspace_notices[#workspace_notices + 1] = tostring(msg)
    return real_notify(msg, level)
  end
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_feedkeys('W', 'x', false)
  vim.wait(1000, function()
    return #workspace_notices > 0
  end, 20)
  vim.notify = real_notify
  local workspace_said = false
  for _, msg in ipairs(workspace_notices) do
    if msg:find('Telescope', 1, true) and msg:find('required', 1, true) then
      workspace_said = true
    end
  end
  if not workspace_said then
    fail('W without telescope did not say it is required: ' .. table.concat(workspace_notices, ' | '))
  end
  if state.view_mode ~= 'channel' then
    fail('W without telescope replaced the chat: ' .. tostring(state.view_mode))
  end
  if table.concat(chat_lines(), '\n') ~= workspace_before then
    fail('W without telescope changed the chat: ' .. table.concat(chat_lines(), '\n'))
  end
  if channel_text() ~= channels_before then
    fail('W without telescope changed the channel list')
  end
  if require('nvim-slack.api').get_token() ~= token_before then
    fail('W without telescope switched the workspace')
  end
  for _, body in ipairs(new_calls(workspace_seen)) do
    if body:find('auth.test', 1, true) or body:find('conversations.list', 1, true) then
      fail('W without telescope still contacted slack')
    end
  end
  vim.api.nvim_set_current_win(state.messages_win)
end)()

local function jump_key(key, mode, win)
  vim.api.nvim_set_current_win(win)
  return vim.fn.maparg(key, mode, false, true)
end
for _, win in ipairs({ state.messages_win, state.channels_win, state.input_win }) do
  for _, key in ipairs({ '<C-o>', '<C-i>' }) do
    for _, mode in ipairs({ 'n', 'i' }) do
      local map = jump_key(key, mode, win)
      if map.buffer == 1 then
        fail(key .. ' is mapped in ' .. mode .. ' mode')
      end
    end
  end
end

state.channels = {
  { id = 'C_ONE', name = 'one' },
  { id = 'C_TWO', name = 'two' },
  { id = 'C_THREE', name = 'three' },
  { id = 'C_FOUR', name = 'four' },
}
local function open_named(index)
  state.channel_cursor = index
  state.follow_bottom = true
  ui.open_channel()
end
local function chat_id()
  return state.current_channel and state.current_channel.id or ''
end
local function press(keys)
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
end

open_named(1)
open_named(2)
open_named(2)
press('<C-o>')
if chat_id() ~= 'C_ONE' or state.view_mode ~= 'channel' then
  fail('opening the same chat twice added a jump: ' .. chat_id() .. ' ' .. tostring(state.view_mode))
end
open_named(2)
state.mark_thread_on_load = state.messages_buf
ui.open_threads()
if state.messages_buf ~= state.mark_thread_on_load or vim.api.nvim_win_get_buf(state.messages_win) ~= state.mark_thread_on_load then
  fail('the threads dialog replaced the chat buffer')
end
state.mark_thread_on_load = false
press('<C-o>')
wait_until(function()
  return chat_id() == 'C_ONE' and state.view_mode == 'channel'
end, 'ctrl-o from the thread list did not open the previous chat: ' .. chat_id() .. ' ' .. tostring(state.view_mode))

open_named(2)
open_named(3)
press('<C-o>')
wait_until(function()
  return chat_id() == 'C_TWO' and state.view_mode == 'channel'
end, 'ctrl-o did not return to the previous chat: ' .. chat_id())
press('<C-o>')
if chat_id() ~= 'C_ONE' then
  fail('a second older jump did not reach the first chat: ' .. chat_id())
end
press('<C-i>')
wait_until(function()
  return chat_id() == 'C_TWO' and state.view_mode == 'channel'
end, 'ctrl-i did not move to the newer chat: ' .. chat_id())
open_named(4)
press('<C-i>')
if chat_id() ~= 'C_FOUR' or state.view_mode ~= 'channel' then
  fail('opening a chat kept a discarded newer chat: ' .. chat_id() .. ' ' .. tostring(state.view_mode))
end
-- C_THREE was ahead of C_TWO. Opening C_FOUR drops it, so walking back
-- never stops there.
press('<C-o>')
if chat_id() ~= 'C_TWO' or state.view_mode ~= 'channel' then
  fail('ctrl-o after a new chat did not return to the chat that was left: ' .. chat_id())
end
press('<C-o>')
if chat_id() == 'C_THREE' then
  fail('a forward place stayed in the jump list')
end
if chat_id() ~= 'C_ONE' or state.view_mode ~= 'channel' then
  fail('the next older place was not the first chat: ' .. chat_id())
end
if vim.o.jumpoptions:find('stack', 1, true) then
  fail('jumpoptions stack was left on: ' .. vim.o.jumpoptions)
end
-- A count walks that many buffer changes. These three opens are in a row,
-- so two steps back is the first of them.
open_named(1)
open_named(2)
open_named(3)
press('2<C-o>')
if chat_id() ~= 'C_ONE' or state.view_mode ~= 'channel' then
  fail('a count did not walk back through chats: ' .. chat_id() .. ' ' .. tostring(state.view_mode))
end

open_named(1)
state.selected_message = { type = 'message', user = 'U_ZED', text = 'hello', ts = '10.000' }
ui.open_thread()
if state.view_mode ~= 'thread' or chat_id() ~= 'C_ONE' then
  fail('thread did not open for the jump list: ' .. tostring(state.view_mode) .. ' ' .. chat_id())
end
press('<C-o>')
if state.view_mode ~= 'channel' or chat_id() ~= 'C_ONE' then
  fail('ctrl-o from a thread did not return to its chat: ' .. tostring(state.view_mode) .. ' ' .. chat_id())
end
press('<C-i>')
if state.view_mode ~= 'thread' or chat_id() ~= 'C_ONE' then
  fail('ctrl-i did not return to the thread: ' .. tostring(state.view_mode) .. ' ' .. chat_id())
end
ui.go_back()
if state.view_mode ~= 'channel' or chat_id() ~= 'C_ONE' then
  fail('n did not leave the thread for its chat: ' .. tostring(state.view_mode) .. ' ' .. chat_id())
end
press('<C-o>')
if state.view_mode ~= 'thread' or chat_id() ~= 'C_ONE' then
  fail('ctrl-o after n did not return to the thread: ' .. tostring(state.view_mode) .. ' ' .. chat_id())
end

;(function()
  local function row_text(row)
    return vim.api.nvim_buf_get_lines(state.messages_buf, row - 1, row, false)[1] or ''
  end
  local function cursor_row()
    return vim.api.nvim_win_get_cursor(state.messages_win)[1]
  end
  local function cursor_line()
    return row_text(cursor_row())
  end
  local function place_log(tag)
    local rel = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(state.messages_buf), ':.')
    line(tag .. '=' .. chat_id() .. ' buf=' .. rel .. ' row=' .. cursor_row() .. ' | ' .. cursor_line())
  end
  local function put_cursor(row)
    vim.api.nvim_set_current_win(state.messages_win)
    vim.api.nvim_win_set_cursor(state.messages_win, { row, 0 })
  end
  -- CursorMoved does not run until the editor is idle. Give the place list
  -- one beat to see the line before the next motion or chat.
  local function settle()
    vim.wait(200, function()
      return false
    end, 20)
  end
  local function expect_place(pred, what)
    if not vim.wait(4000, pred, 20) then
      fail(what() .. ': ' .. chat_id() .. ' ' .. cursor_line())
    end
  end

  state.channels = {
    { id = 'C_PLACES', name = 'places' },
    { id = 'C_OTHER', name = 'other' },
  }
  open_named(1)
  if chat_id() ~= 'C_PLACES' or #(state.messages or {}) < 2 then
    fail('the place chat did not load more than one message: ' .. tostring(#(state.messages or {})))
  end
  line('place_buf_first=' .. vim.fn.fnamemodify(vim.api.nvim_buf_get_name(state.messages_buf), ':.'))
  local count = vim.api.nvim_buf_line_count(state.messages_buf)
  local later_row = nil
  for row = count, 2, -1 do
    if row_text(row) ~= '' then
      later_row = row
      break
    end
  end
  if not later_row then
    fail('the place chat has no later line')
  end
  put_cursor(later_row)
  settle()
  local later_text = cursor_line()
  if later_text == '' or later_text == row_text(1) then
    fail('the later line is not distinct from the top: ' .. later_text)
  end
  press('gg')
  settle()
  local top_text = cursor_line()
  if chat_id() ~= 'C_PLACES' or top_text == later_text or top_text ~= row_text(1) then
    fail('gg did not go to the top of the chat: ' .. top_text)
  end
  open_named(2)
  if chat_id() ~= 'C_OTHER' then
    fail('opening another chat did not leave the place chat: ' .. chat_id())
  end
  line('place_buf_second=' .. vim.fn.fnamemodify(vim.api.nvim_buf_get_name(state.messages_buf), ':.'))
  press('<C-o>')
  expect_place(function()
    return chat_id() == 'C_PLACES' and state.view_mode == 'channel' and cursor_row() == 1 and cursor_line() == top_text
  end, function()
    return 'ctrl-o did not return to the top of the first chat'
  end)
  place_log('gg_back_top')
  press('<C-o>')
  expect_place(function()
    return chat_id() == 'C_PLACES'
      and state.view_mode == 'channel'
      and cursor_row() == later_row
      and cursor_line() == later_text
  end, function()
    return 'ctrl-o did not return to the line from before gg'
  end)
  place_log('gg_back_earlier')
  press('<C-i>')
  expect_place(function()
    return chat_id() == 'C_PLACES' and cursor_row() == 1 and cursor_line() == top_text
  end, function()
    return 'ctrl-i did not walk forward to the top of the first chat'
  end)
  place_log('gg_forward_top')
  press('<C-i>')
  expect_place(function()
    return chat_id() == 'C_OTHER' and state.view_mode == 'channel'
  end, function()
    return 'ctrl-i did not walk forward to the second chat'
  end)
  place_log('gg_forward_chat')

  open_named(1)
  count = vim.api.nvim_buf_line_count(state.messages_buf)
  -- gg above already recorded row 1 and later_row. j must start somewhere else,
  -- or the next older jump is that line and looks like j recorded it.
  local before_row = nil
  for row = 2, count - 1 do
    local here = row_text(row)
    local below = row_text(row + 1)
    if row ~= later_row and here ~= '' and below ~= '' and here ~= below then
      before_row = row
      break
    end
  end
  if not before_row then
    fail('j has no next line in the place chat')
  end
  put_cursor(before_row)
  settle()
  local before_text = cursor_line()
  press('j')
  settle()
  local landed = cursor_line()
  if chat_id() ~= 'C_PLACES' or landed == before_text or landed == '' then
    fail('j did not move one line: ' .. before_text .. ' -> ' .. landed)
  end
  open_named(2)
  press('<C-o>')
  expect_place(function()
    return chat_id() == 'C_PLACES'
      and state.view_mode == 'channel'
      and cursor_row() == before_row + 1
      and cursor_line() == landed
  end, function()
    return 'ctrl-o after j did not land on the line j moved to'
  end)
  place_log('j_back')
  press('<C-o>')
  vim.wait(2000, function()
    return not (chat_id() == 'C_PLACES' and cursor_row() == before_row and cursor_line() == before_text)
  end, 20)
  if chat_id() == 'C_PLACES' and cursor_row() == before_row and cursor_line() == before_text then
    fail('j left an extra older place: row ' .. cursor_row() .. ' ' .. cursor_line())
  end
  place_log('j_no_extra')
  line('j_skipped=' .. before_text)
end)()

;(function()
  local function rel_name(buf)
    return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ':.')
  end
  local function mark_current()
    vim.api.nvim_set_current_win(state.messages_win)
    local cursor = vim.api.nvim_win_get_cursor(0)
    return {
      value = rel_name(vim.api.nvim_get_current_buf()),
      context = { row = cursor[1], col = cursor[2] },
    }
  end
  local function harpoon_select(item)
    local bufnr = vim.fn.bufnr('^' .. item.value .. '$')
    local set_position = false
    if bufnr == -1 then
      set_position = true
      bufnr = vim.fn.bufadd(item.value)
    end
    if not vim.api.nvim_buf_is_loaded(bufnr) then
      vim.fn.bufload(bufnr)
    end
    vim.api.nvim_set_current_win(state.messages_win)
    vim.api.nvim_set_current_buf(bufnr)
    if set_position then
      local count = vim.api.nvim_buf_line_count(bufnr)
      local row = item.context.row
      if row > count then
        row = count
      end
      if row < 1 then
        row = 1
      end
      vim.api.nvim_win_set_cursor(0, { row, item.context.col or 0 })
    end
    return bufnr
  end

  state.channels = {
    { id = 'C_PLACES', name = 'places' },
    { id = 'C_OTHER', name = 'other' },
  }
  open_named(1)
  local places_text = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  if not places_text:find('place alpha', 1, true) then
    fail('the first chat did not paint its messages: ' .. places_text)
  end
  local marked_row
  local lines = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
  for i, text in ipairs(lines) do
    if text:find('place gamma', 1, true) then
      marked_row = i
      break
    end
  end
  if not marked_row then
    fail('the first chat has no line to mark')
  end
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_win_set_cursor(state.messages_win, { marked_row, 0 })
  local marked_line = vim.api.nvim_buf_get_lines(state.messages_buf, marked_row - 1, marked_row, false)[1] or ''
  local mark = mark_current()
  if mark.context.row ~= marked_row or marked_line == '' then
    fail('the mark did not record the cursor row')
  end
  line('place_mark=' .. mark.value .. ' row=' .. mark.context.row .. ' | ' .. marked_line)
  open_named(2)
  local second = rel_name(state.messages_buf)
  if second == mark.value or not second:find('C_OTHER', 1, true) then
    fail('the second chat did not get its own buffer: ' .. second)
  end
  local other_text = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  harpoon_select(mark)
  local selected = rel_name(vim.api.nvim_get_current_buf())
  local selected_text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
  if selected ~= mark.value or not selected_text:find('place alpha', 1, true) or selected_text == other_text then
    fail('a loaded mark did not show the first chat: ' .. selected .. ' ' .. selected_text)
  end
  open_named(2)
  local listed = vim.fn.bufnr('^' .. mark.value .. '$')
  if listed == -1 then
    fail('the first chat buffer was already gone')
  end
  vim.api.nvim_buf_delete(listed, { force = true })
  if vim.fn.bufnr('^' .. mark.value .. '$') ~= -1 then
    fail('wiping the chat left its buffer behind')
  end
  harpoon_select(mark)
  local restored = vim.api.nvim_get_current_line()
  if rel_name(vim.api.nvim_get_current_buf()) ~= mark.value or restored ~= marked_line then
    fail('a wiped mark did not land on the marked line: ' .. restored)
  end
  local restored_text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
  if not restored_text:find('place alpha', 1, true) or restored_text:find('other room', 1, true) then
    fail('a wiped mark showed the wrong chat: ' .. restored_text)
  end
end)()

;(function()
  local function row_with(fragment)
    local lines = vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
    for i, row in ipairs(lines) do
      if row:find(fragment, 1, true) then
        return i
      end
    end
  end
  local function chat_text()
    return table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  end
  state.channels = {
    { id = 'C_EDITA', name = 'edita' },
    { id = 'C_EDITB', name = 'editb' },
  }
  open_named(1)
  open_named(2)
  press('<C-o>')
  if chat_id() ~= 'C_EDITA' or state.view_mode ~= 'channel' then
    fail('ctrl-o did not return to the chat before the edit: ' .. chat_id() .. ' ' .. tostring(state.view_mode))
  end
  local own_row = row_with('my note in a')
  if not own_row then
    fail('the signed-in message was not on screen: ' .. chat_text())
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })
  vim.api.nvim_buf_set_lines(state.messages_buf, own_row - 1, own_row, false, { '  my note in a changed' })
  vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.messages_buf })
  local after_own = chat_text()
  if not after_own:find('my note in a changed', 1, true) or after_own:find('other chat text beta', 1, true) then
    fail('editing after ctrl-o wrote the other chat: ' .. after_own)
  end
  local zed_row = row_with('zed note in a')
  if not zed_row then
    fail('the other person message was not on screen: ' .. after_own)
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.messages_buf })
  vim.api.nvim_buf_set_lines(state.messages_buf, zed_row - 1, zed_row, false, { '  CHANGED zed' })
  vim.api.nvim_exec_autocmds('TextChanged', { buffer = state.messages_buf })
  local guarded = chat_text()
  if guarded:find('CHANGED zed', 1, true) or not guarded:find('zed note in a', 1, true) then
    fail("someone else's line was not restored after ctrl-o: " .. guarded)
  end
  if guarded:find('other chat text beta', 1, true) or not guarded:find('my note in a changed', 1, true) then
    fail('rejecting an edit wrote the other chat: ' .. guarded)
  end
end)()

line('chat_places=true')
line('chat_jumps=true')

local threads = require('nvim-slack.ui.threads')
local limit = threads.recent_limit
local newest_n = limit + 5
for i = 1, newest_n do
  local ts = string.format('1800000000.%06d', i)
  threads.observe_parent('C_CAP', {
    type = 'message',
    user = 'U_ZED',
    text = 'cap ' .. i,
    ts = ts,
    thread_ts = ts,
    reply_count = 1,
    latest_reply = ts,
    subscribed = true,
    unread_count = 0,
    last_read = ts,
  })
end
threads.observe_message('C_CAP', {
  type = 'message',
  user = 'U_ZED',
  text = 'too old to probe',
  ts = '1000000000.000001',
  reply_count = 2,
  latest_reply = '1000000000.000009',
})
threads.observe_message('C_CAP', {
  type = 'message',
  user = 'U_ZED',
  text = 'new enough to probe',
  ts = '1900000000.000001',
  reply_count = 2,
  latest_reply = '1900000000.000009',
})
local capped = threads.recent()
local inside = newest_n - (limit - 2)
local outside = inside - 1
if #capped ~= limit - 1 then
  fail('thread list kept ' .. #capped .. ' rows')
end
if capped[1].text ~= 'cap ' .. newest_n or capped[#capped].text ~= 'cap ' .. inside then
  fail('thread list is not the newest rows: ' .. capped[1].text .. ' .. ' .. capped[#capped].text)
end
for _, entry in ipairs(capped) do
  if entry.text == 'cap ' .. outside or entry.text == 'too old to probe' or entry.text == 'new enough to probe' then
    fail('an older thread stayed in the list: ' .. entry.text)
  end
end
local saw_new, saw_old = false, false
for _, entry in ipairs(threads.pending('C_CAP')) do
  if entry.text == 'new enough to probe' then
    saw_new = true
  end
  if entry.text == 'too old to probe' or entry.text == 'cap ' .. outside then
    saw_old = true
  end
end
if not saw_new or saw_old then
  fail('an older thread was still looked up')
end
line('recent_threads_capped=true')

;(function()
  vim.env.NVIM_SLACK_THREAD_FIXTURE = nil
  local telescope_root = scratch .. '/telescope-rtp'
  vim.fn.mkdir(telescope_root .. '/lua/telescope/actions', 'p')

  local function write_mod(rel, src)
    vim.fn.writefile(vim.split(src, '\n', { plain = true }), telescope_root .. '/' .. rel)
  end

  write_mod('lua/telescope/init.lua', 'return {}\n')
  write_mod('lua/telescope/pickers.lua', [[
local pickers = {}

local function merge(opts, defaults)
  local result = {}
  for k, v in pairs(defaults or {}) do
    result[k] = v
  end
  for k, v in pairs(opts or {}) do
    result[k] = v
  end
  return result
end

function pickers.new(opts, defaults)
  local config = merge(opts, defaults)
  local picker = { opts = config }
  function picker:find()
    if self.opts.attach_mappings then
      local returned = self.opts.attach_mappings(0, function() end)
      if returned == nil then
        error('attach mappings must return a value')
      end
    end
    pickers.last = self
  end
  function picker:refresh(finder)
    self.refreshed = finder
    self.refreshes = self.refreshes or {}
    local copy = {}
    for _, entry in ipairs(finder and finder.results or {}) do
      copy[#copy + 1] = tostring(entry.display or '')
    end
    self.refreshes[#self.refreshes + 1] = copy
  end
  return picker
end

return pickers
]])
  write_mod('lua/telescope/finders.lua', [[
local finders = {}

function finders.new_table(opts)
  opts = opts or {}
  local source = opts.results or {}
  local maker = opts.entry_maker
  local results = {}
  for i, item in ipairs(source) do
    local entry = maker and maker(item) or item
    if entry then
      if type(entry.display) == 'function' then
        local text, hl = entry:display()
        entry.highlights = hl
        entry.display = text
      end
      entry.index = entry.index or i
      results[#results + 1] = entry
    end
  end
  return { results = results, close = function() end }
end

return finders
]])
  write_mod('lua/telescope/sorters.lua', [[
local sorters = {}

function sorters.empty()
  return { name = 'empty' }
end

return sorters
]])
  write_mod('lua/telescope/previewers.lua', [[
local previewers = {}

function previewers.new_buffer_previewer(opts)
  opts = opts or {}
  return {
    kind = 'buffer',
    title = opts.title,
    dyn_title = opts.dyn_title,
    define_preview = opts.define_preview,
    get_buffer_by_name = opts.get_buffer_by_name,
    teardown = opts.teardown,
  }
end

return previewers
]])
  write_mod('lua/telescope/actions/init.lua', [[
local actions = {}

actions.select_default = {}

function actions.select_default:replace(fn)
  actions.selected = fn
end

function actions.close() end

return actions
]])
  write_mod('lua/telescope/actions/state.lua', [[
local selected
local M = {}

function M.get_selected_entry()
  return selected
end

function M.set_selected_entry(entry)
  selected = entry
end

return M
]])

  vim.opt.runtimepath:prepend(telescope_root)
  package.loaded['telescope'] = nil
  package.loaded['telescope.pickers'] = nil
  package.loaded['telescope.finders'] = nil
  package.loaded['telescope.sorters'] = nil
  package.loaded['telescope.actions'] = nil
  package.loaded['telescope.actions.state'] = nil

  local function fw_map(buf, mode)
    local seen = {}
    for _, item in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
      seen[#seen + 1] = item.lhs
      if item.lhs == '<Space>fw' or item.lhs == ' fw' then
        return item
      end
    end
    return nil, seen
  end

  local panes = {
    { buf = state.channels_buf, label = 'channel list' },
    { buf = state.messages_buf, label = 'message pane' },
    { buf = state.input_buf, label = 'composer' },
  }
  for _, pane in ipairs(panes) do
    local map, seen = fw_map(pane.buf, 'n')
    if not map then
      fail(pane.label .. ' has no message search map: ' .. table.concat(seen, ', '))
    end
    for _, item in ipairs(vim.api.nvim_buf_get_keymap(pane.buf, 'i')) do
      if item.lhs == '<Space>fw' or item.lhs == ' fw' then
        fail(pane.label .. ' searches messages while typing')
      end
    end
  end

  local other = vim.api.nvim_create_buf(false, true)
  local foreign = fw_map(other, 'n')
  vim.api.nvim_buf_delete(other, { force = true })
  if foreign then
    fail('a non-slack buffer has a message search map')
  end

  ;(function()
    local threads_mod = require('nvim-slack.ui.threads')
    local pickers_mod = require('telescope.pickers')
    local actions = require('telescope.actions')
    local action_state = require('telescope.actions.state')
    local limit = threads_mod.recent_limit
    local total = limit + 8
    local oldest_kept = total - limit + 1
    local fixture = { C_STALE = {}, C_MID = {}, C_FRESH = {} }
    local function slot(i)
      if i <= 12 then
        return 'C_STALE'
      end
      if i <= 20 then
        return 'C_MID'
      end
      return 'C_FRESH'
    end
    for i = 1, total do
      local ts = string.format('%d.%06d', 2100000000, i)
      local bucket = fixture[slot(i)]
      bucket[#bucket + 1] = {
        type = 'message',
        user = 'U_ZED',
        text = 'thread ' .. i,
        ts = ts,
        reply_count = 1,
        latest_reply = ts,
      }
    end
    local fixture_path = scratch .. '/thread-fixture.json'
    vim.fn.writefile({ vim.json.encode(fixture) }, fixture_path)
    vim.env.NVIM_SLACK_THREAD_FIXTURE = fixture_path
    threads_mod.reset()

    state.messages = {
      { type = 'message', user = 'U_ZED', text = 'pane stays on this chat', ts = '12.000' },
    }
    state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
    state.loaded_channel_id = 'C_ALPHA'
    state.fresh_history['C_ALPHA'] = '12.000'
    state.view_mode = 'channel'
    state.thread_parent = nil
    state.thread_messages = {}
    state.follow_bottom = true
    ui.render_messages({ ignore_edits = true })
    local stayed = table.concat(chat_lines(), '\n')
    if not stayed:find('pane stays on this chat', 1, true) then
      fail('thread dialog fixture did not render the open chat: ' .. stayed)
    end
    state.loaded_channel_id = nil
    vim.env.NVIM_SLACK_LIST_THREADS = '1'
    local seen = call_set()
    ui.refresh_channels()
    vim.env.NVIM_SLACK_LIST_THREADS = nil
    if not state.channels[1] or state.channels[1].id ~= 'C_STALE' then
      fail('the channel list did not load the thread channels')
    end
    if not vim.wait(5000, function()
      for _, body in ipairs(new_calls(seen)) do
        if body:find('conversations.history', 1, true)
            or body:find('conversations.replies', 1, true)
            or body:find('search.messages', 1, true) then
          return true
        end
      end
      return false
    end, 20) then
      fail('the thread fill did not start when the channel list loaded')
    end

    local function thread_ids(lines)
      local ids = {}
      for _, text in ipairs(lines) do
        local shown = type(text) == 'table' and (text.display or text.text) or text
        local n = tostring(shown):match('thread (%d+)')
        if n then
          ids[#ids + 1] = tonumber(n)
        end
      end
      return ids
    end

    local function press_t(win)
      vim.api.nvim_set_current_win(win)
      pickers_mod.last = nil
      vim.api.nvim_feedkeys('T', 'x', false)
    end

    press_t(state.messages_win)
    if not vim.wait(20000, function()
      local picker = pickers_mod.last
      local results = picker and picker.refreshed and picker.refreshed.results
      return picker
        and picker.opts
        and picker.opts.prompt_title == 'Threads'
        and state.view_mode == 'channel'
        and state.thread_scanning == false
        and results
        and #results == limit
    end, 20) then
      fail('T did not open the newest threads: ' .. tostring(state.view_mode) .. ' ' .. table.concat(chat_lines(), ' | '))
    end
    local picker = pickers_mod.last
    local thread_preview = picker.opts.previewer
    if type(thread_preview) ~= 'table' or type(thread_preview.define_preview) ~= 'function' then
      fail('the thread dialog has no preview')
    end
    if thread_preview.title ~= 'Thread' then
      fail('the thread preview is not labeled')
    end
    if picker.opts.layout_strategy ~= 'horizontal' or not picker.opts.layout_config or not picker.opts.layout_config.horizontal or picker.opts.layout_config.horizontal.mirror ~= false then
      fail('the thread dialog does not keep the preview on the right')
    end
    if not picker.opts.sorter or picker.opts.sorter.name ~= 'empty' then
      fail('the thread dialog uses a fuzzy sorter')
    end
    if type(picker.opts.on_input_filter_cb) ~= 'function' then
      fail('the thread dialog has no prompt filter')
    end
    if type(actions.selected) ~= 'function' then
      fail('enter on a thread is not telescope select')
    end
    local open_chat = table.concat(chat_lines(), '\n')
    if open_chat ~= stayed or state.view_mode == 'threads' then
      fail('T replaced the open chat: ' .. tostring(state.view_mode) .. ' ' .. open_chat)
    end

    local final_ids = thread_ids(picker.refreshed.results)
    if #final_ids ~= limit or final_ids[1] ~= total or final_ids[limit] ~= oldest_kept then
      fail('picker rows are not the newest 20: ' .. table.concat(picker.refreshes[#picker.refreshes] or {}, ' | '))
    end
    for i, id in ipairs(final_ids) do
      if id ~= total - i + 1 then
        fail('picker rows are not newest first')
      end
    end
    local shown = {}
    local saw_thread = false
    for _, lines in ipairs(picker.refreshes or {}) do
      local ids = thread_ids(lines)
      if saw_thread and #ids == 0 then
        fail('thread rows were cleared')
      end
      if #ids > 0 then
        saw_thread = true
        if ids[1] ~= total then
          fail('a thread paint did not start with the newest: ' .. table.concat(lines, ' | '))
        end
        for _, id in ipairs(ids) do
          if id < oldest_kept or id > total then
            fail('a thread outside the newest 20 was listed: thread ' .. id)
          end
          shown[id] = true
        end
        for id in pairs(shown) do
          local still = false
          for _, other in ipairs(ids) do
            if other == id then
              still = true
              break
            end
          end
          if not still then
            fail('thread ' .. id .. ' was listed and then removed')
          end
        end
      end
    end
    if not saw_thread then
      fail('the dialog never listed a thread')
    end

    local names = {}
    for _, name in ipairs(vim.fn.readdir(call_dir)) do
      if not seen[name] then
        names[#names + 1] = name
      end
    end
    table.sort(names, function(a, b)
      local ans, aseq = a:match('^call%-%d+%-(%d+)%-(%d+)%.txt$')
      local bns, bseq = b:match('^call%-%d+%-(%d+)%-(%d+)%.txt$')
      ans, bns = ans or '', bns or ''
      if ans ~= bns then
        return ans < bns
      end
      return (tonumber(aseq) or 0) < (tonumber(bseq) or 0)
    end)
    local stale_at, fresh_at
    local replies = {}
    for index, name in ipairs(names) do
      local body = table.concat(vim.fn.readfile(call_dir .. '/' .. name), '\n')
      if body:find('conversations.history', 1, true) and body:find('C_STALE', 1, true) then
        stale_at = stale_at or index
      end
      if body:find('conversations.history', 1, true) and body:find('C_FRESH', 1, true) then
        fresh_at = fresh_at or index
      end
      if body:find('conversations.replies', 1, true) then
        replies[#replies + 1] = body:match('ts=(2100000000%.%d+)')
      end
    end
    if not stale_at or not fresh_at or stale_at >= fresh_at then
      fail('older channel history did not return first')
    end
    local newest_ts = string.format('%d.%06d', 2100000000, total)
    local oldest_ts = string.format('%d.%06d', 2100000000, oldest_kept)
    if replies[1] ~= newest_ts then
      fail('the first lookup was not the newest thread: ' .. tostring(replies[1]))
    end
    if replies[#replies] ~= oldest_ts or #replies ~= limit then
      fail('lookups were not the newest 20: ' .. tostring(#replies))
    end
    for i = 1, oldest_kept - 1 do
      local old_ts = string.format('%d.%06d', 2100000000, i)
      for _, ts in ipairs(replies) do
        if ts == old_ts then
          fail('an older thread was looked up: ' .. old_ts)
        end
      end
    end

    local only = picker.opts.on_input_filter_cb('thread ' .. total)
    local only_rows = only and only.updated_finder and only.updated_finder.results or {}
    if #only_rows ~= 1 or not tostring(only_rows[1].display):find('thread ' .. total, 1, true) then
      fail('the prompt did not keep the matching thread')
    end
    local none = picker.opts.on_input_filter_cb('zzzz-absent')
    local none_rows = none and none.updated_finder and none.updated_finder.results or {}
    if #none_rows ~= 0 then
      fail('the prompt kept a thread that does not match')
    end
    local restored = picker.opts.on_input_filter_cb('')
    local restored_rows = restored and restored.updated_finder and restored.updated_finder.results or {}
    local restored_ids = thread_ids(restored_rows)
    if #restored_ids ~= limit or restored_ids[1] ~= total then
      fail('clearing the prompt did not restore the newest threads')
    end
    local spanned = picker.opts.on_input_filter_cb('fresh.*thread ' .. total)
    local spanned_rows = spanned and spanned.updated_finder and spanned.updated_finder.results or {}
    if #spanned_rows ~= 1 or not tostring(spanned_rows[1].display):find('thread ' .. total, 1, true) then
      fail('a regex prompt did not keep the thread: ' .. tostring(spanned_rows[1] and spanned_rows[1].display))
    end
    local ignore_case = picker.opts.on_input_filter_cb('FRESH.*THREAD ' .. total)
    local ignore_rows = ignore_case and ignore_case.updated_finder and ignore_case.updated_finder.results or {}
    if #ignore_rows ~= 1 or not tostring(ignore_rows[1].display):find('thread ' .. total, 1, true) then
      fail('a regex prompt is case sensitive')
    end
    local several = picker.opts.on_input_filter_cb('fresh.*thread 2')
    local several_rows = several and several.updated_finder and several.updated_finder.results or {}
    local several_ids = thread_ids(several_rows)
    if #several_ids ~= 8 or several_ids[1] ~= total then
      fail('a regex prompt did not keep the later fresh threads: ' .. table.concat(several_ids, ', '))
    end
    local backwards = picker.opts.on_input_filter_cb('thread ' .. total .. '.*fresh')
    local backwards_rows = backwards and backwards.updated_finder and backwards.updated_finder.results or {}
    if #backwards_rows ~= 0 then
      fail('a regex prompt matched text out of order')
    end
    local unfinished = picker.opts.on_input_filter_cb('[')
    local unfinished_rows = unfinished and unfinished.updated_finder and unfinished.updated_finder.results or {}
    if #unfinished_rows ~= 0 then
      fail('an unfinished regex kept a thread')
    end
    picker.opts.on_input_filter_cb('')

    require('nvim-slack.ui.thread_picker').dismiss()
    if state.view_mode ~= 'channel' or table.concat(chat_lines(), '\n') ~= stayed then
      fail('closing the dialog without a choice changed the chat: ' .. tostring(state.view_mode) .. ' ' .. table.concat(chat_lines(), '\n'))
    end

    local warm_seen = call_set()
    press_t(state.messages_win)
    if not vim.wait(2000, function()
      local current = pickers_mod.last
      local results = current and current.opts and current.opts.finder and current.opts.finder.results
      return current
        and current.opts.prompt_title == 'Threads'
        and state.view_mode == 'channel'
        and results
        and #results == limit
    end, 20) then
      fail('a second T did not open with the threads already listed')
    end
    local warm = pickers_mod.last
    local warm_ids = thread_ids(warm.opts.finder.results)
    if #warm_ids ~= limit or warm_ids[1] ~= total or warm_ids[limit] ~= oldest_kept then
      fail('a second T did not list the newest threads immediately')
    end
    if table.concat(chat_lines(), '\n') ~= stayed then
      fail('a second T replaced the chat')
    end
    for _, body in ipairs(new_calls(warm_seen)) do
      if body:find('conversations.history', 1, true) or body:find('conversations.replies', 1, true) then
        fail('a second T fetched threads that were already loaded')
      end
    end
    require('nvim-slack.ui.thread_picker').dismiss()

    ;(function()
      local real_now = vim.loop.now
      vim.loop.now = function()
        return real_now() + 120000
      end
      local clock_seen = call_set()
      press_t(state.messages_win)
      local opened = vim.wait(2000, function()
        local current = pickers_mod.last
        local results = current and current.opts and current.opts.finder and current.opts.finder.results
        return current
          and current.opts.prompt_title == 'Threads'
          and results
          and #results == limit
      end, 20)
      local clock_picker = pickers_mod.last
      local clock_results = clock_picker and clock_picker.opts and clock_picker.opts.finder and clock_picker.opts.finder.results or {}
      vim.loop.now = real_now
      local clock_ids = thread_ids(clock_results)
      if not opened or #clock_ids ~= limit or clock_ids[1] ~= total or clock_ids[#clock_ids] ~= oldest_kept then
        fail('threads were gone after a minute: ' .. table.concat(clock_ids, ','))
      end
      if state.view_mode ~= 'channel' or table.concat(chat_lines(), '\n') ~= stayed then
        fail('T after a minute replaced the chat')
      end
      local fetched = vim.wait(1000, function()
        for _, body in ipairs(new_calls(clock_seen)) do
          if body:find('conversations.history', 1, true)
              or body:find('conversations.replies', 1, true)
              or body:find('search.messages', 1, true) then
            return true
          end
        end
        return false
      end, 20)
      if fetched then
        fail('T after a minute fetched threads that were already shown')
      end
      require('nvim-slack.ui.thread_picker').dismiss()
    end)()

    ;(function()
      threads_mod.observe_parent('C_FRESH', {
        text = 'thread incoming',
        ts = '2100000001.000100',
        thread_ts = '2100000001.000100',
        latest_reply = '2100000001.000200',
        subscribed = true,
        last_read = '2100000001.000100',
        unread_count = 3,
        reply_count = 2,
        user = 'U_ZED',
      })
      local newer_seen = call_set()
      press_t(state.messages_win)
      local opened = vim.wait(2000, function()
        local current = pickers_mod.last
        local results = current and current.opts and current.opts.finder and current.opts.finder.results
        if not current or not current.opts or current.opts.prompt_title ~= 'Threads' or not results or #results == 0 then
          return false
        end
        for _, entry in ipairs(results) do
          if tostring(entry.display):find('thread incoming', 1, true) then
            return true
          end
        end
        return false
      end, 20)
      local newer = pickers_mod.last
      local newer_rows = newer and newer.opts and newer.opts.finder and newer.opts.finder.results or {}
      if not opened or #newer_rows == 0 then
        fail('a newer thread opened an empty dialog')
      end
      local saw_incoming = false
      local caught_up = false
      local caught_colored = false
      for _, entry in ipairs(newer_rows) do
        local text = tostring(entry.display)
        if text:find('thread incoming', 1, true) then
          saw_incoming = true
          local blocks = entry.highlights
          local colored = false
          if type(blocks) == 'table' then
            for _, block in ipairs(blocks) do
              local range = block[1]
              if block[2] == 'SlackUnread' and type(range) == 'table' and range[1] == 0 and range[2] == #text then
                colored = true
              end
            end
          end
          if not colored then
            fail('an unread thread row has no highlight: ' .. text)
          end
        end
        if text:find('thread ' .. total, 1, true) and not text:find('thread incoming', 1, true) then
          caught_up = true
          local blocks = entry.highlights
          if type(blocks) == 'table' then
            for _, block in ipairs(blocks) do
              if block[2] == 'SlackUnread' then
                caught_colored = true
              end
            end
          end
        end
      end
      if not saw_incoming then
        fail('a newer thread did not enter the list')
      end
      if not caught_up then
        fail('a caught-up thread is missing from the dialog')
      end
      if caught_colored then
        fail('a caught-up thread used the unread highlight')
      end
      local newer_ids = thread_ids(newer_rows)
      if #newer_ids ~= limit - 1 then
        fail('a newer thread did not take one place in the list: ' .. table.concat(newer_ids, ','))
      end
      for _, id in ipairs(newer_ids) do
        if id == oldest_kept then
          fail('an older thread stayed after a newer one arrived')
        end
      end
      local fetched = vim.wait(1000, function()
        for _, body in ipairs(new_calls(newer_seen)) do
          if body:find('conversations.history', 1, true)
              or body:find('conversations.replies', 1, true)
              or body:find('search.messages', 1, true) then
            return true
          end
        end
        return false
      end, 20)
      if fetched then
        fail('a newer thread made Slack reload the list')
      end
      require('nvim-slack.ui.thread_picker').dismiss()
    end)()

    vim.env.NVIM_SLACK_THREAD_FIXTURE = nil
    threads_mod.reset()
    state.channels = {
      { id = 'C_OLDER', name = 'older' },
      { id = 'C_UNREAD', name = 'alpha' },
      { id = 'C_QUIET', name = 'quiet' },
    }
    state.loaded_channel_id = nil
    state.thread_parent = nil
    state.view_mode = 'channel'
    local unread_seen = call_set()
    press_t(state.channels_win)
    if not vim.wait(20000, function()
      local current = pickers_mod.last
      local results = current and current.refreshed and current.refreshed.results
      return current
        and current.opts
        and current.opts.prompt_title == 'Threads'
        and state.view_mode == 'channel'
        and state.thread_scanning == false
        and results
        and #results == 2
    end, 20) then
      local current = pickers_mod.last
      local shown_rows = current and current.refreshed and current.refreshed.results or {}
      local texts = {}
      for _, entry in ipairs(shown_rows) do
        texts[#texts + 1] = tostring(entry.display)
      end
      fail('T on the channel list did not list the followed threads: ' .. table.concat(texts, ' | ') .. ' mode ' .. tostring(state.view_mode))
    end
    if table.concat(chat_lines(), '\n') ~= stayed then
      fail('T on the channel list replaced the chat: ' .. table.concat(chat_lines(), '\n'))
    end
    picker = pickers_mod.last
    local displays = {}
    for _, entry in ipairs(picker.refreshed.results) do
      displays[#displays + 1] = tostring(entry.display)
    end
    if not displays[1] or not displays[1]:find('#alpha', 1, true) or not displays[1]:find('2 new', 1, true) or not displays[1]:find('the lab notes are in the bundle', 1, true) then
      fail('the newest thread is not first: ' .. table.concat(displays, ' | '))
    end
    if not displays[2] or not displays[2]:find('#older', 1, true) or not displays[2]:find('1 new', 1, true) or not displays[2]:find('earlier question', 1, true) then
      fail('the older thread is missing: ' .. table.concat(displays, ' | '))
    end
    local joined = table.concat(displays, '\n')
    if joined:find('old thread', 1, true) or joined:find('#quiet', 1, true) then
      fail('a thread you do not follow was listed: ' .. joined)
    end
    ;(function()
      for _, entry in ipairs(picker.refreshed.results) do
        local text = tostring(entry.display)
        local colored = false
        local blocks = entry.highlights
        if type(blocks) == 'table' then
          for _, block in ipairs(blocks) do
            local range = block[1]
            if block[2] == 'SlackUnread' and type(range) == 'table' and range[1] == 0 and range[2] == #text then
              colored = true
            end
          end
        end
        if not colored then
          fail('an unread thread row has no highlight: ' .. text)
        end
      end
    end)()
    local probed = false
    for _, body in ipairs(new_calls(unread_seen)) do
      if body:find('conversations.replies', 1, true) and body:find('C_UNREAD', 1, true) then
        probed = true
      end
    end
    if not probed then
      fail('an unread thread was not looked up')
    end
    local matched = picker.opts.on_input_filter_cb('bundle')
    local matched_rows = matched and matched.updated_finder and matched.updated_finder.results or {}
    if #matched_rows ~= 1 or not tostring(matched_rows[1].display):find('the lab notes are in the bundle', 1, true) then
      fail('the prompt did not keep the matching unread thread')
    end
    if tostring(matched_rows[1].display):find('earlier question', 1, true) then
      fail('the prompt kept a thread that does not match')
    end
    local dropped = picker.opts.on_input_filter_cb('zzzz-absent')
    if #(dropped and dropped.updated_finder and dropped.updated_finder.results or {}) ~= 0 then
      fail('a non-matching prompt still listed threads')
    end
    local both = picker.opts.on_input_filter_cb('')
    local both_rows = both and both.updated_finder and both.updated_finder.results or {}
    if #both_rows ~= 2 or not tostring(both_rows[1].display):find('#alpha', 1, true) then
      fail('clearing the prompt did not restore newest first')
    end

    local preview = picker.opts.previewer
    local preview_buf = vim.api.nvim_create_buf(false, true)
    local preview_seen = call_set()
    preview.define_preview({ state = { bufnr = preview_buf } }, both_rows[1])
    if not vim.wait(20000, function()
      local text = table.concat(vim.api.nvim_buf_get_lines(preview_buf, 0, -1, false), '\n')
      local parent_at = text:find('the lab notes are in the bundle', 1, true)
      local last_at = text:find('latest lab reply', 1, true)
      return parent_at and last_at and parent_at < last_at
        and not text:find('early lab note', 1, true)
        and not text:find('joined the lab thread', 1, true)
    end, 20) then
      fail('the thread preview did not show the latest messages: ' .. table.concat(vim.api.nvim_buf_get_lines(preview_buf, 0, -1, false), ' | '))
    end
    local walked = vim.wait(1000, function()
      local text = table.concat(vim.api.nvim_buf_get_lines(preview_buf, 0, -1, false), '\n')
      if text:find('early lab note', 1, true) then
        return true
      end
      for _, body in ipairs(new_calls(preview_seen)) do
        if body:find('cursor=lab-tail', 1, true) then
          return true
        end
      end
      return false
    end, 20)
    if walked then
      fail('the thread preview walked back to the start of the thread')
    end
    if table.concat(chat_lines(), '\n') ~= stayed or state.view_mode ~= 'channel' then
      fail('the thread preview replaced the chat: ' .. tostring(state.view_mode) .. ' ' .. table.concat(chat_lines(), '\n'))
    end

    ;(function()
      local before = call_set()
      local multiline_buf = vim.api.nvim_create_buf(false, true)
      local ok_preview, preview_err = pcall(function()
        preview.define_preview({ state = { bufnr = multiline_buf } }, {
          value = {
            channel_id = 'C_UNREAD',
            thread_ts = '1700000000.000100',
            text = 'mina\ndid the task',
          },
        })
      end)
      if not ok_preview then
        fail('a thread preview with a line break crashed: ' .. tostring(preview_err))
      end
      local rows = vim.api.nvim_buf_get_lines(multiline_buf, 0, -1, false)
      local saw_mina, saw_task = false, false
      for _, row in ipairs(rows) do
        if row:find('\n', 1, true) or row:find('\r', 1, true) then
          fail('a thread preview kept a line break inside one row: ' .. table.concat(rows, ' | '))
        end
        if row == 'mina' then
          saw_mina = true
        end
        if row == 'did the task' then
          saw_task = true
        end
      end
      if not saw_mina or not saw_task then
        fail('a thread preview dropped a line break: ' .. table.concat(rows, ' | '))
      end
      preview.teardown()
      vim.wait(2000, function()
        return #new_calls(before) > 0
      end, 20)
    end)()

    action_state.set_selected_entry(both_rows[1])
    actions.selected(0)
    if state.view_mode ~= 'thread' then
      fail('enter on a thread did not open it: ' .. tostring(state.view_mode))
    end
    local opened = table.concat(chat_lines(), '\n')
    if not opened:find('the lab notes are in the bundle', 1, true) then
      fail('the chosen thread is not on screen: ' .. opened)
    end
    if opened:find('pane stays on this chat', 1, true) or opened:find('No recent threads', 1, true) then
      fail('enter left the previous chat on screen: ' .. opened)
    end

    press_t(state.messages_win)
    if not vim.wait(2000, function()
      local current = pickers_mod.last
      return current and current.opts and current.opts.prompt_title == 'Threads'
    end, 20) then
      fail('T from an open thread did not open the dialog')
    end
    if state.view_mode ~= 'thread' or not table.concat(chat_lines(), '\n'):find('the lab notes are in the bundle', 1, true) then
      fail('T from an open thread replaced the chat: ' .. tostring(state.view_mode) .. ' ' .. table.concat(chat_lines(), '\n'))
    end
    require('nvim-slack.ui.thread_picker').dismiss()
    if state.view_mode ~= 'thread' or not table.concat(chat_lines(), '\n'):find('the lab notes are in the bundle', 1, true) then
      fail('closing the dialog from a thread left the chat: ' .. tostring(state.view_mode) .. ' ' .. table.concat(chat_lines(), '\n'))
    end
    vim.api.nvim_set_current_win(state.messages_win)
    vim.api.nvim_feedkeys('n', 'x', false)
    if state.view_mode ~= 'channel' then
      fail('n from the opened thread did not return to the channel: ' .. tostring(state.view_mode))
    end
    if table.concat(chat_lines(), '\n'):find('No recent threads', 1, true) then
      fail('n opened a threads list')
    end

    ;(function()
      threads_mod.reset()
      vim.env.NVIM_SLACK_RECENT_SEARCH = '1'
      state.channels = {
        { id = 'C_DECOY1', name = 'decoy-one' },
        { id = 'C_RECENT', name = 'recent' },
        { id = 'C_DECOY2', name = 'decoy-two' },
      }
      state.loaded_channel_id = nil
      state.current_channel = { id = 'C_RECENT', name = 'recent' }
      state.view_mode = 'channel'
      state.thread_parent = nil
      state.thread_messages = {}
      state.thread_ts = nil
      local recent_seen = call_set()
      press_t(state.messages_win)
      if not vim.wait(20000, function()
        local current = pickers_mod.last
        local results = current and current.refreshed and current.refreshed.results
        return current
          and current.opts
          and current.opts.prompt_title == 'Threads'
          and state.view_mode == 'channel'
          and state.thread_scanning == false
          and results
          and #results == 3
      end, 20) then
        local current = pickers_mod.last
        local shown_rows = current and current.refreshed and current.refreshed.results or {}
        local texts = {}
        for _, entry in ipairs(shown_rows) do
          texts[#texts + 1] = tostring(entry.display)
        end
        fail('a workspace search did not list the newest threads: ' .. table.concat(texts, ' | '))
      end
      local recent = pickers_mod.last
      local recent_rows = recent.refreshed.results
      local first = tostring(recent_rows[1].display)
      local second = tostring(recent_rows[2].display)
      local third = tostring(recent_rows[3].display)
      if not first:find('#recent', 1, true) or not first:find('recent parent one', 1, true) then
        fail('the newest searched thread is not first: ' .. first)
      end
      if not second:find('#recent', 1, true) or not second:find('recent parent two', 1, true) then
        fail('the older searched thread is missing: ' .. second)
      end
      if not third:find('#recent', 1, true) or not third:find('linked parent', 1, true) then
        fail('a permalink did not become a thread: ' .. third)
      end
      local joined = first .. '\n' .. second .. '\n' .. third
      if joined:find('newer reply on the recent thread', 1, true)
          or joined:find('older reply on the other thread', 1, true)
          or joined:find('linked reply only', 1, true) then
        fail('a thread row used the reply instead of the parent: ' .. joined)
      end
      local searches = 0
      local saw_query = false
      local reply_hits = { ['3000000000.000100'] = false, ['2900000000.000100'] = false, ['2800000000.000100'] = false }
      for _, body in ipairs(new_calls(recent_seen)) do
        if body:find('search.messages', 1, true) then
          searches = searches + 1
          if body:find('is%3Athread', 1, true) then
            saw_query = true
          end
        end
        if body:find('conversations.history', 1, true) then
          fail('a thread search still read a channel history')
        end
        if body:find('C_DECOY1', 1, true) or body:find('C_DECOY2', 1, true) then
          fail('a thread search read a channel it does not need')
        end
        if body:find('conversations.replies', 1, true) then
          for ts in pairs(reply_hits) do
            if body:find('ts=' .. ts, 1, true) then
              reply_hits[ts] = true
            end
          end
        end
      end
      if searches ~= 1 or not saw_query then
        fail('the newest threads did not come from one thread search')
      end
      for ts, hit in pairs(reply_hits) do
        if not hit then
          fail('a searched thread was not looked up: ' .. ts)
        end
      end
      require('nvim-slack.ui.thread_picker').dismiss()
      local again = call_set()
      press_t(state.messages_win)
      if not vim.wait(2000, function()
        local current = pickers_mod.last
        local results = current and current.opts and current.opts.finder and current.opts.finder.results
        return current
          and current.opts.prompt_title == 'Threads'
          and state.thread_scanning == false
          and results
          and #results == 3
      end, 20) then
        fail('a second T did not keep the searched threads')
      end
      for _, body in ipairs(new_calls(again)) do
        if body:find('search.messages', 1, true)
            or body:find('conversations.history', 1, true)
            or body:find('conversations.replies', 1, true) then
          fail('a second T fetched threads that were already searched')
        end
      end
      require('nvim-slack.ui.thread_picker').dismiss()
      vim.env.NVIM_SLACK_RECENT_SEARCH = nil
      threads_mod.reset()
    end)()

    require('nvim-slack.ui.thread_picker').dismiss()
    threads_mod.reset()
    vim.env.NVIM_SLACK_THREAD_FIXTURE = nil
    state.channels = {
      { id = 'C_ALPHA', name = 'alpha' },
      { id = 'C_BETA', name = 'beta' },
    }
    state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
    state.view_mode = 'channel'
    state.thread_parent = nil
    state.thread_messages = {}
    state.thread_ts = nil
    state.loaded_channel_id = 'C_ALPHA'
    state.messages = {
      { type = 'message', user = 'U_ZED', text = 'search starts here', ts = '12.000' },
    }
    state.fresh_history['C_ALPHA'] = '12.000'
    state.follow_bottom = true
    ui.render_messages({ ignore_edits = true })
    ui.render_channels()
    vim.api.nvim_set_current_win(state.messages_win)
    line('threads_dialog=true')
  end)()

  local function press_search()
    vim.api.nvim_set_current_win(state.messages_win)
    local keys = vim.api.nvim_replace_termcodes('<Space>fw', true, false, true)
    vim.api.nvim_feedkeys(keys, 'x', false)
  end

  local before_id = state.current_channel and state.current_channel.id
  local before_mode = state.view_mode
  local before_text = table.concat(chat_lines(), '\n')
  if not before_id or before_id == 'C_SEARCH' or before_id == 'C_THREAD' then
    fail('message search started on a result chat: ' .. tostring(before_id))
  end

  local seen = call_set()
  press_search()
  local pickers = require('telescope.pickers')
  local picker = pickers.last
  if not picker or type(picker.opts.on_input_filter_cb) ~= 'function' then
    fail('space f w did not open the telescope picker')
  end
  if not picker.opts.sorter or picker.opts.sorter.name ~= 'empty' then
    fail('message search filters slack hits with a fuzzy sorter')
  end
  if picker.opts.previewer ~= false then
    fail('message search added its own preview')
  end
  local actions = require('telescope.actions')
  if type(actions.selected) ~= 'function' then
    fail('enter on a message search hit is not telescope select')
  end

  local function body_has(bodies, method, fragment)
    for _, body in ipairs(bodies) do
      if body:find(method, 1, true) and (not fragment or body:find(fragment, 1, true)) then
        return body
      end
    end
  end

  local empty = picker.opts.on_input_filter_cb('')
  if not empty or not empty.updated_finder or #empty.updated_finder.results ~= 0 then
    fail('an empty prompt listed messages')
  end
  if body_has(new_calls(seen), 'search.messages') then
    fail('an empty prompt searched slack')
  end

  local notices = {}
  local real_notify = vim.notify
  ;(function()
    state.channels = {
      { id = 'C_FALLBACK', name = 'fallback' },
    }
    notices = {}
    vim.notify = function(msg, level)
      notices[#notices + 1] = tostring(msg)
      return real_notify(msg, level)
    end
    local immediate = picker.opts.on_input_filter_cb('ledger')
    if not immediate or not immediate.updated_finder then
      vim.notify = real_notify
      fail('a missing scope did not keep the message finder')
    end
    local function listed_note()
      local results = picker.refreshed and picker.refreshed.results or {}
      for _, entry in ipairs(results) do
        local display = tostring(entry.display)
        if display:find('fallback ledger note', 1, true) and display:find('#fallback', 1, true) then
          return true
        end
      end
      return false
    end
    if not vim.wait(20000, listed_note, 20) then
      vim.notify = real_notify
      local got = {}
      local results = picker.refreshed and picker.refreshed.results or {}
      for _, entry in ipairs(results) do
        got[#got + 1] = tostring(entry.display)
      end
      fail('history search did not list the channel message: ' .. table.concat(got, ' | '))
    end
    vim.notify = real_notify
    for _, msg in ipairs(notices) do
      if msg:find('Search failed', 1, true) or msg:find('missing_scope', 1, true) then
        fail('a history search reported the missing scope: ' .. msg)
      end
    end
    if not body_has(new_calls(seen), 'search.messages', 'query=ledger') then
      fail('history search did not try slack search first')
    end
    if not body_has(new_calls(seen), 'conversations.history', 'C_FALLBACK') then
      fail('history search did not read the listed channel')
    end
    if (state.current_channel and state.current_channel.id) ~= before_id or state.view_mode ~= before_mode then
      fail('a history search changed the open chat')
    end
    if table.concat(chat_lines(), '\n') ~= before_text then
      fail('a history search changed the chat on screen')
    end
    for _, entry in ipairs(picker.refreshed.results or {}) do
      if tostring(entry.display):find('ledger joined', 1, true) then
        fail('a join message was listed')
      end
    end

    local before_filter = call_set()
    local none = picker.opts.on_input_filter_cb('zzzz-absent')
    local none_rows = none and none.updated_finder and none.updated_finder.results or nil
    if not none_rows or #none_rows ~= 0 then
      fail('a history search kept a non-matching row')
    end
    local again = picker.opts.on_input_filter_cb('ledger')
    local hit
    local rows = again and again.updated_finder and again.updated_finder.results or {}
    for _, entry in ipairs(rows) do
      if tostring(entry.display):find('fallback ledger note', 1, true) then
        hit = entry
      end
    end
    if not hit then
      fail('filtering back to the query dropped the history hit')
    end
    local extra = new_calls(before_filter)
    if body_has(extra, 'search.messages') or body_has(extra, 'conversations.history') then
      fail('a second prompt searched slack again')
    end

    local action_state = require('telescope.actions.state')
    action_state.set_selected_entry(hit)
    actions.selected(0)
    if not state.current_channel or state.current_channel.id ~= 'C_FALLBACK' or state.view_mode ~= 'channel' then
      fail('enter on a history hit did not open that chat: ' .. tostring(state.view_mode) .. ' ' .. tostring(state.current_channel and state.current_channel.id))
    end
    if not table.concat(chat_lines(), '\n'):find('fallback ledger note', 1, true) then
      fail('enter on a history hit did not show the message: ' .. table.concat(chat_lines(), ' | '))
    end
    state.channels = {
      { id = 'C_ALPHA', name = 'alpha' },
      { id = 'C_BETA', name = 'beta' },
    }
  end)()

  press_search()
  picker = pickers.last
  if not picker or type(picker.opts.on_input_filter_cb) ~= 'function' then
    fail('slack search did not open a new telescope picker')
  end

  local listed = picker.opts.on_input_filter_cb('notes deploy')
  local deploy_call = body_has(new_calls(seen), 'search.messages', 'query=notes%20deploy')
  if not deploy_call then
    fail('the prompt was not the slack search query')
  end
  local argv, stdin = deploy_call:match('ARGV\n(.-)\nSTDIN\n(.*)')
  if not argv or not stdin or argv:find(dummy, 1, true) or not stdin:find(dummy, 1, true) then
    fail('the search bearer was not kept on curl stdin')
  end
  if not listed or not listed.updated_finder then
    fail('the prompt did not list slack matches')
  end
  local chosen
  local shown = {}
  for _, entry in ipairs(listed.updated_finder.results) do
    local display = tostring(entry.display)
    shown[#shown + 1] = display
    if display:find('searchlab', 1, true) and display:find('ship the deploy notes tonight', 1, true) then
      chosen = entry
    end
  end
  if not chosen then
    fail('the other chat was not listed with its message: ' .. table.concat(shown, ' | '))
  end

  local action_state = require('telescope.actions.state')
  action_state.set_selected_entry(chosen)
  actions.selected(0)
  if not state.current_channel or state.current_channel.id ~= 'C_SEARCH' or state.view_mode ~= 'channel' then
    fail('enter did not open the matching chat: ' .. tostring(state.view_mode) .. ' ' .. tostring(state.current_channel and state.current_channel.id))
  end
  local function visible_line(fragment)
    local found
    for i, text in ipairs(chat_lines()) do
      if text:find(fragment, 1, true) then
        found = i
      end
    end
    if not found then
      return nil
    end
    local span = vim.api.nvim_win_call(state.messages_win, function()
      return { vim.fn.line('w0'), vim.fn.line('w$') }
    end)
    local top = span and span[1]
    local bot = span and span[2]
    if not top or not bot or found < top or found > bot then
      return nil, top, bot
    end
    return found, top, bot
  end
  local shown_row, top, bot = visible_line('ship the deploy notes tonight')
  if not shown_row then
    fail('the matching message is not on screen: ' .. table.concat(chat_lines(), ' | ') .. ' window ' .. tostring(top) .. '-' .. tostring(bot))
  end
  if table.concat(chat_lines(), '\n') == before_text then
    fail('enter left the previous chat on screen')
  end
  local opened_chat = table.concat(chat_lines(), '\n')
  if not opened_chat:find('newer deploy note', 1, true) or not opened_chat:find('older search context', 1, true) then
    fail('opening the hit hid the rest of the chat: ' .. opened_chat)
  end
  local history = body_has(new_calls(seen), 'conversations.history', 'C_SEARCH')
  if not history then
    fail('opening the hit did not load the chat')
  end
  if history:find('latest=1800000001.000100', 1, true) then
    fail('opening the hit stopped the history at that message')
  end

  press_search()
  picker = pickers.last
  if not picker or type(picker.opts.on_input_filter_cb) ~= 'function' then
    fail('the second search did not open telescope')
  end
  local thread_list = picker.opts.on_input_filter_cb('reply billing')
  if not body_has(new_calls(seen), 'search.messages', 'query=reply%20billing') then
    fail('the thread prompt was not the slack search query')
  end
  local reply_entry
  local reply_shown = {}
  local reply_rows = thread_list and thread_list.updated_finder and thread_list.updated_finder.results or {}
  for _, entry in ipairs(reply_rows) do
    local display = tostring(entry.display)
    reply_shown[#reply_shown + 1] = display
    if display:find('billing', 1, true) and display:find('the billing reply you wanted', 1, true) then
      reply_entry = entry
    end
  end
  if not reply_entry then
    fail('the thread reply was not listed: ' .. table.concat(reply_shown, ' | '))
  end
  action_state.set_selected_entry(reply_entry)
  actions.selected(0)
  if state.view_mode ~= 'thread' or not state.current_channel or state.current_channel.id ~= 'C_THREAD' then
    fail('enter on a reply did not open that thread: ' .. tostring(state.view_mode) .. ' ' .. tostring(state.current_channel and state.current_channel.id))
  end
  local parent_ts = state.thread_parent and (state.thread_parent.thread_ts or state.thread_parent.ts)
  if parent_ts ~= '1800000010.000100' then
    fail('the reply opened the wrong thread: ' .. tostring(parent_ts))
  end
  local reply_row, reply_top, reply_bot = visible_line('the billing reply you wanted')
  if not reply_row then
    fail('the thread reply is not on screen: ' .. table.concat(chat_lines(), ' | ') .. ' window ' .. tostring(reply_top) .. '-' .. tostring(reply_bot))
  end
  if table.concat(chat_lines(), '\n'):find('ship the deploy notes tonight', 1, true) then
    fail('the previous chat stayed on screen')
  end
  local bar = vim.api.nvim_get_option_value('winbar', { win = state.messages_win })
  if not bar:find('billing thread started', 1, true) or bar:find('the billing reply you wanted', 1, true) then
    fail('the thread title used the reply: ' .. bar)
  end
  local thread_text = table.concat(chat_lines(), '\n')
  if not thread_text:find('billing thread started', 1, true) or not thread_text:find('later billing note', 1, true) then
    fail('opening the reply hid the rest of the thread: ' .. thread_text)
  end
  local saw_page = false
  local narrowed = false
  for _, body in ipairs(new_calls(seen)) do
    if body:find('conversations.replies', 1, true) and body:find('C_THREAD', 1, true) then
      if body:find('oldest=1800000011.000200', 1, true) and body:find('latest=1800000011.000200', 1, true) then
        narrowed = true
      end
      if body:find('cursor=billing-tail', 1, true) then
        saw_page = true
      end
    end
  end
  if narrowed or not saw_page then
    fail('opening the reply did not load the messages after it')
  end

  local back_seen = call_set()
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_feedkeys('n', 'x', false)
  if state.view_mode ~= 'channel' or not state.current_channel or state.current_channel.id ~= 'C_THREAD' then
    fail('n did not return to the reply channel: ' .. tostring(state.view_mode) .. ' ' .. tostring(state.current_channel and state.current_channel.id))
  end
  local back_text = table.concat(chat_lines(), '\n')
  if back_text:find('ship the deploy notes tonight', 1, true) or back_text:find('older search context', 1, true) then
    fail('n left the previous chat on screen: ' .. table.concat(chat_lines(), ' | '))
  end
  local root_row, root_top, root_bot = visible_line('billing channel root')
  if not root_row then
    fail('n did not show the reply channel: ' .. table.concat(chat_lines(), ' | ') .. ' window ' .. tostring(root_top) .. '-' .. tostring(root_bot))
  end
  if not body_has(new_calls(back_seen), 'conversations.history', 'C_THREAD') then
    fail('n did not load the reply channel')
  end

  ;(function()
    local beta = 'xoxp-dummy-workspace-beta'
    local broken = 'xoxp-dummy-workspace-broken'
    local config = require('nvim-slack.config')
    local api = require('nvim-slack.api')
    local saved_env = vim.env.SLACK_APP_TOKEN
    vim.env.SLACK_APP_TOKEN = nil
    vim.env.NVIM_SLACK_TOKEN_FILE = nil

    local one_path = scratch .. '/one-workspace-token'
    vim.fn.writefile({ dummy }, one_path)
    config.setup({ token_file = one_path })
    local one = config.get_workspaces()
    if config.get_token() ~= dummy or #one ~= 1 or one[1].token ~= dummy or one[1].label ~= nil then
      fail('a single token line did not stay one workspace')
    end
    local one_ok = false
    local one_err
    api.connect(config.get_token(), function(ok, err)
      one_ok = ok
      one_err = err
    end)
    if not one_ok or api.get_token() ~= dummy then
      fail('a single token did not connect: ' .. tostring(one_err))
    end

    local multi_path = scratch .. '/workspaces-token'
    vim.fn.writefile({
      '# comment',
      dummy,
      '',
      beta .. ' Beta Lab',
      broken,
    }, multi_path)
    config.setup({ token = dummy, token_file = multi_path })
    local forced = config.get_workspaces()
    if #forced ~= 1 or forced[1].token ~= dummy then
      fail('setup token did not stay a single workspace')
    end
    vim.env.SLACK_APP_TOKEN = dummy
    config.setup({ token_file = multi_path })
    local from_env = config.get_workspaces()
    if #from_env ~= 1 or from_env[1].token ~= dummy then
      fail('SLACK_APP_TOKEN did not stay a single workspace')
    end
    vim.env.SLACK_APP_TOKEN = nil
    config.setup({ token_file = multi_path })
    local configured = config.get_workspaces()
    if config.get_token() ~= dummy or #configured ~= 3 or configured[1].token ~= dummy then
      fail('the token file did not keep the first workspace at startup')
    end
    if configured[2].token ~= beta or configured[2].label ~= 'Beta Lab' or configured[3].token ~= broken then
      fail('the token file did not keep one workspace per line')
    end

    local function row_names(results)
      local names = {}
      for _, entry in ipairs(results or {}) do
        names[#names + 1] = tostring(entry.display)
      end
      return names
    end

    local function press_w(win)
      vim.api.nvim_set_current_win(win)
      vim.cmd('stopinsert')
      pickers.last = nil
      vim.api.nvim_feedkeys('W', 'x', false)
      if not vim.wait(2000, function()
        local current = pickers.last
        return current and current.opts and current.opts.prompt_title == 'Workspaces'
      end, 20) then
        fail('W did not open the workspace dialog')
      end
      return pickers.last
    end

    state.messages = {
      { type = 'message', user = 'U_ZED', text = 'alpha workspace chat', ts = '12.500' },
    }
    state.current_channel = { id = 'C_ALPHA', name = 'alpha-room' }
    state.channels = {
      { id = 'C_ALPHA', name = 'alpha-room' },
    }
    state.loaded_channel_id = 'C_ALPHA'
    state.fresh_history = { C_ALPHA = '12.500' }
    state.view_mode = 'channel'
    state.thread_parent = nil
    state.thread_messages = {}
    state.thread_ts = nil
    state.thread_origin = nil
    state.follow_bottom = true
    ui.render_messages({ ignore_edits = true })
    ui.render_channels()
    local stayed = table.concat(chat_lines(), '\n')
    local side_before = channel_text()
    if not stayed:find('alpha workspace chat', 1, true) then
      fail('workspace fixture did not render the open chat: ' .. stayed)
    end
    if not side_before:find('alpha-room', 1, true) then
      fail('workspace fixture did not render the channel: ' .. side_before)
    end

    local token_now = api.get_token()
    local picker = press_w(state.messages_win)
    if table.concat(chat_lines(), '\n') ~= stayed then
      fail('W replaced the open chat: ' .. table.concat(chat_lines(), '\n'))
    end
    if channel_text() ~= side_before then
      fail('W replaced the channel list')
    end
    if api.get_token() ~= token_now then
      fail('opening the workspace dialog switched the token')
    end
    if picker.opts.previewer ~= false then
      fail('the workspace dialog added a preview')
    end
    if not picker.opts.sorter or picker.opts.sorter.name ~= 'empty' then
      fail('the workspace dialog uses a fuzzy sorter')
    end
    if type(picker.opts.on_input_filter_cb) ~= 'function' then
      fail('the workspace dialog has no prompt filter')
    end
    if type(actions.selected) ~= 'function' then
      fail('enter on a workspace is not telescope select')
    end
    require('nvim-slack.ui.workspace_picker').dismiss()
    if channel_text() ~= side_before or table.concat(chat_lines(), '\n') ~= stayed or api.get_token() ~= token_now then
      fail('closing the workspace dialog without a choice switched workspaces')
    end

    picker = press_w(state.channels_win)
    if table.concat(chat_lines(), '\n') ~= stayed or channel_text() ~= side_before then
      fail('W on the channel list replaced the open chat')
    end
    local names = row_names(picker.opts.finder and picker.opts.finder.results)
    local joined = table.concat(names, '\n')
    if not vim.tbl_contains(names, 'Team') or not vim.tbl_contains(names, 'Beta Lab') then
      fail('the workspace dialog did not list the configured workspaces: ' .. joined)
    end
    if not vim.tbl_contains(names, 'Workspace') then
      fail('an unlabeled workspace with no team did not get a name: ' .. joined)
    end
    if joined:find('Gamma', 1, true) or joined:find('xoxp-', 1, true) then
      fail('the workspace dialog showed a token or an unconfigured workspace: ' .. joined)
    end
    local kept = picker.opts.on_input_filter_cb('beta')
    local kept_names = row_names(kept and kept.updated_finder and kept.updated_finder.results)
    if #kept_names ~= 1 or kept_names[1] ~= 'Beta Lab' then
      fail('the prompt did not keep the matching workspace: ' .. table.concat(kept_names, ' | '))
    end
    local dropped = picker.opts.on_input_filter_cb('zzzz-absent')
    if #(dropped and dropped.updated_finder and dropped.updated_finder.results or {}) ~= 0 then
      fail('the prompt kept a workspace that does not match')
    end
    local restored_filter = picker.opts.on_input_filter_cb('')
    local restored_names = row_names(restored_filter and restored_filter.updated_finder and restored_filter.updated_finder.results)
    if #restored_names ~= #names then
      fail('clearing the prompt did not restore the workspaces')
    end

    local beta_entry
    for _, entry in ipairs(kept and kept.updated_finder and kept.updated_finder.results or {}) do
      if entry.display == 'Beta Lab' then
        beta_entry = entry
      end
    end
    if not beta_entry or not beta_entry.value or beta_entry.value.token ~= beta then
      fail('enter could not select the matching workspace')
    end
    local seen = call_set()
    action_state.set_selected_entry(beta_entry)
    actions.selected(0)
    local side = channel_text()
    local chat = table.concat(chat_lines(), '\n')
    if not side:find('beta-room', 1, true) or side:find('alpha-room', 1, true) then
      fail('the channel list did not switch workspace: ' .. side)
    end
    local header = vim.api.nvim_buf_get_lines(state.channels_buf, 0, 1, false)[1] or ''
    if not header:find('CHANNELS', 1, true) or not header:find('Beta Lab', 1, true) or header:find('xoxp-', 1, true) then
      fail('the workspace name is not on the channel list: ' .. header)
    end
    if not chat:find('beta workspace chat', 1, true) or chat:find('alpha workspace chat', 1, true) or chat:find('billing channel root', 1, true) then
      fail('the previous workspace chat stayed on screen: ' .. chat)
    end
    if not chat:find('Nia West', 1, true) or chat:find('U_NIA', 1, true) or chat:find('U_BETA', 1, true) or chat:find('Zed', 1, true) or chat:find('Mina', 1, true) then
      fail('the new chat header did not show this workspace member: ' .. chat)
    end
    if not side:find('Nia West', 1, true) or side:find('@%.%.%.', 1, false) or side:find('U_NIA', 1, true) or side:find('Zed', 1, true) or side:find('Mina', 1, true) or side:find('Omar', 1, true) then
      fail('the DM row did not show this workspace member: ' .. side)
    end
    if state.view_mode ~= 'channel' or not state.current_channel or state.current_channel.id ~= 'C_BETAWS' then
      fail('enter did not open the chosen workspace channel')
    end
    if api.get_token() ~= beta then
      fail('enter did not authenticate as the chosen workspace')
    end
    local carried = false
    for _, body in ipairs(new_calls(seen)) do
      local argv = body:match('ARGV\n(.-)\nSTDIN') or ''
      local stdin = body:match('\nSTDIN\n(.-)\nB64\n') or ''
      if argv:find(beta, 1, true) then
        fail('the switched bearer was on the curl command line')
      end
      if body:find('conversations.history', 1, true) and body:find('C_BETAWS', 1, true) then
        if not stdin:find(beta, 1, true) then
          fail('the next request did not use the chosen token')
        end
        carried = true
      end
    end
    if not carried then
      fail('switching workspaces did not load the new channel')
    end

    local beta_side = channel_text()
    local beta_chat = table.concat(chat_lines(), '\n')
    picker = press_w(state.messages_win)
    if api.get_token() ~= beta or channel_text() ~= beta_side or table.concat(chat_lines(), '\n') ~= beta_chat then
      fail('opening the workspace dialog again switched workspaces')
    end
    local broken_entry
    for _, entry in ipairs(picker.opts.finder and picker.opts.finder.results or {}) do
      if entry.display == 'Workspace' and type(entry.value) == 'table' and entry.value.token == broken then
        broken_entry = entry
      end
    end
    if not broken_entry then
      fail('the workspace that cannot authenticate was not listed')
    end
    action_state.set_selected_entry(broken_entry)
    actions.selected(0)
    if channel_text() ~= beta_side or table.concat(chat_lines(), '\n') ~= beta_chat then
      fail('a failed switch replaced the current workspace')
    end
    if api.get_token() ~= beta or not state.current_channel or state.current_channel.id ~= 'C_BETAWS' then
      fail('a failed switch left the chosen workspace')
    end

    vim.env.NVIM_SLACK_TOKEN_FILE = nil
    vim.env.SLACK_APP_TOKEN = saved_env or dummy
    config.setup({})
    local restored_ok = false
    api.connect(dummy, function(ok)
      restored_ok = ok
    end)
    if not restored_ok or api.get_token() ~= dummy then
      fail('the dummy workspace was not restored')
    end
    local users = require('nvim-slack.api.users')
    users.clear_cache()
    users.populate_cache(function() end)
    state.channels = { { id = 'C_ALPHA', name = 'alpha' } }
    state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
    state.view_mode = 'channel'
    state.thread_parent = nil
    state.thread_messages = {}
    state.thread_ts = nil
    state.thread_origin = nil
    state.messages = { { type = 'message', user = 'U_ZED', text = 'hello', ts = '10.000' } }
    state.loaded_channel_id = 'C_ALPHA'
    state.fresh_history = { C_ALPHA = '10.000' }
    state.follow_bottom = true
    ui.render_channels()
    ui.render_messages({ ignore_edits = true })
    line('workspaces=true')
  end)()

  local removed = call_set()
  vim.opt.runtimepath:remove(telescope_root)
  for _, name in ipairs({
    'telescope',
    'telescope.pickers',
    'telescope.finders',
    'telescope.sorters',
    'telescope.actions',
    'telescope.actions.state',
    'telescope.previewers',
  }) do
    package.loaded[name] = nil
  end
  notices = {}
  vim.notify = function(msg, level)
    notices[#notices + 1] = tostring(msg)
    return real_notify(msg, level)
  end
  local missing_ok, missing_err = pcall(press_search)
  vim.notify = real_notify
  if not missing_ok then
    fail('message search without telescope raised an error: ' .. tostring(missing_err))
  end
  local said = false
  for _, msg in ipairs(notices) do
    if msg:find('Telescope', 1, true) and msg:find('required', 1, true) then
      said = true
    end
  end
  if not said then
    fail('message search without telescope did not say it is required: ' .. table.concat(notices, ' | '))
  end
  if body_has(new_calls(removed), 'search.messages') then
    fail('message search without telescope still searched slack')
  end

  line('message_search=true')
end)()

;(function()
  local png_b64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
  local png = vim.base64.decode(png_b64)
  if type(png) ~= 'string' or #png < 8 or png:sub(1, 4) ~= '\137PNG' then
    fail('the spec image did not decode')
  end

  local clip_script = table.concat({
    '#!/usr/bin/python3',
    'import os, sys, base64',
    'mode = os.environ.get("NVIM_SLACK_CLIPBOARD", "")',
    'png = base64.b64decode("' .. png_b64 .. '")',
    'args = sys.argv[1:]',
    'joined = " ".join(args)',
    'if mode == "text":',
    '    if "--list-types" in args:',
    '        sys.stdout.write("text/plain\\n")',
    '        raise SystemExit(0)',
    '    if "image/" in joined:',
    '        raise SystemExit(1)',
    '    sys.stdout.write(os.environ.get("NVIM_SLACK_CLIP_TEXT", "pasted words"))',
    '    raise SystemExit(0)',
    'if mode != "image":',
    '    raise SystemExit(1)',
    'if "--list-types" in args:',
    '    sys.stdout.write("image/png\\n")',
    '    raise SystemExit(0)',
    'if "-t" in args and "image/png" in joined:',
    '    sys.stdout.buffer.write(png)',
    '    raise SystemExit(0)',
    'raise SystemExit(1)',
    '',
  }, '\n')
  local clip_path = stub_dir .. '/wl-paste'
  vim.fn.writefile(vim.split(clip_script, '\n', { plain = true }), clip_path)
  vim.fn.setfperm(clip_path, 'rwxr-xr-x')
  local saved_wayland = vim.env.WAYLAND_DISPLAY
  vim.env.WAYLAND_DISPLAY = 'spec'

  local function draft()
    return table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
  end

  local function composer_keys(keys)
    vim.api.nvim_set_current_win(state.input_win)
    vim.cmd('stopinsert')
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
  end

  -- Declared here so send_keys closes over this local. A later `local seen`
  -- would be a different variable, and the wait would read a nil global.
  local seen

  local function send_keys()
    composer_keys('<CR>')
    local ok = vim.wait(4000, function()
      return draft() == '' and #new_calls(seen) > 0
    end, 20)
    if not ok then
      fail('the send did not finish')
    end
  end

  local function mapped_cv(buf, mode)
    for _, item in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
      if item.lhs == '<C-V>' or item.lhs == '<C-v>' then
        return true
      end
    end
    return false
  end

  if not mapped_cv(state.input_buf, 'i') then
    fail('the composer has no insert-mode ctrl-v paste')
  end
  if mapped_cv(state.input_buf, 'n') then
    fail('the composer pastes images in normal mode')
  end
  if mapped_cv(state.messages_buf, 'i') or mapped_cv(state.channels_buf, 'i') then
    fail('ctrl-v paste is set outside the composer')
  end
  local other = vim.api.nvim_create_buf(false, true)
  local foreign = mapped_cv(other, 'i')
  vim.api.nvim_buf_delete(other, { force = true })
  if foreign then
    fail('a non-slack buffer has an insert-mode ctrl-v paste')
  end

  local function split_call(body)
    local at = body:find('\nSTDIN\n', 1, true)
    if not at then
      return '', ''
    end
    local argv = body:sub(1, at - 1):gsub('^ARGV\n', '')
    local rest = body:sub(at + 7)
    local b64at = rest:find('\nB64\n', 1, true)
    local stdin = b64at and rest:sub(1, b64at - 1) or rest
    return argv, stdin
  end

  local function b64_payload(body)
    local at = body:find('\nB64\n', 1, true)
    if not at then
      return ''
    end
    local raw = body:sub(at + 5):match('^([A-Za-z0-9+/=]+)') or ''
    local decoded = vim.base64.decode(raw)
    if type(decoded) ~= 'string' then
      return ''
    end
    return decoded
  end

  local function url_decode(value)
    return (value:gsub('+', ' '):gsub('%%(%x%x)', function(hex)
      return string.char(tonumber(hex, 16))
    end))
  end

  local function form_value(body, name)
    local argv = split_call(body)
    local data
    local lines = vim.split(argv, '\n', { plain = true })
    for i, arg in ipairs(lines) do
      if arg == '-d' and lines[i + 1] then
        data = lines[i + 1]
        break
      end
    end
    if not data then
      return ''
    end
    for pair in data:gmatch('[^&]+') do
      local key, value = pair:match('^([^=]+)=(.*)$')
      if key == name and value then
        return url_decode(value)
      end
    end
    return ''
  end

  local function select_calls(bodies, fragment)
    local found = {}
    for _, body in ipairs(bodies) do
      if body:find(fragment, 1, true) then
        found[#found + 1] = body
      end
    end
    return found
  end

  local function bearer_on_stdin(body, label)
    local argv, stdin = split_call(body)
    if argv:find(dummy, 1, true) or not stdin:find(dummy, 1, true) then
      fail(label .. ' bearer was not kept on curl stdin')
    end
  end

  local function no_upload(bodies, label)
    local blob = table.concat(bodies, '\n')
    if blob:find('files.getUploadURLExternal', 1, true)
        or blob:find('files.completeUploadExternal', 1, true)
        or blob:find('files.slack.com/upload', 1, true) then
      fail(label)
    end
  end

  state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_ts = nil
  state.thread_origin = nil
  vim.api.nvim_set_current_win(state.input_win)
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'stay' })
  vim.env.NVIM_SLACK_CLIPBOARD = 'empty'
  seen = call_set()
  composer_keys('i<C-v><Esc>')
  if draft() ~= 'stay' then
    fail('an empty clipboard changed the draft: ' .. draft())
  end
  no_upload(new_calls(seen), 'an empty clipboard uploaded')

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  vim.env.NVIM_SLACK_CLIPBOARD = 'text'
  vim.env.NVIM_SLACK_CLIP_TEXT = 'pasted words'
  seen = call_set()
  composer_keys('i<C-v><Esc>')
  if draft() ~= 'pasted words' then
    fail('clipboard text was not pasted: ' .. draft())
  end
  no_upload(new_calls(seen), 'clipboard text uploaded')

  vim.env.NVIM_SLACK_CLIPBOARD = 'image'
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'hello world' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 6 })
  composer_keys('i<C-v><C-v><Esc>')
  local pasted = draft()
  if pasted ~= 'hello [Image #1][Image #2]world' then
    fail('image pastes did not land at the cursor: ' .. pasted)
  end
  if pasted:find('/', 1, true) then
    fail('the draft shows a file path: ' .. pasted)
  end

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'ship the notes [Image #1][Image #2]' })
  seen = call_set()
  send_keys()
  if draft() ~= '' then
    fail('a sent draft stayed in the composer: ' .. draft())
  end
  local sent = new_calls(seen)
  local uploads = select_calls(sent, 'files.getUploadURLExternal')
  local posts = select_calls(sent, 'files.slack.com/upload')
  local completes = select_calls(sent, 'files.completeUploadExternal')
  local posted_text = select_calls(sent, 'chat.postMessage')
  if #uploads ~= 2 or #posts ~= 2 or #completes ~= 1 then
    fail('sending did not upload both images: ' .. #uploads .. ' ' .. #posts .. ' ' .. #completes)
  end
  if #posted_text ~= 0 then
    fail('the text was posted again without the files')
  end
  local upload_log = require('nvim-slack.ui.files').progress_log()
  if not upload_log:find('image-1.png', 1, true) or not upload_log:find('image-2.png', 1, true) then
    fail('upload progress did not name both images: ' .. upload_log)
  end
  if not upload_log:find('[', 1, true) or not upload_log:find('%', 1, true) or not upload_log:find('0 B /', 1, true) then
    fail('upload progress is not the download bar: ' .. upload_log)
  end
  local names = {}
  for _, body in ipairs(uploads) do
    bearer_on_stdin(body, 'getUploadURLExternal')
    names[form_value(body, 'filename')] = form_value(body, 'length')
  end
  if names['image-1.png'] ~= tostring(#png) or names['image-2.png'] ~= tostring(#png) then
    fail('upload filenames or lengths were wrong')
  end
  for _, body in ipairs(posts) do
    local argv, stdin = split_call(body)
    if argv:find(dummy, 1, true) or b64_payload(body) ~= png then
      fail('the image bytes were not posted')
    end
    if argv:find('files.slack.com/upload', 1, true) or not stdin:find('url = "https://files.slack.com/upload/', 1, true) then
      fail('the upload url was a process argument')
    end
  end
  local complete = completes[1]
  bearer_on_stdin(complete, 'completeUploadExternal')
  if form_value(complete, 'initial_comment') ~= 'ship the notes' then
    fail('the typed text was not sent with the files: ' .. form_value(complete, 'initial_comment'))
  end
  if form_value(complete, 'initial_comment'):find('[Image #', 1, true) then
    fail('the image token was sent as the message text')
  end
  if form_value(complete, 'channel_id') ~= 'C_ALPHA' or form_value(complete, 'thread_ts') ~= '' then
    fail('the files were not completed into the open channel')
  end
  local files = vim.json.decode(form_value(complete, 'files'))
  if type(files) ~= 'table' or #files ~= 2 then
    fail('both images were not completed')
  end
  local titles = {}
  for _, file in ipairs(files) do
    titles[file.title] = file.id
  end
  if titles['image-1.png'] ~= 'F_image_1_png' or titles['image-2.png'] ~= 'F_image_2_png' then
    fail('completed files did not match the uploads')
  end

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><Esc>')
  if draft() ~= '[Image #1]' then
    fail('the next draft did not start again at image 1: ' .. draft())
  end
  seen = call_set()
  send_keys()
  if draft() ~= '' then
    fail('an image-only draft stayed in the composer: ' .. draft())
  end
  sent = new_calls(seen)
  uploads = select_calls(sent, 'files.getUploadURLExternal')
  completes = select_calls(sent, 'files.completeUploadExternal')
  if #uploads ~= 1 or #completes ~= 1 or #select_calls(sent, 'chat.postMessage') ~= 0 then
    fail('an image-only draft did not upload by itself')
  end
  if form_value(uploads[1], 'filename') ~= 'image-1.png' then
    fail('an image-only draft reused an old number')
  end
  if form_value(completes[1], 'initial_comment') ~= '' then
    fail('an image-only draft sent message text')
  end

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><C-v><Esc>')
  if draft() ~= '[Image #1][Image #2]' then
    fail('two images were not numbered: ' .. draft())
  end
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'keep [Image #1]' })
  seen = call_set()
  send_keys()
  sent = new_calls(seen)
  uploads = select_calls(sent, 'files.getUploadURLExternal')
  if #uploads ~= 1 or form_value(uploads[1], 'filename') ~= 'image-1.png' then
    fail('a deleted image token was still uploaded')
  end
  if #select_calls(sent, 'files.slack.com/upload') ~= 1 then
    fail('a deleted image was still posted')
  end
  if draft() ~= '' then
    fail('dropping one image did not send the other')
  end

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><Esc>')
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'hello [Image #1]', 'world' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  seen = call_set()
  send_keys()
  sent = new_calls(seen)
  completes = select_calls(sent, 'files.completeUploadExternal')
  if #completes ~= 1 or #select_calls(sent, 'files.getUploadURLExternal') ~= 1 then
    fail('a multi-line draft did not upload the image')
  end
  if form_value(completes[1], 'initial_comment') ~= 'hello\nworld' then
    fail('a line break around an image was removed: ' .. form_value(completes[1], 'initial_comment'))
  end
  if #select_calls(sent, 'chat.postMessage') ~= 0 then
    fail('a multi-line draft also posted the text alone')
  end
  if draft() ~= '' then
    fail('a sent multi-line draft stayed in the composer')
  end

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><C-v><Esc>')
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'see [Image #1] a [Image #2] shot' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  seen = call_set()
  send_keys()
  sent = new_calls(seen)
  completes = select_calls(sent, 'files.completeUploadExternal')
  if #completes ~= 1 or #select_calls(sent, 'files.getUploadURLExternal') ~= 2 then
    fail('two images around a short word did not upload')
  end
  if form_value(completes[1], 'initial_comment') ~= 'see a shot' then
    fail('a short word between images was lost: ' .. form_value(completes[1], 'initial_comment'))
  end
  if #select_calls(sent, 'chat.postMessage') ~= 0 then
    fail('a short word between images was posted again without the files')
  end
  if draft() ~= '' then
    fail('a sent short-word draft stayed in the composer')
  end

  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><C-v><Esc>')
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'a [Image #1] b [Image #2] c' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  seen = call_set()
  send_keys()
  sent = new_calls(seen)
  completes = select_calls(sent, 'files.completeUploadExternal')
  if #completes ~= 1 or #select_calls(sent, 'files.getUploadURLExternal') ~= 2 then
    fail('single letters around images did not upload')
  end
  if form_value(completes[1], 'initial_comment') ~= 'a b c' then
    fail('single letters between images were lost: ' .. form_value(completes[1], 'initial_comment'))
  end
  if draft() ~= '' then
    fail('a sent single-letter draft stayed in the composer')
  end

  state.view_mode = 'thread'
  state.thread_parent = { ts = '4.000', thread_ts = '4.000', user = 'U_ZED', text = 'parent' }
  state.thread_ts = nil
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><Esc>')
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'in thread [Image #1]' })
  seen = call_set()
  send_keys()
  sent = new_calls(seen)
  completes = select_calls(sent, 'files.completeUploadExternal')
  if #completes ~= 1 then
    fail('a thread draft did not upload')
  end
  if form_value(completes[1], 'thread_ts') ~= '4.000' or form_value(completes[1], 'channel_id') ~= 'C_ALPHA' then
    fail('a thread draft was not completed into the thread: ' .. form_value(completes[1], 'thread_ts'))
  end
  if form_value(completes[1], 'initial_comment') ~= 'in thread' then
    fail('a thread draft dropped the typed text: ' .. form_value(completes[1], 'initial_comment'))
  end
  if #select_calls(sent, 'chat.postMessage') ~= 0 then
    fail('a thread draft also posted the text alone')
  end
  if draft() ~= '' then
    fail('a sent thread draft stayed in the composer')
  end

  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_ts = nil
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { '' })
  vim.api.nvim_win_set_cursor(state.input_win, { 1, 0 })
  composer_keys('i<C-v><Esc>')
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'keep reject-upload [Image #1]' })
  local kept = draft()
  local notices = {}
  local real_notify = vim.notify
  vim.notify = function(msg, level)
    notices[#notices + 1] = tostring(msg)
    return real_notify(msg, level)
  end
  seen = call_set()
  composer_keys('<CR>')
  local rejected = vim.wait(4000, function()
    return #notices > 0
  end, 20)
  vim.notify = real_notify
  if not rejected then
    fail('the rejected upload did not finish')
  end
  if draft() ~= kept then
    fail('a rejected upload changed the draft: ' .. draft())
  end
  local said = false
  for _, msg in ipairs(notices) do
    if msg:find('missing_scope', 1, true) then
      said = true
    end
  end
  if not said then
    fail('a rejected upload was not reported: ' .. table.concat(notices, ' | '))
  end
  sent = new_calls(seen)
  if #select_calls(sent, 'chat.postMessage') ~= 0 then
    fail('a rejected upload still posted the text')
  end
  if #select_calls(sent, 'files.completeUploadExternal') ~= 1 then
    fail('a rejected upload did not reach slack')
  end
  vim.api.nvim_win_set_cursor(state.input_win, { 1, #draft() })
  composer_keys('a<C-v><Esc>')
  if not draft():find('[Image #2]', 1, true) or not draft():find('[Image #1]', 1, true) then
    fail('a rejected upload reset the image numbers: ' .. draft())
  end
  if not draft():find('keep reject-upload', 1, true) then
    fail('numbering the next image dropped the draft: ' .. draft())
  end

  vim.env.NVIM_SLACK_CLIPBOARD = nil
  if saved_wayland == nil then
    vim.env.WAYLAND_DISPLAY = nil
  else
    vim.env.WAYLAND_DISPLAY = saved_wayland
  end
  if require('nvim-slack.utils').post_binary('http://files.slack.com/upload/v1/x', png) then
    fail('an http upload url was accepted')
  end
  if require('nvim-slack.utils').post_binary('https://files.slack.com/upload/v1/x\nbad', png) then
    fail('an upload url with a newline was accepted')
  end
  line('image_paste=true')
end)()

-- Sending from the composer scrolls a full chat to the new message.
;(function()
  local function botline()
    local bot
    vim.api.nvim_win_call(state.messages_win, function()
      bot = vim.fn.line('w$')
    end)
    return bot
  end

  state.current_channel = { id = 'C_SCROLL', name = 'scroll' }
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.thread_ts = nil
  state.thread_origin = nil
  state.follow_bottom = false
  ui.refresh_messages({ force = true })
  local last = vim.api.nvim_buf_line_count(state.messages_buf)
  vim.api.nvim_set_current_win(state.input_win)
  vim.api.nvim_win_set_cursor(state.messages_win, { 1, 0 })
  vim.api.nvim_win_call(state.messages_win, function()
    vim.fn.winrestview({ topline = 1, lnum = 1 })
  end)
  state.follow_bottom = false
  ui.render_messages({ ignore_edits = true })
  if botline() >= last then
    fail('the scroll fixture fit on one screen: ' .. botline() .. ' of ' .. last)
  end
  if vim.api.nvim_win_get_cursor(state.messages_win)[1] ~= 1 then
    fail('the chat did not stay at the top before send')
  end
  vim.api.nvim_buf_set_lines(state.input_buf, 0, -1, false, { 'sent from the composer' })
  vim.api.nvim_set_current_win(state.input_win)
  vim.cmd('stopinsert')
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'x', false)
  local sent_ok = vim.wait(4000, function()
    local pending = table.concat(vim.api.nvim_buf_get_lines(state.input_buf, 0, -1, false), '\n')
    return pending == ''
  end, 20)
  if not sent_ok then
    fail('sending did not finish')
  end
  local send_log = require('nvim-slack.ui.files').progress_log()
  if not send_log:find('sent from the composer', 1, true) or not send_log:find('%', 1, true) then
    fail('a text send has no progress: ' .. send_log)
  end
  last = vim.api.nvim_buf_line_count(state.messages_buf)
  local cursor = vim.api.nvim_win_get_cursor(state.messages_win)[1]
  local bot = botline()
  if cursor ~= last or bot < last then
    fail('sending did not scroll the chat to the end: cursor ' .. cursor .. ' bot ' .. bot .. ' last ' .. last)
  end
  if vim.api.nvim_get_current_win() ~= state.input_win then
    fail('sending left the composer')
  end
  local shown = table.concat(vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false), '\n')
  if not shown:find('scroll line 40', 1, true) then
    fail('the full chat was not reloaded after send')
  end
  line('send_scrolls=true')
end)()

;(function()
  local ui_cfg = require('nvim-slack.config').get().ui
  local saved_header = ui_cfg.header_indent
  local saved_body = ui_cfg.message_indent
  local reaction = require('nvim-slack.emoji').format_reaction('thumbsup', 2)
  state.current_channel = { id = 'C_ALPHA', name = 'alpha' }
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.messages = {
    {
      type = 'message',
      user = 'U_ZED',
      text = 'parent snippet here',
      ts = '1.000',
      reply_count = 3,
      files = { { id = 'F_NOTES', name = 'notes.txt' } },
      reactions = { { name = 'thumbsup', count = 2 } },
    },
  }
  state.thread_messages = {
    {
      type = 'message',
      user = 'U_ZED',
      text = 'parent snippet here',
      ts = '1.000',
    },
    { type = 'message', user = 'U_ZED', text = 'reply body', ts = '2.000' },
  }
  state.follow_bottom = false

  local function rows()
    return vim.api.nvim_buf_get_lines(state.messages_buf, 0, -1, false)
  end
  local function has_line(want)
    for _, row in ipairs(rows()) do
      if row == want then
        return true
      end
    end
    return false
  end
  local function paint_channel()
    ui.render_messages({ ignore_edits = true })
  end
  local function paint_thread()
    state.view_mode = 'thread'
    state.thread_parent = { ts = '1.000', user = 'U_ZED', text = 'parent snippet here' }
    ui.render_thread({ ignore_edits = true })
  end

  ui_cfg.header_indent = 0
  ui_cfg.message_indent = 2
  paint_channel()
  local header = rows()[1] or ''
  if header:sub(1, 1) ~= '[' then
    fail('the time does not start at the first column: ' .. header)
  end
  if not has_line('  parent snippet here') then
    fail('the message text is not indented two spaces')
  end
  if not has_line('  File: notes.txt') then
    fail('the file line is not indented two spaces')
  end
  if not has_line('  ' .. reaction .. ' ') then
    fail('the reaction line is not indented two spaces')
  end
  if not has_line('  💬 3 replies') then
    fail('the reply count is not indented two spaces')
  end
  paint_thread()
  header = rows()[1] or ''
  if not header:find('^● %[') then
    fail('the thread parent does not start with the bullet: ' .. header)
  end

  ui_cfg.header_indent = 3
  ui_cfg.message_indent = 5
  paint_channel()
  header = rows()[1] or ''
  if not header:find('^' .. string.rep(' ', 3) .. '%[') then
    fail('header_indent did not add three spaces before the time: ' .. header)
  end
  if not has_line(string.rep(' ', 5) .. 'parent snippet here') then
    fail('message_indent did not add five spaces before the text')
  end
  if not has_line(string.rep(' ', 5) .. 'File: notes.txt') then
    fail('message_indent did not add five spaces before the file')
  end
  if not has_line(string.rep(' ', 5) .. reaction .. ' ') then
    fail('message_indent did not add five spaces before the reaction')
  end
  if not has_line(string.rep(' ', 5) .. '💬 3 replies') then
    fail('message_indent did not add five spaces before the reply count')
  end
  paint_thread()
  header = rows()[1] or ''
  if not header:find('^● ' .. string.rep(' ', 3) .. '%[') then
    fail('a thread parent with header_indent does not start with the bullet: ' .. header)
  end

  ui_cfg.header_indent = 'wide'
  ui_cfg.message_indent = -4
  paint_channel()
  header = rows()[1] or ''
  if header:sub(1, 1) ~= '[' or not has_line('  parent snippet here') then
    fail('an invalid indent did not keep 0 spaces and 2 spaces: ' .. header)
  end

  ui_cfg.header_indent = saved_header
  ui_cfg.message_indent = saved_body
  state.view_mode = 'channel'
  state.thread_parent = nil
  line('message_indent=true')
end)()

for _, call in ipairs(vim.fn.readdir(call_dir)) do
  local body = table.concat(vim.fn.readfile(call_dir .. '/' .. call), '\n')
  if body:find(dummy, 1, true) and body:find('ARGV', 1, true) then
    local argv = body:match('ARGV\n(.-)\nSTDIN') or ''
    if argv:find(dummy, 1, true) then
      fail('curl argv contains the dummy bearer')
    end
  end
end

;(function()
  local utils = require('nvim-slack.utils')
  local api = require('nvim-slack.api')
  local host = 'https://' .. 'team' .. '.slack.com/'
  local parent_ts = '1700000000.000100'
  local reply_ts = '1700000005.000100'
  local channel_id = 'C_LINK'
  local parent = utils.message_permalink(host, channel_id, parent_ts, parent_ts)
  local reply = utils.message_permalink(host, channel_id, reply_ts, parent_ts)
  if parent ~= host:gsub('/$', '') .. '/archives/' .. channel_id .. '/p1700000000000100' then
    fail('a parent message link has a query')
  end
  if not reply or not reply:find('thread_ts=' .. parent_ts, 1, true) or not reply:find('cid=' .. channel_id, 1, true) then
    fail('a reply link does not open its thread')
  end
  local parsed = utils.slack_message_link(reply, 1)
  if not parsed or parsed.channel_id ~= channel_id or parsed.ts ~= reply_ts or parsed.thread_ts ~= parent_ts then
    fail('a copied reply link did not name that reply')
  end
  if utils.message_permalink('http://' .. 'team' .. '.slack.com/', channel_id, parent_ts) then
    fail('an http message link was accepted')
  end
  local authed = false
  api.connect(dummy, function(ok, err)
    authed = ok == true
    if not ok then
      fail('message link auth failed: ' .. tostring(err))
    end
  end)
  if not authed or api.get_user_info().workspace_url ~= host then
    fail('auth.test did not keep the workspace url')
  end
  state.current_channel = { id = channel_id, name = 'link' }
  state.view_mode = 'channel'
  state.thread_parent = nil
  state.messages = {
    {
      type = 'message',
      user = 'U_ZED',
      text = 'share this reply',
      ts = reply_ts,
      thread_ts = parent_ts,
    },
  }
  ui.render_messages({ ignore_edits = true })
  vim.api.nvim_set_current_win(state.messages_win)
  vim.api.nvim_win_set_cursor(state.messages_win, { 1, 0 })
  local mapped = false
  for _, item in ipairs(vim.api.nvim_buf_get_keymap(state.messages_buf, 'n')) do
    if item.lhs == '<Space>pm' or item.lhs == ' pm' then
      mapped = item.desc == 'Copy the message link'
    end
  end
  if not mapped then
    fail('space p m is not mapped on the chat')
  end
  for _, item in ipairs(vim.api.nvim_buf_get_keymap(state.channels_buf, 'n')) do
    if item.lhs == '<Space>pm' or item.lhs == ' pm' then
      fail('space p m is mapped on the channel list')
    end
  end
  vim.fn.setreg('"', 'not-a-link')
  state.view_mode = 'threads'
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Space>pm', true, false, true), 'x', false)
  if vim.fn.getreg('"') ~= 'not-a-link' then
    fail('the thread list copied a message link')
  end
  state.view_mode = 'channel'
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Space>pm', true, false, true), 'x', false)
  if vim.fn.getreg('"') ~= reply then
    fail('space p m did not copy the message link')
  end
  line('message_link=true')
end)()

;(function()
  local suffix = '.slack.com'
  local allowed = {
    ['files' .. suffix] = true,
    ['api' .. suffix] = true,
  }
  local host_pat = '[%w%-]+' .. '%.slack%.com'
  local function disallowed(text)
    local from = 1
    while from <= #text do
      local start_at, end_at = text:find(host_pat, from)
      if not start_at then
        return false
      end
      if not allowed[text:sub(start_at, end_at)] then
        return true
      end
      from = end_at + 1
    end
    return false
  end
  if not disallowed('see ' .. 'example' .. suffix .. ' now') then
    fail('host check ignored a workspace host')
  end
  if disallowed('https://files' .. suffix .. '/files-pri/T1/x') then
    fail('host check rejected the file host')
  end
  if disallowed('https://api' .. suffix .. '/apps') then
    fail('host check rejected the api host')
  end
  if disallowed('https://slack.com/api/auth.test') then
    fail('host check rejected the slack api path')
  end
  local source = debug.getinfo(1, 'S').source:gsub('^@', '')
  local root = vim.fn.fnamemodify(source, ':p:h:h')
  local listed = vim.fn.system({ 'git', '-C', root, 'ls-files', '-z' })
  if vim.v.shell_error ~= 0 then
    fail('host check could not list tracked files')
  end
  for rel in listed:gmatch('[^%z]+') do
    local fh = io.open(root .. '/' .. rel, 'r')
    if fh then
      local text = fh:read('*a') or ''
      fh:close()
      if disallowed(text) then
        fail('tracked file has a workspace slack host: ' .. rel)
      end
    end
  end
  line('workspace_hosts=true')
end)()

line('OK')
finish(true)
