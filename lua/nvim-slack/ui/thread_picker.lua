local M = {}

local preview_cache = {}
local preview_fetch = 0
local preview_job = nil

local function label_of(entry)
  return require('nvim-slack.ui.buffer').thread_picker_label(entry)
end

-- The prompt is a case-insensitive Vim regular expression, very magic, so
-- `mina.*task` keeps a row where mina appears and task appears later.
-- An unfinished pattern does not compile, and is matched as plain text.
local function row_matches(label, needle)
  if needle == '' then
    return true
  end
  local ok, regex = pcall(vim.regex, '\\v\\c' .. needle)
  if ok and regex then
    return regex:match_str(label) ~= nil
  end
  return string.find(label, needle, 1, true) ~= nil
end

local function preview_key(entry)
  return tostring(entry.channel_id or '') .. ':' .. tostring(entry.thread_ts or '')
end

local function stop_preview_job()
  local job = preview_job
  preview_job = nil
  if type(job) == 'number' and job > 0 then
    pcall(vim.fn.jobstop, job)
  end
end

-- Drop an in-flight preview. The thread scan keeps its own curl.
local function cancel_preview()
  preview_fetch = preview_fetch + 1
  stop_preview_job()
end

local function shown_message(msg)
  if type(msg) ~= 'table' or msg.type ~= 'message' then
    return false
  end
  local subtype = msg.subtype
  if type(subtype) ~= 'string' or subtype == '' or subtype == 'file_share' or subtype == 'thread_broadcast' then
    return true
  end
  return type(msg.files) == 'table' and #msg.files > 0
end

local function trim_tail(list, cap)
  if #list <= cap then
    return list
  end
  local out = {}
  for i = #list - cap + 1, #list do
    out[#out + 1] = list[i]
  end
  return out
end

-- nvim_buf_set_lines rejects an item that contains a newline. A parent
-- message is one Slack field and often has several lines.
local function preview_lines(lines, marks)
  local flat = {}
  local row_of = {}
  for index, line in ipairs(lines) do
    local text = type(line) == 'string' and line or ''
    text = text:gsub('\r\n', '\n'):gsub('\r', '\n')
    local parts = vim.split(text, '\n', { plain = true })
    if #parts == 0 then
      parts = { '' }
    end
    row_of[index] = #flat + 1
    for _, part in ipairs(parts) do
      flat[#flat + 1] = part
    end
  end
  if #flat == 0 then
    flat = { '' }
  end
  local shifted = {}
  for _, item in ipairs(marks or {}) do
    local row = row_of[item[1]]
    if row then
      shifted[#shifted + 1] = { row, item[2], item[3], item[4] }
    end
  end
  return flat, shifted
end

local function write_preview(state, lines, marks)
  local bufnr = state and state.bufnr
  if type(bufnr) ~= 'number' or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if type(lines) ~= 'table' or #lines == 0 then
    lines = { '' }
  end
  lines, marks = preview_lines(lines, marks)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local ns = vim.api.nvim_create_namespace('slack_thread_preview')
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for _, item in ipairs(marks or {}) do
    local row, start_col, end_col, group = item[1], item[2], item[3], item[4]
    if row and start_col and end_col and group and end_col > start_col then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, row - 1, start_col, {
        end_col = end_col,
        hl_group = group,
      })
    end
  end
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].buftype = 'nofile'
  vim.bo[bufnr].bufhidden = 'hide'
  local winid = state.winid
  if type(winid) == 'number' and vim.api.nvim_win_is_valid(winid) then
    vim.wo[winid].wrap = true
    vim.wo[winid].linebreak = true
    pcall(vim.api.nvim_win_set_cursor, winid, { #lines, 0 })
    pcall(vim.api.nvim_win_call, winid, function()
      vim.cmd('normal! zb')
    end)
  end
end

local function paint_messages(state, messages)
  local lines, marks = require('nvim-slack.ui.buffer').transcript_lines(messages)
  if #lines == 0 then
    lines = { 'No messages in this thread' }
  end
  write_preview(state, lines, marks)
  return lines, marks
end

-- Slack returns the oldest page first. Walk cursors and keep the tail.
local function load_tail(state, entry, fetch_id)
  local collected = {}
  local seen_cursor = {}
  local pages = 0
  local cap = 40

  local function step(cursor)
    if fetch_id ~= preview_fetch then
      return
    end
    pages = pages + 1
    if pages > 25 then
      preview_cache[preview_key(entry)] = true
      paint_messages(state, collected)
      return
    end
    preview_job = require('nvim-slack.api.conversations').replies_page(entry.channel_id, entry.thread_ts, function(messages, err, info)
      preview_job = nil
      if fetch_id ~= preview_fetch then
        return
      end
      if not messages then
        if #collected == 0 then
          local text = type(entry.text) == 'string' and entry.text or ''
          local lines = { 'Could not load this thread' }
          if text ~= '' then
            lines[#lines + 1] = ''
            lines[#lines + 1] = text
          end
          write_preview(state, lines)
        else
          paint_messages(state, collected)
        end
        return
      end
      for _, msg in ipairs(messages) do
        if shown_message(msg) then
          collected[#collected + 1] = msg
        end
      end
      collected = trim_tail(collected, cap)
      local next_cursor = info and info.cursor
      if info and info.has_more and type(next_cursor) == 'string' and next_cursor ~= '' and not seen_cursor[next_cursor] then
        seen_cursor[next_cursor] = true
        step(next_cursor)
        return
      end
      preview_cache[preview_key(entry)] = true
      paint_messages(state, collected)
    end, {
      limit = 100,
      cursor = cursor,
    })
  end

  step(nil)
end

local function thread_previewer()
  local previewers = require('telescope.previewers')
  return previewers.new_buffer_previewer({
    title = 'Thread',
    dyn_title = function(_, entry)
      local value = entry and entry.value or {}
      local label = label_of(value)
      if label == '' then
        return 'Thread'
      end
      return label
    end,
    get_buffer_by_name = function(_, entry)
      local value = entry and entry.value or {}
      return preview_key(value)
    end,
    define_preview = function(self, entry)
      local value = entry and entry.value or {}
      local key = preview_key(value)
      local state = self.state or {}
      if state.bufname == key and preview_cache[key] then
        return
      end
      if type(value.channel_id) ~= 'string' or value.channel_id == '' or value.thread_ts == nil or tostring(value.thread_ts) == '' then
        write_preview(state, { 'No messages in this thread' })
        return
      end
      local text = type(value.text) == 'string' and value.text or ''
      local placeholder = { 'Loading thread…' }
      if text ~= '' then
        placeholder[#placeholder + 1] = ''
        placeholder[#placeholder + 1] = text
      end
      write_preview(state, placeholder)
      cancel_preview()
      local fetch_id = preview_fetch
      load_tail(state, value, fetch_id)
    end,
    teardown = function()
      cancel_preview()
    end,
  })
end

-- Telescope dialog of the threads already ranked. The prompt filters those
-- rows here. Slack is not searched again, and the chat pane is left alone.
-- The preview is Telescope's own pane: rows on the left, the thread on the right.
function M.open()
  local ok = pcall(require, 'telescope')
  if not ok then
    vim.notify('Telescope is required to browse threads', vim.log.levels.WARN)
    return
  end

  cancel_preview()
  preview_cache = {}

  local pickers = require('telescope.pickers')
  local finders = require('telescope.finders')
  local sorters = require('telescope.sorters')
  local actions = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local ui = require('nvim-slack.ui.buffer')

  local previewer = false
  if pcall(require, 'telescope.previewers') then
    local built, made = pcall(thread_previewer)
    if built then
      previewer = made
    end
  end

  local threads = require('nvim-slack.ui.threads')
  -- Paint the index already in memory. A later T must not open empty while
  -- those threads are still known, and it must not ask Slack for them again.
  local ready = ui.threads_ready()
  local rows = threads.reveal()
  local prompt = ''

  local function make_finder()
    local needle = vim.trim(prompt)
    local shown = {}
    for _, entry in ipairs(rows) do
      if row_matches(label_of(entry), needle) then
        shown[#shown + 1] = entry
      end
    end
    return finders.new_table({
      results = shown,
      entry_maker = function(entry)
        local label = label_of(entry)
        return {
          value = entry,
          ordinal = label,
          -- Telescope calls this when it draws the row. Unread covers the
          -- whole row, not only the "N new" words.
          display = function(made)
            local text = label_of(made.value or entry)
            if threads.is_unread(made.value or entry) then
              return text, { { { 0, #text }, 'SlackUnread' } }
            end
            return text
          end,
        }
      end,
    })
  end

  local picker
  picker = pickers.new({}, {
    prompt_title = 'Threads',
    results_title = 'Threads',
    finder = make_finder(),
    -- The rows are already the newest 20. A fuzzy sorter would hide a row
    -- whose label does not contain the prompt characters in order.
    sorter = sorters.empty(),
    previewer = previewer,
    -- Same split as Telescope's code search: prompt and rows on the left,
    -- preview on the right.
    layout_strategy = 'horizontal',
    layout_config = {
      horizontal = {
        mirror = false,
      },
    },
    attach_mappings = function(prompt_bufnr, map)
      local function dismiss_and_close()
        M.dismiss()
        actions.close(prompt_bufnr)
      end
      actions.select_default:replace(function()
        local entry = action_state.get_selected_entry()
        dismiss_and_close()
        if type(entry) == 'table' and type(entry.value) == 'table' then
          ui.open_thread_entry(entry.value)
        end
      end)
      if type(map) == 'function' then
        pcall(map, 'i', '<Esc>', dismiss_and_close)
        pcall(map, 'n', '<Esc>', dismiss_and_close)
      end
      return true
    end,
    on_input_filter_cb = function(text)
      prompt = tostring(text or '')
      return { updated_finder = make_finder() }
    end,
  })

  -- find() installs the prompt before a scan callback can refresh it.
  picker:find()
  if not ready then
    ui.scan_threads({
      dialog = true,
      on_rows = function(next_rows)
        rows = next_rows or {}
        pcall(function()
          picker:refresh(make_finder(), { reset_prompt = false })
        end)
      end,
    })
  end
end

function M.dismiss()
  cancel_preview()
  require('nvim-slack.ui.buffer').close_thread_dialog()
end

return M
