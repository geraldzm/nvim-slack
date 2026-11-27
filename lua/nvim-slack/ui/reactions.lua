-- Searchable reaction picker. E opens it on the selected message.
-- Enter adds the highlighted emoji. A reaction you already added is listed
-- first as a remove row.
local M = {}

local emoji = require('nvim-slack.emoji')

local LIST_HEIGHT = 8
local POPULAR = {
  'thumbsup', 'heart', 'joy', 'eyes', 'tada', 'fire',
  'white_check_mark', 'clap', 'thinking', 'heart_eyes', 'smile', '+1',
}

local query_win, query_buf, list_win, list_buf
local matches = {}
local cursor = 1
local target = nil
local shutting = false

local function ui()
  return require('nvim-slack.ui.buffer')
end

local function match_score(query, name)
  if query == '' then
    return 1
  end
  local q = query:lower()
  local n = name:lower()
  if n == q then
    return 5000
  end
  local at = n:find(q, 1, true)
  if at == 1 then
    return 4000 - #n
  end
  if at then
    return 3000 - at - #n
  end
  local from = 1
  local score = 1000
  for i = 1, #q do
    local found = n:find(q:sub(i, i), from, true)
    if not found then
      return nil
    end
    if found == from then
      score = score + 2
    end
    from = found + 1
  end
  return score - #n
end

local function my_reactions(message)
  local me = require('nvim-slack.api').get_user_info().user_id
  local names = {}
  if not me or not message or not message.reactions then
    return names
  end
  for _, reaction in ipairs(message.reactions) do
    if reaction.name and reaction.users then
      for _, user_id in ipairs(reaction.users) do
        if user_id == me then
          table.insert(names, reaction.name)
          break
        end
      end
    end
  end
  return names
end

local function label_for(kind, name)
  local glyph = emoji.get_emoji(name)
  if kind == 'remove' then
    return 'remove  ' .. glyph .. '  ' .. name
  end
  return glyph .. '  ' .. name
end

-- Rows for the picker. Remove rows come first. An empty query shows those,
-- then a short list of common emoji. A query searches every short name.
function M.choices(message, query)
  query = vim.trim(query or ''):gsub('^:+', ''):gsub(':+$', '')
  local remove_names = {}
  for _, name in ipairs(my_reactions(message)) do
    remove_names[name:lower()] = name
  end

  local items = {}
  local function add(kind, name, score)
    table.insert(items, {
      kind = kind,
      name = name,
      score = score,
      label = label_for(kind, name),
    })
  end

  if query == '' then
    for _, name in pairs(remove_names) do
      add('remove', name, 1000)
    end
    local rank = {}
    for i, name in ipairs(POPULAR) do
      rank[name] = #POPULAR - i
    end
    for _, name in ipairs(POPULAR) do
      if not remove_names[name:lower()] then
        add('add', name, rank[name] or 0)
      end
    end
  else
    for _, name in pairs(remove_names) do
      local score = match_score(query, name)
      if score then
        add('remove', name, score + 10000)
      end
    end
    for _, name in ipairs(emoji.names()) do
      if not remove_names[name:lower()] then
        local score = match_score(query, name)
        if score then
          add('add', name, score)
        end
      end
    end
    if query:match('^[%w_%-%+]+$') then
      local seen = false
      for _, item in ipairs(items) do
        if item.name:lower() == query:lower() then
          seen = true
          break
        end
      end
      if not seen then
        add('add', query, 0)
      end
    end
  end

  table.sort(items, function(a, b)
    local a_remove = a.kind == 'remove'
    local b_remove = b.kind == 'remove'
    if a_remove ~= b_remove then
      return a_remove
    end
    if a.score ~= b.score then
      return a.score > b.score
    end
    return a.name < b.name
  end)
  return items
end

function M.visible_labels()
  local labels = {}
  for _, item in ipairs(matches) do
    table.insert(labels, item.label)
  end
  return labels
end

local function paint()
  if not list_buf or not vim.api.nvim_buf_is_valid(list_buf) then
    return
  end
  local lines = {}
  local limit = math.min(LIST_HEIGHT, #matches)
  local start = 1
  if cursor > LIST_HEIGHT then
    start = cursor - LIST_HEIGHT + 1
  end
  for i = start, math.min(#matches, start + LIST_HEIGHT - 1) do
    table.insert(lines, matches[i].label)
  end
  if #lines == 0 then
    lines = { 'no emoji' }
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = list_buf })
  vim.api.nvim_buf_set_lines(list_buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = list_buf })
  local ns = vim.api.nvim_create_namespace('slack_reaction_pick')
  vim.api.nvim_buf_clear_namespace(list_buf, ns, 0, -1)
  local row = cursor - start
  if row >= 0 and row < #lines and matches[cursor] then
    vim.api.nvim_buf_set_extmark(list_buf, ns, row, 0, { line_hl_group = 'SlackLine' })
  end
  if limit == 0 then
    limit = 1
  end
  if list_win and vim.api.nvim_win_is_valid(list_win) then
    vim.api.nvim_win_set_height(list_win, math.max(1, math.min(LIST_HEIGHT, #lines)))
  end
end

local function set_query(text)
  local state = ui().get_state()
  matches = M.choices(target and target.message or state.selected_message, text)
  cursor = 1
  paint()
end

function M.move(delta)
  if #matches == 0 then
    return
  end
  cursor = math.max(1, math.min(#matches, cursor + delta))
  paint()
  if query_win and query_buf and vim.api.nvim_win_is_valid(query_win) then
    local line = vim.api.nvim_buf_get_lines(query_buf, 0, 1, false)[1] or ''
    vim.api.nvim_win_set_cursor(query_win, { 1, #line })
  end
end

function M.close(opts)
  if shutting then
    return
  end
  shutting = true
  opts = opts or {}
  local function drop(win)
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  drop(list_win)
  drop(query_win)
  query_win, query_buf, list_win, list_buf = nil, nil, nil, nil
  matches = {}
  target = nil
  if not opts.shutdown then
    local state = ui().get_state()
    if state.messages_win and vim.api.nvim_win_is_valid(state.messages_win) then
      pcall(vim.api.nvim_set_current_win, state.messages_win)
    end
    if vim.fn.mode() == 'i' then
      vim.cmd('stopinsert')
    end
  end
  shutting = false
end

local function refresh_open_view()
  local state = ui().get_state()
  if state.view_mode == 'thread' and state.thread_parent then
    ui().refresh_thread({ force = true })
  else
    ui().refresh_messages({ force = true })
  end
end

local function apply(kind, name, channel_id, ts)
  local reactions = require('nvim-slack.api.reactions')
  local function done(error)
    if error then
      vim.notify('Failed to ' .. kind .. ' reaction: ' .. error, vim.log.levels.ERROR)
      return
    end
    refresh_open_view()
  end
  if kind == 'remove' then
    reactions.remove(channel_id, ts, name, function(_, error)
      done(error)
    end)
    return
  end
  reactions.add(channel_id, ts, name, function(_, error)
    if error and error:match('already_reacted') then
      reactions.remove(channel_id, ts, name, function(_, error2)
        done(error2)
      end)
      return
    end
    done(error)
  end)
end

function M.accept()
  local picked = matches[cursor]
  if not picked or not target then
    return
  end
  local kind, name = picked.kind, picked.name
  local channel_id, ts = target.channel_id, target.ts
  M.close()
  apply(kind, name, channel_id, ts)
end

function M.open()
  local state = ui().get_state()
  if not state.selected_message then
    vim.notify('No message selected. Use j/k to select a message.', vim.log.levels.WARN)
    return
  end
  if not state.current_channel then
    vim.notify('No channel selected', vim.log.levels.WARN)
    return
  end
  if not state.messages_win or not vim.api.nvim_win_is_valid(state.messages_win) then
    return
  end
  if query_win and vim.api.nvim_win_is_valid(query_win) then
    vim.api.nvim_set_current_win(query_win)
    vim.cmd('startinsert')
    return
  end

  target = {
    message = state.selected_message,
    channel_id = state.current_channel.id,
    ts = state.selected_message.ts,
  }
  matches = M.choices(target.message, '')
  cursor = 1

  local anchor = state.messages_win
  local win_height = vim.api.nvim_win_get_height(anchor)
  local win_width = vim.api.nvim_win_get_width(anchor)
  local screen_row = vim.api.nvim_win_call(anchor, function()
    return vim.fn.winline()
  end)
  local screen_col = vim.api.nvim_win_call(anchor, function()
    return vim.fn.wincol()
  end)
  local cursor_row = screen_row - 1
  local col = math.max(0, screen_col - 1)
  local width = math.max(24, math.min(42, win_width - col))
  local list_h = math.max(1, math.min(LIST_HEIGHT, #matches))
  local query_row, list_row
  -- The border is drawn outside the content row. The query is one row tall,
  -- so the list starts three rows later: the query, its bottom border, and
  -- the list's top border. One row closer and that border covers the first emoji.
  local list_gap = 3
  local room_below = win_height - screen_row
  if room_below >= list_h + list_gap + 1 or cursor_row < list_h + list_gap + 1 then
    query_row = cursor_row + 1
    list_row = query_row + list_gap
  else
    list_row = math.max(list_gap + 1, cursor_row - list_h)
    query_row = list_row - list_gap
  end

  list_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = list_buf })
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = list_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = list_buf })
  list_win = vim.api.nvim_open_win(list_buf, false, {
    relative = 'win',
    win = anchor,
    width = width,
    height = list_h,
    row = list_row,
    col = col,
    focusable = false,
    style = 'minimal',
    border = 'rounded',
    zindex = 60,
  })

  query_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = query_buf })
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = query_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = query_buf })
  query_win = vim.api.nvim_open_win(query_buf, true, {
    relative = 'win',
    win = anchor,
    width = width,
    height = 1,
    row = query_row,
    col = col,
    focusable = true,
    style = 'minimal',
    border = 'rounded',
    zindex = 61,
  })
  vim.api.nvim_buf_set_lines(query_buf, 0, -1, false, { '' })
  local ns = vim.api.nvim_create_namespace('slack_reaction_query')
  local function paint_prompt()
    if not query_buf or not vim.api.nvim_buf_is_valid(query_buf) then
      return
    end
    vim.api.nvim_buf_clear_namespace(query_buf, ns, 0, -1)
    local text = vim.api.nvim_buf_get_lines(query_buf, 0, 1, false)[1] or ''
    if text == '' then
      vim.api.nvim_buf_set_extmark(query_buf, ns, 0, 0, {
        virt_text = { { 'emoji', 'SlackPrompt' } },
        virt_text_pos = 'overlay',
      })
    end
  end
  paint_prompt()
  paint()

  local opts = { buffer = query_buf, silent = true }
  vim.keymap.set({ 'i', 'n' }, '<CR>', function() M.accept() end, opts)
  vim.keymap.set({ 'i', 'n' }, '<Esc>', function() M.close() end, opts)
  vim.keymap.set({ 'i', 'n' }, '<C-c>', function() M.close() end, opts)
  vim.keymap.set({ 'i', 'n' }, '<Down>', function() M.move(vim.v.count1) end, opts)
  vim.keymap.set({ 'i', 'n' }, '<C-n>', function() M.move(vim.v.count1) end, opts)
  vim.keymap.set({ 'i', 'n' }, '<Up>', function() M.move(-vim.v.count1) end, opts)
  vim.keymap.set({ 'i', 'n' }, '<C-p>', function() M.move(-vim.v.count1) end, opts)
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = query_buf,
    callback = function()
      if shutting or not query_buf or not vim.api.nvim_buf_is_valid(query_buf) then
        return
      end
      local text = vim.api.nvim_buf_get_lines(query_buf, 0, 1, false)[1] or ''
      paint_prompt()
      set_query(text)
    end,
  })
  vim.cmd('startinsert')
end

return M
