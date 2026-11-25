local M = {}

local function label_of(entry)
  return require('nvim-slack.ui.buffer').thread_picker_label(entry)
end

-- Telescope dialog of the threads already ranked. The prompt filters those
-- rows here. Slack is not searched again, and the chat pane is left alone.
function M.open()
  local ok = pcall(require, 'telescope')
  if not ok then
    vim.notify('Telescope is required to browse threads', vim.log.levels.WARN)
    return
  end

  local pickers = require('telescope.pickers')
  local finders = require('telescope.finders')
  local sorters = require('telescope.sorters')
  local actions = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  local ui = require('nvim-slack.ui.buffer')

  local rows = {}
  local prompt = ''

  local function make_finder()
    local needle = string.lower(vim.trim(prompt))
    local shown = {}
    for _, entry in ipairs(rows) do
      local label = string.lower(label_of(entry))
      if needle == '' or string.find(label, needle, 1, true) then
        shown[#shown + 1] = entry
      end
    end
    return finders.new_table({
      results = shown,
      entry_maker = function(entry)
        local label = label_of(entry)
        return {
          value = entry,
          display = label,
          ordinal = label,
        }
      end,
    })
  end

  local picker
  picker = pickers.new({}, {
    prompt_title = 'Threads',
    finder = make_finder(),
    -- The rows are already the newest 20. A fuzzy sorter would hide a row
    -- whose label does not contain the prompt characters in order.
    sorter = sorters.empty(),
    previewer = false,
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

  -- find() installs the prompt before any row arrives. A fast history reply
  -- must not refresh a picker that is not on screen yet.
  picker:find()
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

function M.dismiss()
  require('nvim-slack.ui.buffer').close_thread_dialog()
end

return M
