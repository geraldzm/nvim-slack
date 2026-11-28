local M = {}
local api = require('nvim-slack.api')

-- Share clipboard images in one message. Slack's external upload is three
-- steps: ask for an upload URL, POST the bytes there, then complete into the
-- channel or thread. The comment is the typed text. No second postMessage.
function M.upload(channel_id, comment, images, callback, options)
  options = options or {}
  local utils = require('nvim-slack.utils')
  local list = images or {}
  local ready = {}
  local index = 1
  local reported = false
  local function finish(data, err)
    if reported then
      return
    end
    reported = true
    if err then
      callback(nil, err)
      return
    end
    callback(data)
  end
  local function complete()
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
        finish(nil, error)
        return
      end
      finish(data)
    end, { detached = true })
  end
  local function next_image()
    local image = list[index]
    if not image then
      complete()
      return
    end
    api.api_request('files.getUploadURLExternal', {
      filename = image.filename,
      length = #image.bytes,
    }, function(info, err)
      if reported then
        return
      end
      if not info or type(info.upload_url) ~= 'string' or type(info.file_id) ~= 'string' then
        finish(nil, err or 'Upload failed')
        return
      end
      local at = index
      utils.post_binary_async(info.upload_url, image.bytes, function(ok, post_err)
        if reported then
          return
        end
        if not ok then
          finish(nil, post_err or 'Upload failed')
          return
        end
        ready[#ready + 1] = { id = info.file_id, title = image.filename }
        index = index + 1
        next_image()
      end, function(sent)
        if options.on_progress then
          options.on_progress(at, sent)
        end
      end)
    end, { detached = true })
  end
  if #list == 0 then
    finish(nil, 'Nothing to upload')
    return
  end
  next_image()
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
