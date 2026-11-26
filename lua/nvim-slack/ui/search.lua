local M = {}

-- The history fallback owns the single async curl. The thread index uses its
-- own detached curls, so the two do not cancel each other. This generation is
-- bumped when a search opens or a hit is chosen, so a closed picker does not
-- start another request or paint over the next one.
local scan_generation = 0
local scan_owns_job = false

local function cancel_history_scan()
  scan_generation = scan_generation + 1
  if not scan_owns_job then
    return
  end
  scan_owns_job = false
  require('nvim-slack.utils').curl_async_stop()
end

local function chat_label(match)
  local channel = type(match.channel) == 'table' and match.channel or {}
  local name = channel.name
  if type(name) ~= 'string' or name == '' then
    name = channel.id or 'chat'
  end
  if not channel.is_im and not channel.is_mpim and name:sub(1, 1) ~= '#' then
    name = '#' .. name
  end
  return name
end

local function entry_maker(match)
  local text = tostring(match.text or ''):gsub('%s+', ' ')
  local label = chat_label(match) .. '  ' .. text
  return {
    value = match,
    display = label,
    ordinal = label,
  }
end

local function finder_for(finders, matches)
  return finders.new_table({
    results = matches or {},
    entry_maker = entry_maker,
  })
end

local function text_matches(text, prompt)
  local hay = tostring(text or ''):lower()
  local matched = false
  for word in tostring(prompt or ''):gmatch('%S+') do
    matched = true
    if not hay:find(word:lower(), 1, true) then
      return false
    end
  end
  return matched
end

-- Joins and other housekeeping are not messages. A shared file and a thread
-- broadcast are.
local function searchable(msg)
  if type(msg) ~= 'table' then
    return false
  end
  if msg.ts == nil or tostring(msg.ts) == '' then
    return false
  end
  if type(msg.type) == 'string' and msg.type ~= '' and msg.type ~= 'message' then
    return false
  end
  if type(msg.text) ~= 'string' or msg.text == '' then
    return false
  end
  local subtype = msg.subtype
  if type(subtype) ~= 'string' or subtype == '' then
    return true
  end
  return subtype == 'file_share' or subtype == 'thread_broadcast'
end

local function channel_name(channel)
  local name = channel.name
  if type(name) == 'string' and name ~= '' then
    return name
  end
  if not channel.is_im and not channel.is_mpim then
    return name
  end
  local user_id = channel.user
  if type(user_id) ~= 'string' or user_id == '' then
    return name
  end
  local users = require('nvim-slack.api.users')
  if not users.is_cached(user_id) then
    return name
  end
  local display = users.get_display_name(user_id)
  if type(display) == 'string' and display ~= '' and display ~= user_id then
    return display
  end
  return name
end

local function match_from(channel, msg)
  if not searchable(msg) then
    return nil
  end
  return {
    type = 'message',
    user = msg.user,
    text = msg.text,
    ts = tostring(msg.ts),
    thread_ts = msg.thread_ts and tostring(msg.thread_ts) or nil,
    channel = {
      id = channel.id,
      name = channel_name(channel),
      is_im = channel.is_im,
      is_mpim = channel.is_mpim,
      is_channel = channel.is_channel,
      user = channel.user,
    },
  }
end

local function listed_channels()
  local list = {}
  local state = require('nvim-slack.ui.buffer').get_state()
  for _, channel in ipairs(state.channels or {}) do
    if type(channel) == 'table' and type(channel.id) == 'string' and channel.id ~= '' then
      list[#list + 1] = {
        id = channel.id,
        name = channel.name,
        is_im = channel.is_im,
        is_mpim = channel.is_mpim,
        is_channel = channel.is_channel,
        user = channel.user,
      }
    end
  end
  return list
end

local function newest_matches(rows, prompt)
  local hits = {}
  for _, row in ipairs(rows) do
    if text_matches(row.text, prompt) then
      hits[#hits + 1] = row
    end
  end
  table.sort(hits, function(a, b)
    return (tonumber(a.ts) or 0) > (tonumber(b.ts) or 0)
  end)
  local cap = 20
  if #hits > cap then
    local trimmed = {}
    for i = 1, cap do
      trimmed[i] = hits[i]
    end
    hits = trimmed
  end
  return hits
end

-- Telescope's own picker. The prompt is the Slack query. Enter opens the chat.
-- A token without search scope still lists matches from the channels on screen.
function M.open()
  local ok = pcall(require, 'telescope')
  if not ok then
    vim.notify('Telescope is required to search messages', vim.log.levels.WARN)
    return
  end

  cancel_history_scan()
  local generation = scan_generation

  local pickers = require('telescope.pickers')
  local finders = require('telescope.finders')
  local sorters = require('telescope.sorters')
  local actions = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local search = require('nvim-slack.api.search')

  local source = 'slack'
  local rows = {}
  local prompt_now = ''
  local scan_started = false
  local picker

  local function push_finder()
    if generation ~= scan_generation or not picker then
      return
    end
    local finder = finder_for(finders, newest_matches(rows, prompt_now))
    pcall(function()
      picker:refresh(finder, { reset_prompt = false })
    end)
  end

  local function start_scan()
    if scan_started or generation ~= scan_generation then
      return
    end
    scan_started = true
    local channels = listed_channels()
    local index = 0
    local readable = 0

    local function pump()
      if generation ~= scan_generation then
        return
      end
      index = index + 1
      local channel = channels[index]
      if not channel then
        if readable == 0 then
          vim.notify('Search failed: missing_scope', vim.log.levels.ERROR)
        end
        push_finder()
        return
      end
      scan_owns_job = true
      require('nvim-slack.api.conversations').history(channel.id, function(messages, err)
        scan_owns_job = false
        if generation ~= scan_generation then
          return
        end
        if messages then
          readable = readable + 1
          local added = false
          for _, msg in ipairs(messages) do
            local row = match_from(channel, msg)
            if row then
              rows[#rows + 1] = row
              added = true
            end
          end
          if added then
            push_finder()
          end
          vim.schedule(pump)
          return
        end
        -- jobstop and a dead curl mean another scan owns the job now.
        local reason = tostring(err or '')
        if reason:find('curl failed', 1, true) or reason:find('Failed to connect', 1, true) then
          return
        end
        vim.schedule(pump)
      end, { limit = 100, async = true })
    end

    pump()
  end

  local function run_query(prompt)
    prompt = vim.trim(tostring(prompt or ''))
    prompt_now = prompt
    if prompt == '' then
      return finder_for(finders, {})
    end
    if source == 'history' then
      return finder_for(finders, newest_matches(rows, prompt))
    end
    local found, failed
    search.messages(prompt, function(matches, err)
      if err then
        failed = err
        return
      end
      found = matches or {}
    end)
    if tostring(failed) == 'missing_scope' and #listed_channels() > 0 then
      source = 'history'
      start_scan()
      return finder_for(finders, newest_matches(rows, prompt))
    end
    if failed then
      vim.notify('Search failed: ' .. tostring(failed), vim.log.levels.ERROR)
      return nil
    end
    return finder_for(finders, found or {})
  end

  picker = pickers.new({}, {
    prompt_title = 'Slack messages',
    finder = finder_for(finders, {}),
    -- Slack already chose these hits. The fuzzy sorter drops a hit whose text
    -- does not contain the prompt characters in order. History hits are filtered
    -- the same way before they reach the picker.
    sorter = sorters.empty(),
    previewer = false,
    attach_mappings = function(prompt_bufnr, map)
      local function choose()
        cancel_history_scan()
        local entry = action_state.get_selected_entry()
        actions.close(prompt_bufnr)
        local match = entry and entry.value
        if type(match) == 'table' then
          require('nvim-slack.ui.buffer').open_search_hit(match)
        end
      end
      actions.select_default:replace(choose)
      if type(map) == 'function' then
        local function dismiss()
          cancel_history_scan()
          actions.close(prompt_bufnr)
        end
        map('n', '<Esc>', dismiss)
        map('i', '<Esc>', dismiss)
        map('n', '<C-c>', dismiss)
        map('i', '<C-c>', dismiss)
      end
      return true
    end,
    on_input_filter_cb = function(prompt)
      local finder = run_query(prompt)
      if not finder then
        return
      end
      return { updated_finder = finder }
    end,
  })
  picker:find()
end

return M
