local M = {}
local api = require('nvim-slack.api')

-- One file's metadata. History often includes this already. A message that
-- only carries a file id needs this call before it can be downloaded.
function M.info(file_id, callback)
  api.api_request('files.info', {
    file = file_id,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    callback(data.file)
  end)
end

return M
