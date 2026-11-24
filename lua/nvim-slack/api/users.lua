local M = {}
local api = require('nvim-slack.api')

-- Local cache for user data
local user_cache = {}
local pending = {}
local failed = {}
local list_loaded = false
local cache_listener = nil
local notify_pending = false

local function notify_cache()
  if notify_pending or not cache_listener then
    return
  end
  notify_pending = true
  vim.schedule(function()
    notify_pending = false
    if cache_listener then
      cache_listener()
    end
  end)
end

-- One listener. The sidebar re-renders when names arrive, so the first paint
-- does not stay on raw user ids until the next keypress.
function M.set_cache_listener(fn)
  cache_listener = fn
end

function M.is_cached(user_id)
  return user_cache[user_id] ~= nil
end

function M.is_failed(user_id)
  return failed[user_id] == true
end

function M.is_loaded()
  return list_loaded
end

-- Get user info
function M.info(user_id, callback)
  if user_cache[user_id] then
    callback(user_cache[user_id])
    return
  end
  if failed[user_id] then
    callback(nil, 'user lookup failed')
    return
  end
  if pending[user_id] then
    table.insert(pending[user_id], callback)
    return
  end

  pending[user_id] = { callback }
  api.api_request('users.info', {
    user = user_id,
  }, function(data, error)
    local waiters = pending[user_id] or {}
    pending[user_id] = nil
    if error or not data or not data.user then
      failed[user_id] = true
      for _, waiter in ipairs(waiters) do
        waiter(nil, error or 'user lookup failed')
      end
      notify_cache()
      return
    end

    user_cache[data.user.id or user_id] = data.user
    notify_cache()
    for _, waiter in ipairs(waiters) do
      waiter(data.user)
    end
  end)
end

-- List all users
function M.list(callback)
  api.api_request('users.list', {
    limit = 1000,
  }, function(data, error)
    if error then
      callback(nil, error)
      return
    end

    -- Cache all users. A later sidebar draw reads this instead of the user id.
    if data.members then
      for _, user in ipairs(data.members) do
        user_cache[user.id] = user
        failed[user.id] = nil
      end
    end
    list_loaded = true
    notify_cache()

    callback(data.members or {})
  end)
end

-- Clean username by removing invisible Unicode characters
local function clean_username(name)
  if not name then return name end

  -- Remove zero-width spaces and other problematic characters
  -- Use byte patterns for UTF-8 sequences
  name = name:gsub('\226\128\139', '') -- Zero-width space (U+200B)
  name = name:gsub('\226\128\140', '') -- Zero-width non-joiner (U+200C)
  name = name:gsub('\226\128\141', '') -- Zero-width joiner (U+200D)
  name = name:gsub('\239\187\191', '') -- Zero-width no-break space/BOM (U+FEFF)

  -- Remove any other control characters or weird spacing
  name = name:gsub('[\1-\31]', '') -- ASCII control characters
  name = name:gsub('\194\173', '') -- Soft hyphen (U+00AD)

  return name
end

local function profile_of(user)
  if type(user.profile) == 'table' then
    return user.profile
  end
  return {}
end

local function nonempty(value)
  return type(value) == 'string' and value ~= '' and value or nil
end

-- Full name is not unique. Always keep the Slack handle or the user id.
local function format_display(user, user_id)
  local profile = profile_of(user)
  local handle = nonempty(user.name) or user_id
  local full = nonempty(profile.display_name)
      or nonempty(user.display_name)
      or nonempty(user.real_name)
      or nonempty(profile.real_name)
  if full and full ~= handle then
    return clean_username(full) .. ' (' .. clean_username(handle) .. ')'
  end
  return clean_username(handle)
end

-- Cache only. HTTP lookup from here is synchronous, so a sidebar render used
-- to request every direct message, ignore the filled cache, and show user ids
-- until the next keypress.
function M.get_display_name(user_id)
  local user = user_cache[user_id]
  if not user then
    return user_id
  end
  return format_display(user, user_id)
end

-- What Slack shows inside an @mention: display name, then handle, then real name.
-- Sidebar group title. Display name, then real name, then handle.
-- Not "Full (handle)": Slack's own group label has no handle suffix.
function M.person_name(user_id)
  local user = user_cache[user_id]
  if not user then
    return nil
  end
  local profile = profile_of(user)
  local label = nonempty(profile.display_name)
      or nonempty(user.display_name)
      or nonempty(user.real_name)
      or nonempty(profile.real_name)
      or nonempty(user.name)
  if not label then
    return nil
  end
  return clean_username(label)
end

function M.find_id_by_handle(handle)
  if type(handle) ~= 'string' or handle == '' then
    return nil
  end
  local want = handle:lower()
  for id, user in pairs(user_cache) do
    if type(user.name) == 'string' and user.name:lower() == want then
      return id
    end
  end
end

function M.mention_label(user_id)
  local user = user_cache[user_id]
  if not user then
    return nil
  end
  local profile = profile_of(user)
  local label = nonempty(profile.display_name)
      or nonempty(user.display_name)
      or nonempty(user.name)
      or nonempty(user.real_name)
      or nonempty(profile.real_name)
  if not label then
    return nil
  end
  return clean_username(label)
end

-- Get a shorter name for compact display (username preferred over real name)
function M.get_username(user_id)
  local user = user_cache[user_id]
  if not user then
    return user_id
  end
  local profile = profile_of(user)
  local username = nonempty(user.name)
      or nonempty(profile.display_name)
      or nonempty(user.display_name)
      or nonempty(user.real_name)
      or user_id
  return clean_username(username)
end

-- People the composer can mention. Specials are first, then display name.
function M.mention_candidates()
  local items = {
    { id = '!here', label = 'here', handle = 'here', menu = 'notify the channel' },
    { id = '!channel', label = 'channel', handle = 'channel', menu = 'notify the channel' },
    { id = '!everyone', label = 'everyone', handle = 'everyone', menu = 'notify everyone' },
  }
  for id, user in pairs(user_cache) do
    if user.deleted ~= true then
      local label = M.mention_label(id)
      local handle = clean_username(nonempty(user.name) or id)
      if label and handle then
        local menu = handle
        if label:lower() == handle:lower() then
          local profile = profile_of(user)
          local real = nonempty(user.real_name) or nonempty(profile.real_name)
          menu = real and clean_username(real) or handle
        end
        table.insert(items, {
          id = id,
          label = label,
          handle = handle,
          menu = menu,
        })
      end
    end
  end
  table.sort(items, function(a, b)
    local a_special = a.id:sub(1, 1) == '!'
    local b_special = b.id:sub(1, 1) == '!'
    if a_special ~= b_special then
      return a_special
    end
    return a.label:lower() < b.label:lower()
  end)
  return items
end

-- Map a typed @name to one Slack id. Ambiguous names stay unresolved.
-- @here, @channel, and @everyone always win over a person with that handle.
function M.mention_index()
  local by_key = {}
  local function put(key, id)
    local existing = by_key[key]
    if existing == nil or existing == id then
      by_key[key] = id
    else
      by_key[key] = false
    end
  end
  local candidates = M.mention_candidates()
  for _, candidate in ipairs(candidates) do
    if candidate.id:sub(1, 1) ~= '!' then
      put(candidate.handle:lower(), candidate.id)
      if not candidate.label:match('%s') then
        put(candidate.label:lower(), candidate.id)
      end
    end
  end
  for _, candidate in ipairs(candidates) do
    if candidate.id:sub(1, 1) == '!' then
      by_key[candidate.label:lower()] = candidate.id
    end
  end
  return by_key
end

function M.resolve_mention(query)
  if type(query) ~= 'string' or query == '' then
    return nil
  end
  local id = M.mention_index()[query:lower()]
  if id == nil or id == false then
    return nil
  end
  return id
end

-- Clear user cache
function M.clear_cache()
  user_cache = {}
  pending = {}
  failed = {}
  list_loaded = false
end

-- Batch fetch users and populate cache
function M.populate_cache(callback)
  M.list(function(_, error)
    if error then
      if callback then callback(false, error) end
      return
    end

    if callback then callback(true) end
  end)
end

return M
