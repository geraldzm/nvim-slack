local M = {}
local api = require('nvim-slack.api')

-- Search messages the signed-in user can read. Slack does the matching.
-- An empty query is not sent: search.messages rejects it.
function M.messages(query, callback)
  query = vim.trim(tostring(query or ''))
  if query == '' then
    callback({})
    return
  end

  api.api_request('search.messages', {
    query = query,
    count = 20,
    sort = 'timestamp',
    sort_dir = 'desc',
  }, function(data, err)
    if err then
      callback(nil, err)
      return
    end

    local messages = type(data) == 'table' and data.messages or nil
    local matches = type(messages) == 'table' and messages.matches or {}
    callback(matches)
  end)
end

return M
