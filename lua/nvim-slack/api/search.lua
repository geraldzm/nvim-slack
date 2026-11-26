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

-- The newest thread messages in the workspace, newest first. The caller
-- pages until it has enough distinct threads. Detached so a channel walk
-- can still run when this search is unavailable. count is Slack's maximum.
-- highlight stays off so the text has no markers.
function M.recent_threads(page, callback)
  return api.api_request('search.messages', {
    query = 'is:thread',
    count = 100,
    page = page or 1,
    sort = 'timestamp',
    sort_dir = 'desc',
    highlight = false,
  }, function(data, err)
    if err then
      callback(nil, err)
      return
    end
    local messages = type(data) == 'table' and data.messages or nil
    local matches = type(messages) == 'table' and messages.matches or {}
    local paging = type(messages) == 'table' and type(messages.paging) == 'table' and messages.paging or {}
    callback(matches, nil, {
      page = tonumber(paging.page) or page or 1,
      pages = tonumber(paging.pages) or 1,
    })
  end, { detached = true })
end

return M
