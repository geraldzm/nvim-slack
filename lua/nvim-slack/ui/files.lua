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

-- Suffixes snacks.nvim can show. Raster, pdf, and video go to its image
-- buffer. Documents are opened as text so snacks can render images and
-- LaTeX math inside them. The check is the filename only.
local preview_media = {
  pdf = true,
  png = true,
  jpg = true,
  jpeg = true,
  gif = true,
  bmp = true,
  webp = true,
  tiff = true,
  tif = true,
  heic = true,
  avif = true,
  mp4 = true,
  mov = true,
  avi = true,
  mkv = true,
  webm = true,
}

local preview_docs = {
  md = true,
  markdown = true,
  html = true,
  htm = true,
  norg = true,
  tsx = true,
  js = true,
  javascript = true,
  css = true,
  vue = true,
  svelte = true,
  scss = true,
  tex = true,
  latex = true,
  typ = true,
  typst = true,
}

-- Filetype snacks' image queries match. tex and typescriptreact would miss
-- the latex and tsx parsers.
local preview_filetypes = {
  md = 'markdown',
  markdown = 'markdown',
  html = 'html',
  htm = 'html',
  norg = 'norg',
  tsx = 'tsx',
  js = 'javascript',
  javascript = 'javascript',
  css = 'css',
  vue = 'vue',
  svelte = 'svelte',
  scss = 'scss',
  tex = 'latex',
  latex = 'latex',
  typ = 'typst',
  typst = 'typst',
}

local function filename_suffix(name)
  local ext = tostring(name or ''):match('%.([^%.]+)$')
  if not ext or ext == '' then
    return nil
  end
  return ext:lower()
end

-- Lowercased suffix when this name can be previewed. Nil for zip and the rest.
function M.preview_extension(name)
  local ext = filename_suffix(name)
  if ext and (preview_media[ext] or preview_docs[ext]) then
    return ext
  end
  return nil
end

-- 'image' for snacks' image buffer, 'document' for inline images and math.
function M.preview_kind(name)
  local ext = M.preview_extension(name)
  if not ext then
    return nil
  end
  if preview_media[ext] then
    return 'image'
  end
  return 'document'
end

function M.preview_filetype(name)
  local ext = M.preview_extension(name)
  if not ext then
    return nil
  end
  return preview_filetypes[ext]
end

-- snacks.nvim is optional. Missing, or a lazy submodule that errors, means
-- preview is unavailable. Enter still downloads.
function M.image_module()
  local ok, snacks = pcall(require, 'snacks')
  if not ok or type(snacks) ~= 'table' then
    return nil
  end
  local image
  local image_ok = pcall(function()
    image = snacks.image
  end)
  if not image_ok or type(image) ~= 'table' then
    return nil
  end
  return image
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

-- Paths claimed by a download that has not finished. Two files started in the
-- same turn must not pick the same destination.
local reserved = {}

local function path_taken(path)
  if reserved[path] then
    return true
  end
  return vim.fn.filereadable(path) == 1 or vim.fn.isdirectory(path) == 1
end

local function unique_path(dir, name)
  local path = dir .. '/' .. name
  if not path_taken(path) then
    return path
  end
  local stem, ext = name:match('^(.*)(%.[^%.]+)$')
  if not stem then
    stem, ext = name, ''
  end
  for n = 1, 100 do
    local candidate = string.format('%s/%s (%d)%s', dir, stem, n, ext)
    if not path_taken(candidate) then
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

-- CLI progress for the files curling in the background. The line is the
-- curl bar: a spinner, the name, [#---], the percent, and the bytes.
local BAR_WIDTH = 20
local HOLD_MS = 1200
local transfers = {}
local painted = {}
local progress_buf = nil
local progress_win = nil
local progress_timer = nil

local function spin_frame()
  local frames = { '|', '/', '-', '\\' }
  local tick = math.floor(vim.loop.hrtime() / 80000000)
  return frames[(tick % #frames) + 1]
end

local function clip_name(name)
  name = tostring(name or 'file')
  if vim.fn.strdisplaywidth(name) <= 36 then
    return name
  end
  return vim.fn.strcharpart(name, 0, 33) .. '...'
end

local function display_path(path)
  local home = vim.loop.os_homedir() or vim.env.HOME
  if home and path:sub(1, #home) == home then
    return '~' .. path:sub(#home + 1)
  end
  return path
end

local function progress_line(job)
  local name = clip_name(job.name)
  if job.status == 'saved' then
    if job.done_word then
      return string.format('  %s  %s', name, job.done_word)
    end
    return string.format('  %s  saved  %s', name, job.where or '')
  end
  if job.status == 'failed' then
    return string.format('  %s  failed  %s', name, job.error or '')
  end
  local mark = spin_frame()
  if job.status == 'resolving' then
    return string.format('%s %s  resolving', mark, name)
  end
  local received = job.received or 0
  local total = tonumber(job.total)
  if total and total > 0 then
    local ratio = math.min(1, received / total)
    local fill = math.floor(ratio * BAR_WIDTH + 0.5)
    local bar = string.rep('#', fill) .. string.rep('-', BAR_WIDTH - fill)
    local pct = math.floor(ratio * 100 + 0.5)
    return string.format(
      '%s %s  [%s] %3d%%  %s / %s',
      mark,
      name,
      bar,
      pct,
      M.format_bytes(received) or '0 B',
      M.format_bytes(total)
    )
  end
  local pos = math.floor(vim.loop.hrtime() / 80000000) % BAR_WIDTH
  local chars = {}
  for i = 1, BAR_WIDTH do
    chars[i] = (i == pos + 1) and '#' or '-'
  end
  return string.format('%s %s  [%s]  %s', mark, name, table.concat(chars), M.format_bytes(received) or '0 B')
end

local function messages_window()
  local suffix = '[Slack Messages]'
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local ok, buf = pcall(vim.api.nvim_win_get_buf, win)
    if ok and vim.api.nvim_buf_is_valid(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      if name:sub(-#suffix) == suffix then
        return win
      end
    end
  end
end

local function stop_timer()
  local timer = progress_timer
  progress_timer = nil
  if not timer then
    return
  end
  timer:stop()
  if not timer:is_closing() then
    timer:close()
  end
end

local function close_progress()
  stop_timer()
  if progress_buf and vim.api.nvim_buf_is_valid(progress_buf) then
    pcall(vim.api.nvim_buf_delete, progress_buf, { force = true })
  end
  progress_buf = nil
  progress_win = nil
end

local paint

local function ensure_timer()
  if progress_timer then
    return
  end
  progress_timer = vim.loop.new_timer()
  progress_timer:start(80, 80, vim.schedule_wrap(function()
    if progress_timer then
      paint()
    end
  end))
end

local function place_progress(line_count, width)
  if not progress_buf or not vim.api.nvim_buf_is_valid(progress_buf) then
    progress_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_option_value('buftype', 'nofile', { buf = progress_buf })
    vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = progress_buf })
    vim.api.nvim_set_option_value('swapfile', false, { buf = progress_buf })
  end
  local host = messages_window()
  local opts
  if host then
    local host_height = vim.api.nvim_win_get_height(host)
    line_count = math.min(line_count, math.max(1, host_height))
    width = math.min(width, math.max(24, vim.api.nvim_win_get_width(host) - 2))
    opts = {
      relative = 'win',
      win = host,
      anchor = 'SW',
      row = host_height,
      col = 0,
      width = width,
      height = line_count,
      focusable = false,
      style = 'minimal',
      border = 'none',
      noautocmd = true,
      zindex = 40,
    }
  else
    width = math.min(width, math.max(24, vim.o.columns - 2))
    opts = {
      relative = 'editor',
      anchor = 'SW',
      row = math.max(line_count, vim.o.lines - 2),
      col = 0,
      width = width,
      height = line_count,
      focusable = false,
      style = 'minimal',
      border = 'none',
      noautocmd = true,
      zindex = 40,
    }
  end
  if progress_win and vim.api.nvim_win_is_valid(progress_win) then
    vim.api.nvim_win_set_config(progress_win, opts)
  else
    progress_win = vim.api.nvim_open_win(progress_buf, false, opts)
    vim.api.nvim_set_option_value('wrap', false, { win = progress_win })
    vim.api.nvim_set_option_value('winhl', 'Normal:SlackBody', { win = progress_win })
  end
  if #vim.api.nvim_list_uis() > 0 then
    vim.cmd('redraw')
  end
end

function paint()
  local now = vim.loop.now()
  local kept = {}
  for _, job in ipairs(transfers) do
    if job.quiet then
      -- A preview copy is not a download. Drop it as soon as it finishes
      -- so the bar never says it was saved.
      if not job.done_at then
        kept[#kept + 1] = job
      end
    elseif not (job.done_at and now - job.done_at > HOLD_MS) then
      kept[#kept + 1] = job
    end
  end
  transfers = kept
  local lines = {}
  local width = 24
  for _, job in ipairs(transfers) do
    if job.status == 'running' and job.part then
      local stat = vim.loop.fs_stat(job.part)
      if stat and stat.size then
        job.received = stat.size
      end
    end
    if not job.quiet then
      local line = progress_line(job)
      lines[#lines + 1] = line
      width = math.max(width, vim.fn.strdisplaywidth(line))
      painted[#painted + 1] = line
      if #painted > 200 then
        table.remove(painted, 1)
      end
    end
  end
  if #lines == 0 then
    close_progress()
    return
  end
  place_progress(#lines, width)
  vim.api.nvim_set_option_value('modifiable', true, { buf = progress_buf })
  vim.api.nvim_buf_set_lines(progress_buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = progress_buf })
  ensure_timer()
end

function M.progress_text()
  if not progress_buf or not vim.api.nvim_buf_is_valid(progress_buf) then
    return ''
  end
  return table.concat(vim.api.nvim_buf_get_lines(progress_buf, 0, -1, false), '\n')
end

function M.progress_log()
  return table.concat(painted, '\n')
end

-- Same line as a download: spinner, name, bar, percent, bytes. done_word is
-- "sent" instead of "saved", because an upload is not written to disk.
function M.begin_upload(spec)
  spec = spec or {}
  local total = tonumber(spec.total)
  local job = {
    name = spec.name or 'message',
    total = total and total > 0 and total or nil,
    received = 0,
    status = 'running',
    upload = true,
  }
  transfers[#transfers + 1] = job
  paint()
  return job
end

function M.upload_bytes(job, received)
  if not job or job.settled then
    return
  end
  job.received = tonumber(received) or 0
  job.status = 'running'
end

function M.finish_upload(job, ok, err)
  if not job or job.settled then
    return
  end
  job.settled = true
  job.done_at = vim.loop.now()
  if ok then
    job.status = 'saved'
    job.done_word = 'sent'
    if job.total and job.total > 0 then
      job.received = job.total
    end
  else
    job.status = 'failed'
    job.error = err or 'failed'
  end
  paint()
end

local function report_done(job, path)
  local cb = job.on_done
  job.on_done = nil
  if not cb then
    return
  end
  pcall(cb, path)
end

local FILE_MODE = tonumber('0600', 8)
local DIR_MODE = tonumber('0700', 8)

local function preview_root()
  return vim.fn.stdpath('cache') .. '/nvim-slack/preview'
end

function M.preview_root()
  return preview_root()
end

local function under_preview(path)
  if type(path) ~= 'string' or path == '' then
    return false
  end
  local root = preview_root()
  return path == root or path:sub(1, #root + 1) == root .. '/'
end

-- The cache directory is private to this user. chmod fixes a directory that
-- already existed with a wider mode, and every parent under the preview root.
local function lock_preview_dir(dir)
  if type(dir) ~= 'string' or dir == '' then
    return
  end
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, 'p', DIR_MODE)
  end
  local root = preview_root()
  if dir ~= root and dir:sub(1, #root + 1) ~= root .. '/' then
    return
  end
  vim.loop.fs_chmod(root, DIR_MODE)
  if dir == root then
    return
  end
  local current = root
  for part in dir:sub(#root + 2):gmatch('[^/]+') do
    current = current .. '/' .. part
    vim.loop.fs_chmod(current, DIR_MODE)
  end
end

local function settle(job, ok, err)
  if job.settled then
    return
  end
  job.settled = true
  reserved[job.path] = nil
  local saved = nil
  if not ok then
    os.remove(job.part)
    job.status = 'failed'
    job.error = err or 'failed'
    job.done_at = vim.loop.now()
    vim.notify('Failed to download ' .. job.name .. ': ' .. job.error, vim.log.levels.ERROR)
  else
    local renamed, rename_err = os.rename(job.part, job.path)
    if not renamed then
      os.remove(job.part)
      job.status = 'failed'
      job.error = tostring(rename_err)
      job.done_at = vim.loop.now()
      vim.notify('Failed to save ' .. job.name .. ': ' .. job.error, vim.log.levels.ERROR)
    else
      job.status = 'saved'
      job.done_at = vim.loop.now()
      saved = job.path
      if under_preview(saved) then
        vim.loop.fs_chmod(saved, FILE_MODE)
        lock_preview_dir(vim.fn.fnamemodify(saved, ':h'))
      end
    end
  end
  paint()
  report_done(job, saved)
end

-- The bearer stays in curl's stdin config. -L does not forward Authorization
-- to the host Slack redirects to, and --location-trusted must not be added.
-- The job is async so the progress line can move while the bytes arrive.
local function begin_curl(job, url)
  job.status = 'running'
  paint()
  local token = require('nvim-slack.api').get_token()
  if not token or token == '' then
    settle(job, nil, 'No Slack token configured')
    return
  end
  local header = require('nvim-slack.utils').curl_config_header('Authorization', 'Bearer ' .. token)
  local cmd = {
    'curl', '-sS', '-L', '--max-redirs', '5', '--max-time', '120',
    '-o', job.part, '-w', '%{http_code}', '-K', '-', url,
  }
  local out = {}
  local job_id = vim.fn.jobstart(cmd, {
    on_stdout = function(_, data)
      if not data then
        return
      end
      for _, piece in ipairs(data) do
        table.insert(out, piece)
      end
    end,
    on_exit = function(_, code)
      vim.schedule(function()
        if job.settled then
          return
        end
        local text = table.concat(out, '\n')
        local http = tonumber(text:match('(%d%d%d)%s*$')) or 0
        if code ~= 0 then
          settle(job, nil, 'curl failed')
          return
        end
        if http ~= 200 then
          settle(job, nil, 'HTTP ' .. http)
          return
        end
        if vim.fn.filereadable(job.part) == 0 then
          settle(job, nil, 'Slack returned no file')
          return
        end
        if looks_like_html(job.part) then
          settle(job, nil, 'Slack did not return the file. The token needs the files:read scope')
          return
        end
        settle(job, true)
      end)
    end,
  })
  if type(job_id) ~= 'number' or job_id <= 0 then
    settle(job, nil, 'curl failed')
    return
  end
  vim.fn.chansend(job_id, header .. '\n')
  vim.fn.chanclose(job_id, 'stdin')
end

local function track(file, opts)
  local path = opts and type(opts.path) == 'string' and opts.path or nil
  if not path then
    local dir = opts and opts.dir or download_dir()
    if vim.fn.isdirectory(dir) == 0 then
      vim.notify('Download folder does not exist: ' .. dir, vim.log.levels.ERROR)
      if opts and opts.on_done then
        pcall(opts.on_done, nil)
      end
      return nil
    end
    path = unique_path(dir, safe_name(file.name))
  else
    local parent = vim.fn.fnamemodify(path, ':h')
    if under_preview(path) then
      lock_preview_dir(parent)
    elseif vim.fn.isdirectory(parent) == 0 then
      vim.fn.mkdir(parent, 'p')
    end
  end
  reserved[path] = true
  local job = {
    name = file.name or 'file',
    total = tonumber(file.size),
    part = path .. '.part',
    path = path,
    where = display_path(path),
    status = 'running',
    received = 0,
    quiet = opts and opts.quiet == true or false,
    on_done = opts and opts.on_done,
  }
  transfers[#transfers + 1] = job
  return job
end

local function save_download(file, url, opts)
  local job = track(file, opts)
  if not job then
    return
  end
  begin_curl(job, url)
end

local function fail_job(job, message)
  if job.settled then
    return
  end
  job.settled = true
  reserved[job.path] = nil
  job.status = 'failed'
  job.error = message
  job.done_at = vim.loop.now()
  vim.notify(message, vim.log.levels.ERROR)
  paint()
  report_done(job, nil)
end

local function finish_download(opts, path)
  if opts and opts.on_done then
    pcall(opts.on_done, path)
  end
end

-- Preview bytes live under Neovim's cache, one directory per Slack file id.
-- Enter does not write this tree. A copy is reused only when it is a non-empty file.
local preview_waiters = {}

local function safe_id(id)
  if type(id) ~= 'string' or id == '' then
    return nil
  end
  local clean = id:gsub('[^%w_%-]', '_')
  if clean == '' then
    return nil
  end
  return clean
end

function M.preview_path(file)
  local id = safe_id(file and file.id)
  if not id then
    return nil
  end
  return preview_root() .. '/' .. id .. '/' .. safe_name(file.name or id)
end

local function copy_ready(path)
  if not path or vim.fn.filereadable(path) ~= 1 then
    return false
  end
  local stat = vim.loop.fs_stat(path)
  return stat and stat.type == 'file' and (stat.size or 0) > 0
end

-- Fetch a hosted file into the cache so it can be shown. The same id reuses
-- the copy, and a second request while that fetch is running waits for it.
function M.ensure_preview(file, on_done)
  on_done = on_done or function() end
  lock_preview_dir(preview_root())
  local path = M.preview_path(file)
  if not path then
    path = preview_root() .. '/no-id/' .. safe_name(file and file.name or 'preview')
  elseif copy_ready(path) then
    pcall(on_done, path)
    return
  end
  local key = safe_id(file and file.id)
  if key and preview_waiters[key] then
    preview_waiters[key][#preview_waiters[key] + 1] = on_done
    return
  end
  if key then
    preview_waiters[key] = { on_done }
  end
  -- An empty or unreadable leftover must not keep the old bytes.
  if not copy_ready(path) then
    os.remove(path)
  end
  local function finish(saved)
    if not key then
      pcall(on_done, saved)
      return
    end
    local waiters = preview_waiters[key] or {}
    preview_waiters[key] = nil
    for _, cb in ipairs(waiters) do
      pcall(cb, saved)
    end
  end
  M.download(file, {
    path = path,
    quiet = true,
    on_done = finish,
  })
end

function M.download(file, opts)
  if not file then
    vim.notify('This message has no file', vim.log.levels.WARN)
    finish_download(opts, nil)
    return
  end
  if file.external then
    local link = nonempty(file.permalink) or nonempty(file.url_private) or file.name
    link = tostring(link):gsub('%?.*', '')
    vim.notify('External file, not downloaded: ' .. link, vim.log.levels.WARN)
    finish_download(opts, nil)
    return
  end
  local url = M.hosted_url(file)
  if url then
    save_download(file, url, opts)
    return
  end
  if not file.id then
    vim.notify('No Slack download link for ' .. file.name, vim.log.levels.WARN)
    finish_download(opts, nil)
    return
  end
  local job = track(file, opts)
  if not job then
    return
  end
  job.status = 'resolving'
  paint()
  require('nvim-slack.api.files').info(file.id, function(info, error)
    if job.settled then
      return
    end
    if not info then
      fail_job(job, 'Failed to fetch file: ' .. tostring(error))
      return
    end
    local fetched = M.list({ files = { info } })[1]
    local fetched_url = fetched and M.hosted_url(fetched)
    if not fetched_url then
      fail_job(job, 'No Slack download link for ' .. (fetched and fetched.name or file.name))
      return
    end
    if fetched.name and fetched.name ~= job.name and not (opts and opts.path) then
      reserved[job.path] = nil
      local dir = opts and opts.dir or download_dir()
      local path = unique_path(dir, safe_name(fetched.name))
      reserved[path] = true
      job.name = fetched.name
      job.path = path
      job.part = path .. '.part'
      job.where = display_path(path)
    elseif fetched.name then
      job.name = fetched.name
    end
    job.total = tonumber(fetched.size) or job.total
    begin_curl(job, fetched_url)
  end)
end

return M
