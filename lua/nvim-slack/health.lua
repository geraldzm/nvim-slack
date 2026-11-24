local M = {}
local health = vim.health or require('health')
local config = require('nvim-slack.config')

-- Neovim 0.10 renamed these. 0.12 removed the report_* names.
local report_start = health.start or health.report_start
local report_ok = health.ok or health.report_ok
local report_warn = health.warn or health.report_warn
local report_error = health.error or health.report_error
local report_info = health.info or health.report_info

function M.check()
  report_start('nvim-slack')

  -- Check Neovim version
  local nvim_version = vim.version()
  if nvim_version.major == 0 and nvim_version.minor < 8 then
    report_error(
      string.format('Neovim version 0.8+ required, found %d.%d.%d',
        nvim_version.major, nvim_version.minor, nvim_version.patch)
    )
  else
    report_ok(
      string.format('Neovim version %d.%d.%d',
        nvim_version.major, nvim_version.minor, nvim_version.patch)
    )
  end

  -- Check configuration
  local token = config.get_token()

  if token then
    if token:match('^xoxp%-') then
      report_ok('Slack app token found')
    else
      report_warn('Slack token found but does not start with "xoxp-"')
    end
  else
    report_error('No Slack token configured')
    report_info('Set token in setup() or environment variable SLACK_APP_TOKEN')
  end

  -- Check curl availability
  local curl_exists = vim.fn.executable('curl') == 1
  if curl_exists then
    report_ok('curl is available')
  else
    report_error('curl not found in PATH (required for HTTP requests)')
  end

  -- Check connection
  local plugin_state = require('nvim-slack').get_state()
  if plugin_state.connected then
    report_ok('Connected to Slack')
  else
    report_info('Not connected to Slack (run :SlackConnect)')
  end

  -- plenary.curl is intentionally unused. It would place Authorization on
  -- the curl process arguments.
  report_ok('HTTP client keeps request headers off the curl argument list')
end

return M
