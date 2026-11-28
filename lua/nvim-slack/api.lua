local M = {}
local utils = require('nvim-slack.utils')

-- Local state
local state = {
  connected = false,
  config = nil,
}

-- Setup api module
function M.setup(cfg)
  state.config = cfg
end

-- Connect to Slack (using Web API for user tokens).
-- opts.label is the name from the token file. It is kept only after auth.test
-- succeeds, so a failed switch does not replace the workspace on screen.
function M.connect(token, callback, opts)
  -- Verify token by making a test API call
  utils.curl({
    url = 'https://slack.com/api/auth.test',
    method = 'POST',
    headers = {
      ['Authorization'] = 'Bearer ' .. token,
      ['Content-Type'] = 'application/x-www-form-urlencoded',
    },
    data = '',
    callback = function(response)
      if response.error then
        callback(false, 'Network error: ' .. response.error)
        return
      end

      if response.status ~= 200 then
        callback(false, 'HTTP error: ' .. response.status .. ' - ' .. (response.body or ''))
        return
      end

      local ok, data = pcall(vim.json.decode, response.body)
      if not ok then
        callback(false, 'Failed to parse response: ' .. data)
        return
      end

      if not data.ok then
        callback(false, 'Slack API error: ' .. (data.error or 'Unknown error'))
        return
      end

      -- Store user info
      state.user_id = data.user_id
      state.team_id = data.team_id
      state.user = data.user
      state.team = data.team
      local workspace_url = data.url
      if type(workspace_url) ~= 'string' or not workspace_url:match('^https://[^/%s]+/?$') then
        workspace_url = nil
      end
      state.workspace_url = workspace_url

      -- Keep the token that just authenticated. setup().token stays nil when
      -- the token comes from SLACK_APP_TOKEN or ~/.config/nvim/slack-token.
      state.token = token
      local label = opts and opts.label
      if type(label) ~= 'string' or label == '' then
        label = nil
      end
      state.workspace_label = label

      -- Mark as connected (we'll use polling for updates)
      state.connected = true
      callback(true)
    end,
  })
end

-- Disconnect from Slack
function M.disconnect()
  state.connected = false
  state.token = nil
  state.workspace_label = nil
  state.user_id = nil
  state.team_id = nil
  state.workspace_url = nil
end

-- Make API request. options.async uses a background curl so a long scan does
-- not block window movement. Callers that omit it stay synchronous: their
-- callback runs before this function returns.
function M.api_request(method, params, callback, options)
  if not state.connected then
    callback(nil, 'Not connected')
    return
  end

  -- Build form data with proper URL encoding
  local form_data = {}
  for k, v in pairs(params or {}) do
    local encoded_value = string.gsub(tostring(v), "([^%w%-%.%_%~])", function(c)
      return string.format("%%%02X", string.byte(c))
    end)
    table.insert(form_data, k .. '=' .. encoded_value)
  end
  local data = table.concat(form_data, '&')

  local token = M.get_token()
  if not token or token == '' then
    callback(nil, 'No Slack token configured')
    return
  end

  local transport = utils.curl
  if options and options.detached then
    transport = utils.curl_detached
  elseif options and options.async then
    transport = utils.curl_async
  end
  return transport({
    url = 'https://slack.com/api/' .. method,
    method = 'POST',
    headers = {
      ['Authorization'] = 'Bearer ' .. token,
      ['Content-Type'] = 'application/x-www-form-urlencoded',
    },
    data = data,
    callback = function(response)
      if response.error then
        callback(nil, 'Network error: ' .. response.error)
        return
      end

      if response.status ~= 200 then
        callback(nil, 'HTTP error: ' .. response.status)
        return
      end

      local ok, result = pcall(vim.json.decode, response.body)
      if not ok then
        callback(nil, 'Failed to parse response')
        return
      end

      if not result.ok then
        callback(nil, result.error or 'Unknown error')
        return
      end

      callback(result)
    end,
  })
end

-- Get connection status
function M.is_connected()
  return state.connected
end

-- Bearer for the workspace that auth.test last accepted.
function M.get_token()
  if state.token and state.token ~= '' then
    return state.token
  end
  return require('nvim-slack.config').get_token()
end

-- Get user info
function M.get_user_info()
  return {
    user_id = state.user_id,
    team_id = state.team_id,
    user = state.user,
    team = state.team,
    workspace_label = state.workspace_label,
    workspace_url = state.workspace_url,
  }
end

return M
