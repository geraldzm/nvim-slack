local M = {}
local api = require('nvim-slack.api')

-- Share clipboard images in one message. Slack's external upload is three
-- steps: ask for an upload URL, POST the bytes there, then complete into the
-- channel or thread. The comment is the typed text. No second postMessage.
function M.upload(channel_id, comment, images, callback, options)
  options = options or {}
  local utils = require('nvim-slack.utils')
  local ready = {}
  for _, image in ipairs(images or {}) do
    local info, err
    api.api_request('files.getUploadURLExternal', {
      filename = image.filename,
      length = #image.bytes,
    }, function(data, error)
      info, err = data, error
    end)
    if not info or type(info.upload_url) ~= 'string' or type(info.file_id) ~= 'string' then
      callback(nil, err or 'Upload failed')
      return
    end
    local posted, post_err = utils.post_binary(info.upload_url, image.bytes)
    if not posted then
      callback(nil, post_err or 'Upload failed')
      return
    end
    ready[#ready + 1] = { id = info.file_id, title = image.filename }
  end

  local params = {
    files = vim.json.encode(ready),
    channel_id = channel_id,
  }
  if type(comment) == 'string' and comment ~= '' then
    params.initial_comment = comment
  end
  if options.thread_ts then
    params.thread_ts = options.thread_ts
  end
  api.api_request('files.completeUploadExternal', params, function(data, error)
    if error then
      callback(nil, error)
      return
    end
    callback(data)
  end)
end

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
