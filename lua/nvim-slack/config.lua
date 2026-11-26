local M = {}

-- Default configuration
local defaults = {
  -- Authentication
  token = nil, -- Slack user token (xoxp-...)

  -- API settings
  api = {
    debug = false,
    request_timeout = 5000, -- ms
  },

  -- UI Settings
  ui = {
    width = 80,
    height = 30,
    position = 'center',
    channel_width = 20,
    show_timestamps = true,
    date_format = '%d/%m/%y %H:%M',
    highlight_mentions = true,
    -- Spaces before the time. The number column already leaves one space.
    -- A thread's first line still starts with ●.
    header_indent = 0,
    -- Spaces before the message text, a file, a reaction, and the reply count.
    message_indent = 2,
  },

  -- Behavior
  auto_mark_read = true,
  show_typing_indicator = true,
  max_message_length = 4000,

  -- Performance
  cache_messages = 100,
  sync_interval = 2,      -- seconds (how often to poll for updates)
  request_timeout = 5000, -- ms

  -- Keymaps
  keymaps = {
    send_message = '<CR>',
    cancel_message = '<Esc>',
    navigate_up = 'k',
    navigate_down = 'j',
    navigate_channels = 'h',
    navigate_messages = 'l',
    refresh = '<C-r>',
    quit = 'q',
  }
}

-- Current configuration
local config = {}

-- A spacing count is a whole number of spaces. Anything else keeps the default.
local function spacing_count(value, fallback)
  if type(value) ~= 'number' or value ~= value or value < 0 or value == math.huge then
    return fallback
  end
  local n = math.floor(value)
  if n > 64 then
    return 64
  end
  return n
end

-- Merge user config with defaults
local function merge_config(user_opts)
  local merged = vim.tbl_deep_extend('force', defaults, user_opts or {})
  merged.ui = merged.ui or {}
  merged.ui.header_indent = spacing_count(merged.ui.header_indent, defaults.ui.header_indent)
  merged.ui.message_indent = spacing_count(merged.ui.message_indent, defaults.ui.message_indent)

  -- Validate token
  if merged.token and not merged.token:match('^xoxp%-') then
    vim.notify('Warning: Token should be a user token starting with "xoxp-"', vim.log.levels.WARN)
  end

  return merged
end

-- Setup configuration
function M.setup(opts)
  config = merge_config(opts)
  return config
end

-- Get current configuration
function M.get()
  return config
end

-- Spaces before the time, and spaces before each message line.
-- Missing or invalid values use the default layout: 0 and 2.
function M.indents()
  local ui = type(config.ui) == 'table' and config.ui or {}
  return spacing_count(ui.header_indent, 0), spacing_count(ui.message_indent, 2)
end

-- Get specific config value
function M.get_value(path)
  local value = config
  for key in path:gmatch('[^.]+') do
    value = value[key]
    if value == nil then
      return nil
    end
  end
  return value
end

-- One workspace per line: an xoxp- token, then an optional label.
-- Blank lines and # comments are skipped. The first token starts Slack.
local function parse_workspace_line(line)
  local text = vim.trim(line or '')
  if text == '' or text:sub(1, 1) == '#' then
    return nil
  end
  local token, label = text:match('^(xoxp%-%S+)%s*(.*)$')
  if not token then
    return nil
  end
  label = vim.trim(label or '')
  if label == '' then
    label = nil
  end
  return { token = token, label = label }
end

local function token_file_path()
  if type(config.token_file) == 'string' and config.token_file ~= '' then
    return vim.fn.expand(config.token_file)
  end
  local env_path = os.getenv('NVIM_SLACK_TOKEN_FILE')
  if type(env_path) == 'string' and env_path ~= '' then
    return vim.fn.expand(env_path)
  end
  return vim.fn.expand('~/.config/nvim/slack-token')
end

local function workspaces_from_file()
  local path = token_file_path()
  if vim.fn.filereadable(path) ~= 1 then
    return {}
  end
  local workspaces = {}
  for _, line in ipairs(vim.fn.readfile(path)) do
    local workspace = parse_workspace_line(line)
    if workspace then
      workspaces[#workspaces + 1] = workspace
    end
  end
  return workspaces
end

-- Configured workspaces. setup({ token }) and SLACK_APP_TOKEN are each one
-- workspace and are used instead of the token file.
function M.get_workspaces()
  if config.token then
    return { { token = config.token, label = nil } }
  end

  local env_token = os.getenv('SLACK_APP_TOKEN')
  if env_token then
    return { { token = env_token, label = nil } }
  end

  return workspaces_from_file()
end

-- Token Slack connects with at startup: the first configured workspace.
function M.get_token()
  local first = M.get_workspaces()[1]
  if not first then
    return nil
  end
  return first.token
end

-- Update configuration value
function M.update(key, value)
  config[key] = value
end

-- Validate configuration
function M.validate()
  local ok = true
  local errors = {}

  if not M.get_token() then
    ok = false
    table.insert(errors, 'No Slack token configured')
  end

  if config.api and config.api.request_timeout and config.api.request_timeout < 1000 then
    ok = false
    table.insert(errors, 'API request timeout should be at least 1000ms')
  end

  return ok, errors
end

return M
