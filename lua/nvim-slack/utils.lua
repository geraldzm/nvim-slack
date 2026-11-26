local M = {}
local uv = vim.loop

-- Quote a value for a curl config line. The same escaping covers headers and
-- the upload URL so a quote or control character cannot break out of the line.
local function curl_config_quoted(value)
  return tostring(value):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('[%c]', '')
end

-- Curl config line for one header. The value is escaped so it cannot break out
-- of the quoted config string, and the line is passed on stdin (-K -), not argv.
function M.curl_config_header(name, value)
  return string.format('header = "%s: %s"', name, curl_config_quoted(value))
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

local function curl_command(opts)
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
  return cmd, config_body
end

-- HTTP client. plenary.curl is not used: it places every header on the curl
-- argv as -H, which would expose the Authorization bearer to another local
-- user. Headers are curl config on stdin (-K -) whether or not plenary is
-- installed.
function M.curl(opts)
  local cmd, config_body = curl_command(opts)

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

-- One async API curl. File downloads do not use this: they stream to disk.
-- Message search owns this job. The thread index uses curl_detached instead,
-- so a search and a thread prefetch do not cancel each other.
local async_job = nil

function M.curl_async_stop()
  local job = async_job
  async_job = nil
  if type(job) == 'number' and job > 0 then
    pcall(vim.fn.jobstop, job)
  end
end

local function finish_async_response(chunks, code, opts)
  -- Schedule so the last stdout chunk is already in `chunks`. jobstart
  -- keeps a trailing empty field when the stream ends in a newline; the
  -- status code is the last non-empty line, not that field.
  vim.schedule(function()
    if not opts.callback then
      return
    end
    if code ~= 0 then
      opts.callback({
        status = 0,
        error = 'curl failed with exit code: ' .. code,
      })
      return
    end
    local text = table.concat(chunks, '\n'):gsub('%s+$', '')
    local status_code = tonumber(text:match('\n(%d%d%d)%s*$') or text:match('^(%d%d%d)%s*$')) or 0
    local body = text:gsub('\n%d%d%d%s*$', '')
    opts.callback({
      status = status_code,
      body = body,
      headers = {},
      error = status_code == 0 and 'Failed to connect' or nil,
    })
  end)
end

-- hooks.on_start(job_id) runs once the job exists. hooks.on_exit(job_id) runs
-- before the response is delivered. The thread scan uses this to own the
-- single shared job. A detached caller leaves both unset.
local function spawn_curl(opts, hooks)
  hooks = hooks or {}
  local cmd, config_body = curl_command(opts)
  local chunks = {}
  local settled = false
  local job_id = vim.fn.jobstart(cmd, {
    stdout_buffered = true,
    on_stdout = function(_, data)
      if type(data) ~= 'table' then
        return
      end
      for _, piece in ipairs(data) do
        chunks[#chunks + 1] = piece
      end
    end,
    on_exit = function(_, code)
      if settled then
        return
      end
      settled = true
      if hooks.on_exit then
        hooks.on_exit(job_id)
      end
      finish_async_response(chunks, code, opts)
    end,
  })
  if type(job_id) ~= 'number' or job_id <= 0 then
    if opts.callback then
      opts.callback({
        status = 0,
        error = 'curl failed to start',
      })
    end
    return nil
  end
  if hooks.on_start then
    hooks.on_start(job_id)
  end
  if config_body then
    vim.fn.chansend(job_id, config_body)
    vim.fn.chanclose(job_id, 'stdin')
  end
  return job_id
end

function M.curl_async(opts)
  return spawn_curl(opts, {
    on_start = function(job_id)
      async_job = job_id
    end,
    on_exit = function(job_id)
      if async_job == job_id then
        async_job = nil
      end
    end,
  })
end

-- A second background curl. It does not take the thread scan's job, so a
-- preview can load while that scan is still walking channels.
function M.curl_detached(opts)
  return spawn_curl(opts)
end

-- POST raw bytes to an https URL. The upload URL is the authenticator, so it
-- goes in curl's stdin config and not on argv. The bytes are a private file
-- because stdin is already the config. vim.fn.system drops NUL bytes, and a
-- PNG has them, so the request goes through vim.system. There is no bearer.
function M.post_binary(url, bytes)
  if type(url) ~= 'string' or not url:match('^https://') or url:find('[\r\n]', 1) then
    return nil, 'Upload URL was rejected'
  end
  if type(bytes) ~= 'string' or bytes == '' then
    return nil, 'Nothing to upload'
  end
  if not vim.system then
    return nil, 'Neovim 0.10 or newer is required to upload an image'
  end
  local tmp = vim.fn.tempname()
  local fd = vim.loop.fs_open(tmp, 'w', tonumber('0600', 8))
  if not fd then
    return nil, 'Upload failed'
  end
  local pending = bytes
  local offset = 0
  while pending ~= '' do
    local wrote = vim.loop.fs_write(fd, pending, offset)
    if type(wrote) ~= 'number' or wrote <= 0 then
      vim.loop.fs_close(fd)
      os.remove(tmp)
      return nil, 'Upload failed'
    end
    offset = offset + wrote
    pending = pending:sub(wrote + 1)
  end
  vim.loop.fs_close(fd)
  vim.loop.fs_chmod(tmp, tonumber('0600', 8))
  local config = 'url = "' .. curl_config_quoted(url) .. '"\n'
  local result = vim.system({
    'curl', '-s', '-w', '\n%{http_code}',
    '-X', 'POST',
    '-K', '-',
    '--data-binary', '@' .. tmp,
  }, { stdin = config, text = false }):wait()
  os.remove(tmp)
  if (result.code or 1) ~= 0 then
    return nil, 'curl failed with exit code: ' .. tostring(result.code)
  end
  local out = result.stdout or ''
  local status = tonumber(out:match('\n(%d%d%d)%s*$') or out:match('^(%d%d%d)%s*$')) or 0
  if status ~= 200 then
    return nil, 'HTTP error: ' .. status
  end
  return true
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

-- Slack archive links hide the dot in the message timestamp. The last six
-- digits are the fraction: p1600000001000100 is 1600000001.000100.
local function timestamp_from_permalink(digits)
  if type(digits) ~= 'string' or not digits:match('^%d+$') or #digits <= 6 then
    return nil
  end
  return digits:sub(1, #digits - 6) .. '.' .. digits:sub(#digits - 5)
end

-- The Slack message named by an archive URL in this display line.
-- col is the 1-based byte under the cursor. The URL under the cursor wins.
-- A line that is only that URL also matches when the cursor is on the indent.
function M.slack_message_link(line, col)
  if type(line) ~= 'string' or line == '' then
    return nil
  end
  col = tonumber(col) or 1
  if col < 1 then
    col = 1
  end
  local pattern = 'https?://[%w%.%-]+%.slack%.com/archives/([CDG][A-Za-z0-9_]+)/p(%d+)'
  local found = {}
  local from = 1
  while from <= #line do
    local start_at, end_at, channel_id, digits = line:find(pattern, from)
    if not start_at then
      break
    end
    local query = line:sub(end_at + 1):match('^([%?&][^%s<>]*)') or ''
    query = query:gsub('[%)%]%,%.%;%:]+$', '')
    local finish = end_at + #query
    local decoded = query:gsub('&amp;', '&'):gsub('&#38;', '&')
    local thread_ts = decoded:match('[?&]thread_ts=([%d%.]+)')
    if thread_ts == '' then
      thread_ts = nil
    end
    local ts = timestamp_from_permalink(digits)
    if ts then
      found[#found + 1] = {
        channel_id = channel_id,
        ts = ts,
        thread_ts = thread_ts,
        start_col = start_at,
        end_col = finish,
      }
    end
    from = math.max(finish, end_at) + 1
  end
  for _, link in ipairs(found) do
    if col >= link.start_col and col <= link.end_col then
      return link
    end
  end
  if #found == 1 then
    local link = found[1]
    if vim.trim(line) == line:sub(link.start_col, link.end_col) then
      return link
    end
  end
  return nil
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
