local M = {}
local api = require('nvim-slack.api')

-- List all conversations (channels, DMs, etc)
function M.list(callback)
  api.api_request('conversations.list', {
    types = 'public_channel,private_channel,mpim,im',
    exclude_archived = true,
    limit = 1000,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    -- Sort channels by name
    if data.channels then
      table.sort(data.channels, function(a, b)
        -- Handle nil names
        local a_name = a.name or a.id or ''
        local b_name = b.name or b.id or ''

        -- Prioritize channels with unread messages
        if a.has_unreads and not b.has_unreads then
          return true
        elseif b.has_unreads and not a.has_unreads then
          return false
        end

        -- Then sort by name
        return a_name < b_name
      end)
    end

    callback(data.channels or {})
  end)
end

local function transport_opts(options)
  options = options or {}
  if options.detached then
    return { detached = true }
  end
  return { async = options.async }
end

-- Get conversation history. A detached call returns its own job id.
function M.history(channel_id, callback, options)
  options = options or {}

  return api.api_request('conversations.history', {
    channel = channel_id,
    limit = options.limit or 100,
    oldest = options.oldest,
    latest = options.latest,
    -- Without this, a latest timestamp excludes the message at that timestamp.
    inclusive = options.inclusive and 'true' or nil,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    -- Reverse messages so newest are at bottom
    if data.messages then
      -- Messages come in reverse chronological order
      -- We want chronological order (oldest first)
      local reversed = {}
      for i = #data.messages, 1, -1 do
        table.insert(reversed, data.messages[i])
      end
      data.messages = reversed
    end

    -- Second argument is an error string. has_more is a boolean and must not
    -- go there; callers concatenate that argument into a notification.
    callback(data.messages or {})
  end, transport_opts(options))
end

local function page_info(data)
  local meta = type(data.response_metadata) == 'table' and data.response_metadata or {}
  local cursor = meta.next_cursor
  if type(cursor) ~= 'string' or cursor == '' then
    cursor = nil
  end
  return {
    has_more = data.has_more == true,
    cursor = cursor,
  }
end

-- One history page, newest first, as Slack sends it. The third callback
-- argument is { has_more, cursor }. has_more stays out of the error slot.
function M.history_page(channel_id, callback, options)
  options = options or {}

  return api.api_request('conversations.history', {
    channel = channel_id,
    limit = options.limit or 100,
    oldest = options.oldest,
    latest = options.latest,
    inclusive = options.inclusive and 'true' or nil,
    cursor = options.cursor,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    callback(data.messages or {}, nil, page_info(data))
  end, transport_opts(options))
end

-- Get conversation info
function M.info(channel_id, callback)
  api.api_request('conversations.info', {
    channel = channel_id,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    callback(data.channel)
  end)
end

-- Join a conversation
function M.join(channel_id, callback)
  api.api_request('conversations.join', {
    channel = channel_id,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    callback(data.channel)
  end)
end

-- Leave a conversation
function M.leave(channel_id, callback)
  api.api_request('conversations.leave', {
    channel = channel_id,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    callback(data)
  end)
end

-- Mark channel as read
function M.mark(channel_id, timestamp, callback)
  api.api_request('conversations.mark', {
    channel = channel_id,
    ts = timestamp,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    callback(data)
  end)
end

-- Get thread replies. A detached call returns its own job id.
function M.replies(channel_id, thread_ts, callback, options)
  options = options or {}

  return api.api_request('conversations.replies', {
    channel = channel_id,
    ts = thread_ts,
    limit = options.limit or 100,
    oldest = options.oldest,
    latest = options.latest,
    inclusive = options.inclusive and 'true' or nil,
    cursor = options.cursor,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    -- Messages come in chronological order for threads.
    -- Second argument is an error string, not Slack's has_more boolean.
    -- The third argument is { has_more, cursor } for a caller that pages.
    callback(data.messages or {}, nil, page_info(data))
  end, transport_opts(options))
end

-- One page of a thread, oldest first. The third callback argument is
-- { has_more, cursor }. detached keeps this off the thread scan's curl.
function M.replies_page(channel_id, thread_ts, callback, options)
  options = options or {}
  return api.api_request('conversations.replies', {
    channel = channel_id,
    ts = thread_ts,
    limit = options.limit or 100,
    cursor = options.cursor,
    oldest = options.oldest,
    latest = options.latest,
    inclusive = options.inclusive and 'true' or nil,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end
    local meta = type(data.response_metadata) == 'table' and data.response_metadata or {}
    local cursor = meta.next_cursor
    if type(cursor) ~= 'string' or cursor == '' then
      cursor = nil
    end
    callback(data.messages or {}, nil, {
      has_more = data.has_more == true,
      cursor = cursor,
    })
  end, { detached = true })
end

return M
