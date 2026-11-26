-- The 20 most recent threads you follow, newest reply first. The scan reads
-- them from one workspace search, then one conversations.replies probe per
-- thread that can still place in that 20. When search is unavailable, the
-- same index is built from one history page per channel.
-- Older threads are not looked up. Probes run newest first, and a row is
-- drawn only once every newer candidate in that 20 has been probed, so the
-- list never fills with a batch that a later channel will wipe. Opening a
-- thread stores a local read cursor. That cursor only clears the new-reply
-- mark. The row stays until a newer thread pushes it out of the 20. The web
-- app keeps its own unread mark.
local M = {}

local index = {}

local function key_of(channel_id, thread_ts)
  return tostring(channel_id or '') .. '\0' .. tostring(thread_ts or '')
end

local function ts_parts(ts)
  local whole, frac = tostring(ts or ''):match('^(%d+)%.(%d+)')
  if not whole then
    whole = tostring(ts or ''):match('^(%d+)') or '0'
    frac = '0'
  end
  return whole, frac
end

-- Slack timestamps are strings. A numeric compare would drop the fraction.
function M.ts_after(a, b)
  if a == nil or a == '' or a == false then
    return false
  end
  if b == nil or b == '' or b == false then
    return true
  end
  local aw, af = ts_parts(a)
  local bw, bf = ts_parts(b)
  if #aw ~= #bw then
    return #aw > #bw
  end
  if aw ~= bw then
    return aw > bw
  end
  local width = math.max(#af, #bf)
  af = af .. string.rep('0', width - #af)
  bf = bf .. string.rep('0', width - #bf)
  return af > bf
end

local function is_parent(msg)
  if type(msg) ~= 'table' or msg.type ~= 'message' then
    return false
  end
  local replies = tonumber(msg.reply_count) or 0
  if replies <= 0 then
    return false
  end
  if msg.thread_ts and msg.thread_ts ~= '' and msg.thread_ts ~= msg.ts then
    return false
  end
  return msg.ts ~= nil and msg.ts ~= ''
end

local function blank_entry(channel_id, thread_ts)
  return {
    channel_id = channel_id,
    thread_ts = thread_ts,
    text = '',
    reply_count = 0,
  }
end

-- Records one history message. The second return is true when the unread
-- fields still have to come from conversations.replies.
function M.observe_message(channel_id, msg)
  if not is_parent(msg) then
    return nil, false
  end
  local thread_ts = msg.ts
  local key = key_of(channel_id, thread_ts)
  local entry = index[key] or blank_entry(channel_id, thread_ts)
  entry.text = msg.text or entry.text or ''
  entry.user = msg.user or entry.user
  entry.reply_count = tonumber(msg.reply_count) or entry.reply_count or 0
  entry.latest_reply = msg.latest_reply or entry.latest_reply or thread_ts
  if msg.subscribed ~= nil then
    entry.subscribed = msg.subscribed
  end
  if msg.last_read and msg.last_read ~= '' then
    entry.server_last_read = msg.last_read
  end
  index[key] = entry
  if msg.unread_count ~= nil then
    entry.server_unread = tonumber(msg.unread_count) or 0
    entry.probed_reply = entry.latest_reply
    return entry, false
  end
  return entry, entry.probed_reply ~= entry.latest_reply
end

function M.observe_history(channel_id, messages)
  local pending = {}
  for _, msg in ipairs(messages or {}) do
    local entry, needs = M.observe_message(channel_id, msg)
    if needs and entry then
      pending[#pending + 1] = entry
    end
  end
  return pending
end

-- The parent object from conversations.replies. It carries subscribed,
-- last_read, and unread_count for the signed-in user.
function M.observe_parent(channel_id, parent)
  if type(parent) ~= 'table' then
    return nil
  end
  local thread_ts = parent.ts or parent.thread_ts
  if not thread_ts or thread_ts == '' then
    return nil
  end
  local key = key_of(channel_id, thread_ts)
  local entry = index[key] or blank_entry(channel_id, thread_ts)
  if parent.text and parent.text ~= '' then
    entry.text = parent.text
  end
  entry.user = parent.user or entry.user
  if parent.reply_count ~= nil then
    entry.reply_count = tonumber(parent.reply_count) or entry.reply_count
  end
  local latest = parent.latest_reply or entry.latest_reply or thread_ts
  if entry.latest_reply and entry.latest_reply ~= '' and M.ts_after(entry.latest_reply, latest) then
    latest = entry.latest_reply
  end
  entry.latest_reply = latest
  if parent.subscribed ~= nil then
    entry.subscribed = parent.subscribed
  end
  if parent.last_read and parent.last_read ~= '' then
    entry.server_last_read = parent.last_read
  end
  if parent.unread_count ~= nil then
    entry.server_unread = tonumber(parent.unread_count) or 0
  end
  entry.probed_reply = entry.latest_reply
  index[key] = entry
  return entry
end

-- A recent thread message from workspace search. activity_ts is that
-- message, which is the newest reply seen so far. The unread fields still
-- come from a replies lookup. Reply text is not the parent snippet.
function M.observe_activity(channel_id, thread_ts, activity_ts, hint)
  if type(channel_id) ~= 'string' or channel_id == '' then
    return nil
  end
  if type(thread_ts) ~= 'string' or thread_ts == '' then
    return nil
  end
  hint = type(hint) == 'table' and hint or {}
  local key = key_of(channel_id, thread_ts)
  local entry = index[key] or blank_entry(channel_id, thread_ts)
  local activity = activity_ts
  if type(activity) ~= 'string' or activity == '' then
    activity = thread_ts
  end
  if not entry.latest_reply or entry.latest_reply == '' or M.ts_after(activity, entry.latest_reply) then
    entry.latest_reply = activity
  end
  if type(hint.text) == 'string' and hint.text ~= '' and (not entry.text or entry.text == '') then
    entry.text = hint.text
  end
  if hint.user and (not entry.user or entry.user == '') then
    entry.user = hint.user
  end
  local replies = tonumber(hint.reply_count)
  if replies and replies > (tonumber(entry.reply_count) or 0) then
    entry.reply_count = replies
  end
  index[key] = entry
  return entry
end

function M.get(channel_id, thread_ts)
  return index[key_of(channel_id, thread_ts)]
end

function M.is_unread(entry)
  if not entry or entry.subscribed == false or not entry.probed_reply then
    return false
  end
  local latest = entry.latest_reply or entry.thread_ts
  local cursor = entry.local_read or entry.server_last_read
  if not cursor or cursor == '' or cursor == '0000000000.000000' then
    return (entry.server_unread or 0) > 0
  end
  return M.ts_after(latest, cursor)
end

function M.unread_count(entry)
  local count = tonumber(entry and entry.server_unread) or 0
  if count > 0 then
    return count
  end
  return 1
end

-- How many threads the list keeps. Anything older is left out of the view
-- and is not probed.
M.recent_limit = 20

local function by_latest(a, b)
  if a.latest_reply ~= b.latest_reply then
    return M.ts_after(a.latest_reply, b.latest_reply)
  end
  if tostring(a.channel_id) ~= tostring(b.channel_id) then
    return tostring(a.channel_id) < tostring(b.channel_id)
  end
  return tostring(a.thread_ts) < tostring(b.thread_ts)
end

-- Followed threads, newest reply first. Unprobed rows stay in this ranking
-- so an older probed thread does not fill a slot a newer one still needs.
local function ranked()
  local rows = {}
  for _, entry in pairs(index) do
    if entry and entry.subscribed ~= false and entry.latest_reply and entry.latest_reply ~= ''
      and entry.thread_ts and entry.thread_ts ~= ''
    then
      rows[#rows + 1] = entry
    end
  end
  table.sort(rows, by_latest)
  return rows
end

local function top_keys()
  local rows = ranked()
  local keep = {}
  local stop = math.min(M.recent_limit, #rows)
  for i = 1, stop do
    local entry = rows[i]
    keep[key_of(entry.channel_id, entry.thread_ts)] = true
  end
  return keep, rows
end

-- Probed threads inside the newest 20. Newest latest_reply is first.
-- An unprobed newer thread does not hide an older probed one here. The
-- on-screen list uses reveal() so that newer thread is drawn first.
function M.recent()
  local keep, rows = top_keys()
  local shown = {}
  for _, entry in ipairs(rows) do
    if keep[key_of(entry.channel_id, entry.thread_ts)] and entry.probed_reply then
      shown[#shown + 1] = entry
    end
  end
  return shown
end

-- Leading probed rows of the newest 20. The first row is the newest thread
-- that can still place. Older rows stay hidden until that newer one is
-- probed, so a paint never shows a thread a newer one will knock out.
function M.reveal()
  local rows = ranked()
  local shown = {}
  local stop = math.min(M.recent_limit, #rows)
  for i = 1, stop do
    local entry = rows[i]
    if entry.probed_reply ~= entry.latest_reply then
      break
    end
    shown[#shown + 1] = entry
  end
  return shown
end

-- Newest thread that can still place in the 20 and still needs a lookup.
function M.next_probe()
  local pending = M.unprobed()
  return pending[1]
end

-- The newest 20 that still need a lookup, newest first. A thread that cannot
-- place is absent, so a probe never starts on it.
function M.unprobed()
  local rows = ranked()
  local out = {}
  local stop = math.min(M.recent_limit, #rows)
  for i = 1, stop do
    local entry = rows[i]
    if entry.probed_reply ~= entry.latest_reply and entry.thread_ts and entry.thread_ts ~= '' then
      out[#out + 1] = entry
    end
  end
  return out
end

-- latest_reply of the thread in seat 20. A channel whose newest message is
-- older than this cannot put a thread into the list. Nil when 20 are not
-- known yet.
function M.coverage_floor()
  local rows = ranked()
  local entry = rows[M.recent_limit]
  if not entry or not entry.latest_reply or entry.latest_reply == '' then
    return nil
  end
  return entry.latest_reply
end

function M.reset()
  index = {}
end

-- ts is the newest reply now on screen. A newer latest_reply brings the
-- new-reply mark back. The row stays in the list either way.
function M.mark_read(channel_id, thread_ts, ts)
  local key = key_of(channel_id, thread_ts)
  local entry = index[key] or blank_entry(channel_id, thread_ts)
  local cursor = ts or entry.latest_reply or thread_ts
  if entry.latest_reply and M.ts_after(entry.latest_reply, cursor) then
    cursor = entry.latest_reply
  end
  entry.local_read = cursor
  index[key] = entry
end

function M.invalidate()
  for _, entry in pairs(index) do
    entry.probed_reply = nil
  end
end

-- Threads in this channel that can still place in the newest 20 and whose
-- unread fields are missing. A scan that was left mid-way uses this to finish
-- probes without fetching history again. Older threads are not returned.
function M.pending(channel_id)
  local keep = top_keys()
  local rows = {}
  for _, entry in pairs(index) do
    if entry.channel_id == channel_id
      and keep[key_of(entry.channel_id, entry.thread_ts)]
      and entry.probed_reply ~= entry.latest_reply
      and entry.thread_ts
      and entry.thread_ts ~= ''
    then
      rows[#rows + 1] = entry
    end
  end
  table.sort(rows, by_latest)
  return rows
end

return M
