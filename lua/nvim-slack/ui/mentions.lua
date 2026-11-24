-- @ completion in the composer. The buffer shows @Name. The sent message
-- uses Slack's <@id> form, which is what actually notifies the person.
local M = {}

local users = require('nvim-slack.api.users')

local ns = vim.api.nvim_create_namespace('slack_draft_mentions')
local mention_ids = {}
local cmp_hooked = false

local function token_for(id)
  if id:sub(1, 1) == '!' then
    return '<!' .. id:sub(2) .. '>'
  end
  return '<@' .. id .. '>'
end

-- One row per way to type the person: display name, and handle when it differs.
function M.items()
  local items = {}
  local seen = {}
  local function add(word, menu, id)
    local key = word:lower() .. '\0' .. id
    if seen[key] then
      return
    end
    seen[key] = true
    table.insert(items, {
      word = word,
      abbr = word,
      menu = menu,
      user_data = id,
      icase = 1,
    })
  end
  for _, candidate in ipairs(users.mention_candidates()) do
    add('@' .. candidate.label, candidate.menu, candidate.id)
    local handle = '@' .. candidate.handle
    if handle:lower() ~= ('@' .. candidate.label):lower() then
      add(handle, candidate.label, candidate.id)
    end
  end
  return items
end

local function window_for(buf)
  local current = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_is_valid(current) and vim.api.nvim_win_get_buf(current) == buf then
    return current
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buf then
      return win
    end
  end
end

-- Cover the name that was just inserted so send can swap in the Slack id.
function M.remember(buf, user_id, word)
  if type(user_id) ~= 'string' or user_id == '' or type(word) ~= 'string' or word == '' then
    return
  end
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local win = window_for(buf)
  if not win then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(win)
  local row = cursor[1] - 1
  local end_col = cursor[2]
  local start_col = end_col - #word
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
  if start_col < 0 or line:sub(start_col + 1, end_col) ~= word then
    return
  end
  local mark = vim.api.nvim_buf_set_extmark(buf, ns, row, start_col, {
    end_row = row,
    end_col = end_col,
    invalidate = true,
    hl_group = 'SlackMention',
  })
  mention_ids[mark] = user_id
end

local function replace_typed(text)
  local index = users.mention_index()
  return (text:gsub('()@([%w._%-]+)', function(index_at, handle)
    local prev = index_at > 1 and text:sub(index_at - 1, index_at - 1) or ''
    if prev ~= '' and not prev:match('[%s%(%)%[%],:;]') then
      return '@' .. handle
    end
    local id = index[handle:lower()]
    if type(id) ~= 'string' then
      return '@' .. handle
    end
    return token_for(id)
  end))
end

-- Draft text with mentions rewritten for chat.postMessage.
function M.expand(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return ''
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  table.sort(marks, function(a, b)
    if a[2] ~= b[2] then
      return a[2] > b[2]
    end
    return a[3] > b[3]
  end)
  for _, mark in ipairs(marks) do
    local id = mention_ids[mark[1]]
    local row, col = mark[2], mark[3]
    local end_col = mark[4].end_col
    local line = lines[row + 1]
    if type(id) == 'string' and line and end_col and end_col > col then
      lines[row + 1] = line:sub(1, col) .. token_for(id) .. line:sub(end_col + 1)
    end
  end
  return vim.trim(replace_typed(table.concat(lines, '\n')))
end

local function open_native(buf)
  if vim.fn.mode() ~= 'i' or vim.api.nvim_get_current_buf() ~= buf then
    return
  end
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2]
  local at = line:sub(1, col):match('()@[%w._%-]*$')
  if not at then
    return
  end
  local items = M.items()
  if #items == 0 then
    return
  end
  vim.fn.complete(at, items)
end

local function cmp_source()
  return {
    get_trigger_characters = function()
      return { '@' }
    end,
    get_keyword_pattern = function()
      -- Long brackets would close on the "] ]" inside the class.
      return '@[^[:blank:]]*'
    end,
    complete = function(_, params, callback)
      local before = params.context and params.context.cursor_before_line or ''
      if not before:match('@[^%s@]*$') then
        callback({ items = {}, isIncomplete = false })
        return
      end
      local items = {}
      for _, item in ipairs(M.items()) do
        table.insert(items, {
          label = item.word,
          insertText = item.word,
          filterText = item.word .. ' ' .. (item.menu or ''),
          labelDetails = { description = item.menu },
          data = { id = item.user_data },
        })
      end
      callback({ items = items, isIncomplete = false })
    end,
  }
end

local function try_cmp()
  local ok, cmp = pcall(require, 'cmp')
  if not ok then
    return nil
  end
  if not cmp_hooked then
    cmp.register_source('slack_mentions', cmp_source())
    cmp.event:on('confirm_done', function(event)
      local entry = event.entry
      if not entry or vim.bo.filetype ~= 'slack-input' then
        return
      end
      local item = entry.completion_item
      if not item and entry.get_completion_item then
        item = entry:get_completion_item()
      end
      local data = item and item.data
      local id = data and data.id
      if type(id) ~= 'string' then
        return
      end
      M.remember(vim.api.nvim_get_current_buf(), id, item.insertText or item.label or '')
    end)
    cmp_hooked = true
  end
  cmp.setup.filetype('slack-input', {
    sources = {
      { name = 'slack_mentions' },
    },
  })
  return cmp
end

function M.attach(buf)
  mention_ids = {}
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  vim.api.nvim_create_autocmd('CompleteDone', {
    buffer = buf,
    callback = function()
      local item = vim.v.completed_item
      local id = item and item.user_data
      if type(id) ~= 'string' or id == '' then
        return
      end
      M.remember(buf, id, item.word or '')
    end,
  })

  -- nvim-cmp owns Ctrl-n and Enter. Without it, the built-in menu does.
  if try_cmp() then
    return
  end

  vim.api.nvim_set_option_value('completeopt', 'menuone,noselect,noinsert', { buf = buf })
  vim.keymap.set('i', '<CR>', function()
    if vim.fn.pumvisible() == 1 then
      return vim.api.nvim_replace_termcodes('<C-y>', true, false, true)
    end
    return vim.api.nvim_replace_termcodes('<CR>', true, false, true)
  end, { buffer = buf, expr = true, silent = true })

  vim.api.nvim_create_autocmd('InsertCharPre', {
    buffer = buf,
    callback = function()
      if vim.v.char ~= '@' then
        return
      end
      local col = vim.api.nvim_win_get_cursor(0)[2]
      local line = vim.api.nvim_get_current_line()
      local prev = col > 0 and line:sub(col, col) or ''
      if prev ~= '' and not prev:match('%s') then
        return
      end
      vim.schedule(function()
        open_native(buf)
      end)
    end,
  })
end

return M
