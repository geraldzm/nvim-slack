local M = {}
local config = require('nvim-slack.config')
local api = require('nvim-slack.api')

-- Local state
local state = {
  connected = false,
  api = nil,
  config = nil,
  workspace = nil,
}

-- Setup function to initialize the plugin with user config
function M.setup(opts)
  state.config = config.setup(opts)

  -- Initialize submodules
  require('nvim-slack.api').setup(state.config)

  -- Load debug module in development
  require('nvim-slack.debug')
end

-- Connect to Slack workspace. on_done runs when auth.test finishes, including
-- when curl returns in this same call, so callers do not sleep for a timer.
function M.connect(on_done)
  if state.connected then
    vim.notify('Already connected to Slack', vim.log.levels.INFO)
    if on_done then
      on_done(true)
    end
    return
  end

  local first = config.get_workspaces()[1]
  local token = first and first.token or nil

  if not token then
    vim.notify('No Slack token configured. Please set token in setup() or use :SlackAuth', vim.log.levels.ERROR)
    if on_done then
      on_done(false, 'No Slack token configured')
    end
    return
  end

  api.connect(token, function(success, error)
    if success then
      state.connected = true
      state.api = api
    elseif not on_done then
      vim.notify('Failed to connect to Slack: ' .. (error or 'Unknown error'), vim.log.levels.ERROR)
    end
    if on_done then
      on_done(success, error)
    end
  end, { label = first and first.label or nil })
end

-- Disconnect from Slack
function M.disconnect()
  if not state.connected then
    vim.notify('Not connected to Slack', vim.log.levels.INFO)
    return
  end

  if state.api then
    require('nvim-slack.api').disconnect()
  end

  state.connected = false
  state.api = nil
  vim.notify('Disconnected from Slack', vim.log.levels.INFO)
end

-- Show connection status
function M.status()
  if state.connected then
    vim.notify('Connected to Slack', vim.log.levels.INFO)
    if state.workspace then
      vim.notify('Workspace: ' .. state.workspace, vim.log.levels.INFO)
    end
  else
    vim.notify('Not connected to Slack', vim.log.levels.WARN)
  end
end

-- Open Slack buffer
function M.open()
  local function show()
    require('nvim-slack.ui.buffer').open()
  end

  if state.connected then
    show()
    return
  end

  M.connect(function(success)
    if success then
      show()
    else
      vim.notify('Failed to connect to Slack. Check your token configuration.', vim.log.levels.ERROR)
    end
  end)
end

-- Get current state (for debugging and other modules)
function M.get_state()
  return state
end

return M
