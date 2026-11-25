local M = {}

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

-- Telescope's own picker. The prompt is the Slack query. Enter opens the chat.
function M.open()
  local ok = pcall(require, 'telescope')
  if not ok then
    vim.notify('Telescope is required to search messages', vim.log.levels.WARN)
    return
  end

  local pickers = require('telescope.pickers')
  local finders = require('telescope.finders')
  local sorters = require('telescope.sorters')
  local actions = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local search = require('nvim-slack.api.search')

  local function run_query(prompt)
    prompt = vim.trim(tostring(prompt or ''))
    if prompt == '' then
      return finder_for(finders, {})
    end
    local found, failed
    search.messages(prompt, function(matches, err)
      if err then
        failed = err
        return
      end
      found = matches or {}
    end)
    if failed then
      vim.notify('Search failed: ' .. tostring(failed), vim.log.levels.ERROR)
      return nil
    end
    return finder_for(finders, found or {})
  end

  pickers.new({}, {
    prompt_title = 'Slack messages',
    finder = finder_for(finders, {}),
    -- Slack already chose these hits. The fuzzy sorter drops a hit whose text
    -- does not contain the prompt characters in order.
    sorter = sorters.empty(),
    previewer = false,
    attach_mappings = function(prompt_bufnr)
      actions.select_default:replace(function()
        local entry = action_state.get_selected_entry()
        actions.close(prompt_bufnr)
        local match = entry and entry.value
        if type(match) == 'table' then
          require('nvim-slack.ui.buffer').open_search_hit(match)
        end
      end)
      return true
    end,
    on_input_filter_cb = function(prompt)
      local finder = run_query(prompt)
      if not finder then
        return
      end
      return { updated_finder = finder }
    end,
  }):find()
end

return M
