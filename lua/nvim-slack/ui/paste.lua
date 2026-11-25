local M = {}

-- Pasted images for the open draft. The number only goes back to 1 after a
-- successful send, so deleting a token does not reuse its number.
local next_n = 0
local images = {}

local IMAGE_TYPES = { 'image/png', 'image/jpeg', 'image/gif', 'image/webp' }
local EXT = {
  ['image/png'] = 'png',
  ['image/jpeg'] = 'jpg',
  ['image/gif'] = 'gif',
  ['image/webp'] = 'webp',
}

local function run(cmd)
  if not vim.system then
    return '', 1
  end
  local result = vim.system(cmd, { text = false }):wait()
  local out = result.stdout
  if type(out) ~= 'string' then
    out = ''
  end
  return out, result.code or 1
end

local function has_type(list, mime)
  for line in tostring(list):gmatch('[^\r\n]+') do
    if line == mime or line:sub(1, #mime) == mime then
      return true
    end
  end
  return false
end

local function text_result(bytes, code)
  if code ~= 0 or type(bytes) ~= 'string' or bytes == '' then
    return nil
  end
  local text = bytes:gsub('\r\n$', ''):gsub('\n$', '')
  if text == '' then
    return nil
  end
  return { kind = 'text', text = text }
end

local function image_result(bytes, code, mime)
  if code ~= 0 or type(bytes) ~= 'string' or bytes == '' then
    return nil
  end
  return { kind = 'image', bytes = bytes, mime = mime }
end

local function read_wl()
  local types, code = run({ 'wl-paste', '--list-types' })
  if code ~= 0 then
    return nil
  end
  for _, mime in ipairs(IMAGE_TYPES) do
    if has_type(types, mime) then
      local bytes, status = run({ 'wl-paste', '--no-newline', '-t', mime })
      local image = image_result(bytes, status, mime)
      if image then
        return image
      end
    end
  end
  local bytes, status = run({ 'wl-paste', '--no-newline', '-t', 'text/plain' })
  local text = text_result(bytes, status)
  if text then
    return text
  end
  bytes, status = run({ 'wl-paste', '--no-newline' })
  return text_result(bytes, status)
end

local function read_xclip()
  local types, code = run({ 'xclip', '-selection', 'clipboard', '-t', 'TARGETS', '-o' })
  if code ~= 0 then
    return nil
  end
  for _, mime in ipairs(IMAGE_TYPES) do
    if has_type(types, mime) then
      local bytes, status = run({ 'xclip', '-selection', 'clipboard', '-t', mime, '-o' })
      local image = image_result(bytes, status, mime)
      if image then
        return image
      end
    end
  end
  local bytes, status = run({ 'xclip', '-selection', 'clipboard', '-o' })
  return text_result(bytes, status)
end

-- Image first. wl-paste on Wayland, xclip on X11. Neither tool means no paste.
function M.read_clipboard()
  local wayland = os.getenv('WAYLAND_DISPLAY')
  local display = os.getenv('DISPLAY')
  if wayland and wayland ~= '' and vim.fn.executable('wl-paste') == 1 then
    return read_wl()
  end
  if display and display ~= '' and vim.fn.executable('xclip') == 1 then
    return read_xclip()
  end
  if vim.fn.executable('wl-paste') == 1 then
    return read_wl()
  end
  if vim.fn.executable('xclip') == 1 then
    return read_xclip()
  end
  return nil
end

function M.reset()
  next_n = 0
  images = {}
end

-- Text to insert for this paste, or '' when the clipboard has nothing.
-- An image is remembered under the token this returns.
function M.take()
  local clip = M.read_clipboard()
  if not clip then
    return ''
  end
  if clip.kind == 'text' then
    return clip.text
  end
  if clip.kind ~= 'image' then
    return ''
  end
  next_n = next_n + 1
  local n = next_n
  local ext = EXT[clip.mime] or 'png'
  images[n] = {
    bytes = clip.bytes,
    filename = 'image-' .. n .. '.' .. ext,
  }
  return '[Image #' .. n .. ']'
end

-- Drop tokens that still name a pasted image. The typed words stay.
-- Images whose token was deleted are left out. Only spaces and tabs around a
-- token collapse. The letters on either side stay, including a one-letter
-- word between two tokens, and a line break beside a token stays.
function M.outgoing(text)
  local list = {}
  local seen = {}
  local stripped = tostring(text or ''):gsub('%[Image #(%d+)%]', function(num)
    local n = tonumber(num)
    local image = n and images[n] or nil
    if not image then
      return '[Image #' .. num .. ']'
    end
    if not seen[n] then
      seen[n] = true
      list[#list + 1] = image
    end
    return '\0'
  end)
  -- Peek at the bytes beside each token. The match is only the token and its
  -- horizontal padding, so a short word between two tokens is not consumed.
  stripped = stripped:gsub('()([ \t]*%z[ \t%z]*)()', function(at, _, after)
    local prev = at > 1 and stripped:sub(at - 1, at - 1) or ''
    local nxt = stripped:sub(after, after)
    if prev ~= '' and prev ~= '\n' and prev ~= '\r' and nxt ~= '' and nxt ~= '\n' and nxt ~= '\r' then
      return ' '
    end
    return ''
  end)
  return vim.trim(stripped), list
end

return M
