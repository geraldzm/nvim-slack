local M = {}
local uv = vim.loop

-- Curl config line for one header. The value is escaped so it cannot break out
-- of the quoted config string, and the line is passed on stdin (-K -), not argv.
function M.curl_config_header(name, value)
  local escaped = tostring(value):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('[%c]', '')
  return string.format('header = "%s: %s"', name, escaped)
end

local function curl_config_body(headers)
  local lines = {}
  if headers then
    for key, value in pairs(headers) do
      table.insert(lines, M.curl_config_header(key, value))
    end
  end
  if #lines == 0 then
    return '\n'
  end
  return table.concat(lines, '\n') .. '\n'
end

-- HTTP client. plenary.curl is not used: it places every header on the curl
-- argv as -H, which would expose the Authorization bearer to another local
-- user. Headers are curl config on stdin (-K -) whether or not plenary is
-- installed.
function M.curl(opts)
  local cmd = { 'curl', '-s', '-w', '\n%{http_code}' }

  -- Method
  if opts.method and opts.method ~= 'GET' then
    table.insert(cmd, '-X')
    table.insert(cmd, opts.method)
  end

  -- Headers go to curl's stdin config. They must not be process arguments.
  local config_body = nil
  if opts.headers then
    table.insert(cmd, '-K')
    table.insert(cmd, '-')
    config_body = curl_config_body(opts.headers)
  end

  -- Data
  if opts.data then
    table.insert(cmd, '-d')
    table.insert(cmd, opts.data)
  end

  -- URL must be last
  table.insert(cmd, opts.url)

  -- Execute curl synchronously for now. config_body is stdin, not argv.
  local result = vim.fn.system(cmd, config_body)
  local exit_code = vim.v.shell_error

  if exit_code ~= 0 then
    if opts.callback then
      opts.callback({
        status = 0,
        error = 'curl failed with exit code: ' .. exit_code
      })
    end
    return
  end

  -- Parse response - last line is status code
  local lines = vim.split(result, '\n')
  local status_code = tonumber(lines[#lines]) or 0
  table.remove(lines) -- Remove status code line
  local body = table.concat(lines, '\n')

  if opts.callback then
    opts.callback({
      status = status_code,
      body = body,
      headers = {},
      error = status_code == 0 and 'Failed to connect' or nil
    })
  end
end

-- Format timestamp
function M.format_timestamp(timestamp, format)
  format = format or '%d/%m/%y %H:%M'
  return os.date(format, tonumber(timestamp))
end

-- Escape special characters for display
function M.escape_text(text)
  return text:gsub('[<>&]', {
    ['<'] = '&lt;',
    ['>'] = '&gt;',
    ['&'] = '&amp;',
  })
end

-- Slack sends mentions as <@U123>, not as @name. Replace those references.
-- Missing user ids are returned so the caller can look them up and redraw.
function M.format_references(text, channel_name)
  if type(text) ~= 'string' or text == '' then
    return text or '', {}
  end
  local users = require('nvim-slack.api.users')
  local missing = {}
  local seen = {}

  local function user_token(id, label)
    local name = users.mention_label(id)
    if not name then
      if not seen[id] then
        seen[id] = true
        table.insert(missing, id)
      end
      if type(label) == 'string' and label ~= '' then
        name = label:gsub('^@', '')
      else
        name = id
      end
    end
    return '@' .. name
  end

  -- Byte spans of @mentions and #channels in the result. A display name can
  -- contain spaces, so the highlighter cannot stop at the first word.
  local parts = {}
  local spans = {}
  local len = 0
  local function add(chunk, mention)
    if not chunk or chunk == '' then
      return
    end
    if mention then
      table.insert(spans, { len, len + #chunk })
    end
    parts[#parts + 1] = chunk
    len = len + #chunk
  end

  local function replace_inner(inner)
    local id, label = inner:match('^@([UWB][A-Za-z0-9_]+)|(.+)$')
    if id then
      return user_token(id, label), true
    end
    id = inner:match('^@([UWB][A-Za-z0-9_]+)$')
    if id then
      return user_token(id), true
    end
    local channel_id, name = inner:match('^#([CDG][A-Za-z0-9_]+)|(.+)$')
    if channel_id then
      return '#' .. name, true
    end
    channel_id = inner:match('^#([CDG][A-Za-z0-9_]+)$')
    if channel_id then
      local found = channel_name and channel_name(channel_id) or nil
      return '#' .. (found or channel_id), true
    end
    local group = inner:match('^!subteam%^[A-Za-z0-9_]+|(@?.+)$')
    if group then
      if group:sub(1, 1) == '@' then
        return group, true
      end
      return '@' .. group, true
    end
    if inner == '!here' or inner == '!channel' or inner == '!everyone' then
      return '@' .. inner:sub(2), true
    end
    -- <url|label> hides the address behind the label. Keep the address.
    local url = inner:match('^(https?://[^|]+)|.+$') or inner:match('^(https?://[^|]+)$')
    if url then
      return url, false
    end
    local mail = inner:match('^mailto:([^|]+)|.+$') or inner:match('^mailto:([^|]+)$')
    if mail then
      return mail, false
    end
    return nil
  end

  local i = 1
  while i <= #text do
    local lt = text:find('<', i, true)
    if not lt then
      add(text:sub(i), false)
      break
    end
    if lt > i then
      add(text:sub(i, lt - 1), false)
    end
    local gt = text:find('>', lt + 1, true)
    if not gt then
      add(text:sub(lt), false)
      break
    end
    local replaced, is_mention = replace_inner(text:sub(lt + 1, gt - 1))
    if replaced == nil then
      add(text:sub(lt, gt), false)
    else
      add(replaced, is_mention)
    end
    i = gt + 1
  end

  return table.concat(parts), missing, spans
end

-- Parse Slack's mrkdwn format
function M.parse_mrkdwn(text)
  -- References first. The generic angle-bracket pass used to turn
  -- <@U123> into @U123 before the name lookup could see it.
  local result = M.format_references(text)

  -- Bold: *text* -> text
  result = result:gsub('%*([^%*]+)%*', '%1')

  -- Italic: _text_ -> text
  result = result:gsub('_([^_]+)_', '%1')

  -- Strike: ~text~ -> text
  result = result:gsub('~([^~]+)~', '%1')

  -- Code: `text` -> text
  result = result:gsub('`([^`]+)`', '%1')

  return result
end

-- Truncate text with ellipsis
function M.truncate(text, max_length)
  if #text <= max_length then
    return text
  end
  return text:sub(1, max_length - 3) .. '...'
end

-- Create a debounced function
function M.debounce(fn, delay)
  local timer
  return function(...)
    local args = { ... }
    if timer then
      timer:stop()
    end
    timer = uv.new_timer()
    timer:start(delay, 0, function()
      timer:stop()
      fn(unpack(args))
    end)
  end
end

-- Deep copy a table
function M.deep_copy(orig)
  local copy
  if type(orig) == 'table' then
    copy = {}
    for k, v in next, orig, nil do
      copy[M.deep_copy(k)] = M.deep_copy(v)
    end
    setmetatable(copy, M.deep_copy(getmetatable(orig)))
  else
    copy = orig
  end
  return copy
end

-- Check if value is in table
function M.contains(table, value)
  for _, v in ipairs(table) do
    if v == value then
      return true
    end
  end
  return false
end

return M
