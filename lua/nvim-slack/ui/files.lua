local M = {}

local function nonempty(value)
  if type(value) ~= 'string' then
    return nil
  end
  if value:gsub('%s', '') == '' then
    return nil
  end
  return value
end

function M.format_bytes(bytes)
  bytes = tonumber(bytes)
  if not bytes or bytes < 0 then
    return nil
  end
  local units = { 'B', 'KB', 'MB', 'GB' }
  local value = bytes
  local unit = 1
  while value >= 1024 and unit < #units do
    value = value / 1024
    unit = unit + 1
  end
  if unit == 1 or value >= 10 then
    return string.format('%d %s', math.floor(value + 0.5), units[unit])
  end
  return string.format('%.1f %s', value, units[unit])
end

local function file_name(file)
  return nonempty(file.name) or nonempty(file.title) or nonempty(file.id) or 'file'
end

function M.is_external(file)
  return file.is_external == true or file.mode == 'external' or file.filetype == 'remote'
end

-- Files attached to one Slack message. History puts them on `files`. A block
-- of type file sometimes carries only the id.
function M.list(msg)
  local found = {}
  local seen = {}

  local function add(file)
    if type(file) ~= 'table' then
      return
    end
    local id = nonempty(file.id) or nonempty(file.file_id)
    if id and seen[id] then
      return
    end
    if id then
      seen[id] = true
    elseif not nonempty(file.name) and not nonempty(file.title) and not nonempty(file.url_private) then
      return
    end
    table.insert(found, file)
  end

  if type(msg.files) == 'table' then
    for _, file in ipairs(msg.files) do
      add(file)
    end
  end
  if type(msg.blocks) == 'table' then
    for _, block in ipairs(msg.blocks) do
      if type(block) == 'table' and block.type == 'file' then
        add({
          id = block.file_id or block.external_id,
          name = block.title,
        })
      end
    end
  end

  local labels = {}
  local entries = {}
  for _, file in ipairs(found) do
    local name = file_name(file)
    local size = M.format_bytes(file.size)
    local label = size and (name .. '  ' .. size) or name
    labels[label] = (labels[label] or 0) + 1
    table.insert(entries, {
      id = nonempty(file.id) or nonempty(file.file_id),
      name = name,
      size = file.size,
      label = label,
      external = M.is_external(file),
      url_private = file.url_private,
      url_private_download = file.url_private_download,
      permalink = file.permalink,
    })
  end
  local used = {}
  for _, entry in ipairs(entries) do
    if labels[entry.label] > 1 and entry.id then
      local n = (used[entry.label] or 0) + 1
      used[entry.label] = n
      if n > 1 then
        entry.label = entry.label .. '  ' .. entry.id
      end
    end
    entry.line = 'File: ' .. entry.label
  end
  return entries
end

function M.hosted_url(file)
  if not file or file.external then
    return nil
  end
  local url = nonempty(file.url_private_download) or nonempty(file.url_private)
  if not url or not url:match('^https://files%.slack%.com/') then
    return nil
  end
  -- A canvas link can carry a token in the query. Never put that on argv.
  if url:find('xox', 1, true) then
    return nil
  end
  return url
end

local function download_dir()
  local home = vim.loop.os_homedir() or vim.env.HOME
  if home then
    local downloads = home .. '/Downloads'
    if vim.fn.isdirectory(downloads) == 1 then
      return downloads
    end
  end
  return vim.fn.getcwd()
end

local function safe_name(name)
  name = tostring(name or 'slack-file')
  name = name:gsub('\\', '/'):match('([^/]+)$') or 'slack-file'
  name = name:gsub('[%c]', '')
  if name == '' or name == '.' or name == '..' then
    return 'slack-file'
  end
  return name
end

local function unique_path(dir, name)
  local path = dir .. '/' .. name
  if vim.fn.filereadable(path) == 0 and vim.fn.isdirectory(path) == 0 then
    return path
  end
  local stem, ext = name:match('^(.*)(%.[^%.]+)$')
  if not stem then
    stem, ext = name, ''
  end
  for n = 1, 100 do
    local candidate = string.format('%s/%s (%d)%s', dir, stem, n, ext)
    if vim.fn.filereadable(candidate) == 0 and vim.fn.isdirectory(candidate) == 0 then
      return candidate
    end
  end
  return path
end

local function looks_like_html(path)
  local handle = io.open(path, 'rb')
  if not handle then
    return false
  end
  local head = handle:read(64) or ''
  handle:close()
  head = head:lower()
  return head:find('<!doctype html', 1, true) ~= nil or head:find('<html', 1, true) ~= nil
end

-- The bearer stays in curl's stdin config. -L does not forward Authorization
-- to the host Slack redirects to, and --location-trusted must not be added.
local function curl_to_file(url, path)
  local token = require('nvim-slack.config').get_token()
  if not token or token == '' then
    return nil, 'No Slack token configured'
  end
  local header = require('nvim-slack.utils').curl_config_header('Authorization', 'Bearer ' .. token)
  local cmd = {
    'curl', '-sS', '-L', '--max-redirs', '5', '--max-time', '120',
    '-o', path, '-w', '%{http_code}', '-K', '-', url,
  }
  local result = vim.fn.system(cmd, header .. '\n')
  if vim.v.shell_error ~= 0 then
    return nil, 'curl failed'
  end
  local code = tonumber(tostring(result):match('(%d%d%d)%s*$')) or 0
  if code ~= 200 then
    return nil, 'HTTP ' .. code
  end
  if vim.fn.filereadable(path) == 0 then
    return nil, 'Slack returned no file'
  end
  if looks_like_html(path) then
    return nil, 'Slack did not return the file. The token needs the files:read scope'
  end
  return true
end

local function save_download(file, url, opts)
  local dir = opts and opts.dir or download_dir()
  if vim.fn.isdirectory(dir) == 0 then
    vim.notify('Download folder does not exist: ' .. dir, vim.log.levels.ERROR)
    return
  end
  local path = unique_path(dir, safe_name(file.name))
  local part = path .. '.part'
  local ok, err = curl_to_file(url, part)
  if not ok then
    os.remove(part)
    vim.notify('Failed to download ' .. file.name .. ': ' .. err, vim.log.levels.ERROR)
    return
  end
  local renamed, rename_err = os.rename(part, path)
  if not renamed then
    os.remove(part)
    vim.notify('Failed to save ' .. file.name .. ': ' .. tostring(rename_err), vim.log.levels.ERROR)
    return
  end
  vim.notify('Saved ' .. path, vim.log.levels.INFO)
end

function M.download(file, opts)
  if not file then
    vim.notify('This message has no file', vim.log.levels.WARN)
    return
  end
  if file.external then
    local link = nonempty(file.permalink) or nonempty(file.url_private) or file.name
    link = tostring(link):gsub('%?.*', '')
    vim.notify('External file, not downloaded: ' .. link, vim.log.levels.WARN)
    return
  end
  local url = M.hosted_url(file)
  if url then
    save_download(file, url, opts)
    return
  end
  if not file.id then
    vim.notify('No Slack download link for ' .. file.name, vim.log.levels.WARN)
    return
  end
  require('nvim-slack.api.files').info(file.id, function(info, error)
    if not info then
      vim.notify('Failed to fetch file: ' .. tostring(error), vim.log.levels.ERROR)
      return
    end
    local fetched = M.list({ files = { info } })[1]
    if not fetched then
      vim.notify('No Slack download link for ' .. file.name, vim.log.levels.WARN)
      return
    end
    local fetched_url = M.hosted_url(fetched)
    if not fetched_url then
      vim.notify('No Slack download link for ' .. fetched.name, vim.log.levels.WARN)
      return
    end
    save_download(fetched, fetched_url, opts)
  end)
end

return M
