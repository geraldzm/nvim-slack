local M = {}

local function lookup_team(token)
  local team
  require('nvim-slack.utils').curl({
    url = 'https://slack.com/api/auth.test',
    method = 'POST',
    headers = {
      ['Authorization'] = 'Bearer ' .. token,
      ['Content-Type'] = 'application/x-www-form-urlencoded',
    },
    data = '',
    callback = function(response)
      if response.error or response.status ~= 200 then
        return
      end
      local ok, data = pcall(vim.json.decode, response.body or '')
      if ok and type(data) == 'table' and data.ok and type(data.team) == 'string' and data.team ~= '' then
        team = data.team
      end
    end,
  })
  return team
end

-- The row name is the label on the token line, or the team from auth.test.
-- The token itself is never shown. Lookup does not call api.connect, so
-- opening the dialog does not switch the active workspace.
local function row_for(workspace)
  local label = workspace.label
  if type(label) == 'string' and label ~= '' then
    return { token = workspace.token, label = label, name = label }
  end
  local team = lookup_team(workspace.token)
  return { token = workspace.token, label = nil, name = team or 'Workspace' }
end

local function name_of(workspace)
  local name = workspace and workspace.name
  if type(name) ~= 'string' or name == '' then
    return 'Workspace'
  end
  return name
end

-- Telescope dialog of the configured workspaces. The prompt filters those
-- rows here. The chat pane is left alone until Enter switches.
function M.open()
  local ok = pcall(require, 'telescope')
  if not ok then
    vim.notify('Telescope is required to switch workspaces', vim.log.levels.WARN)
    return
  end

  local pickers = require('telescope.pickers')
  local finders = require('telescope.finders')
  local sorters = require('telescope.sorters')
  local actions = require('telescope.actions')
  local action_state = require('telescope.actions.state')

  local rows = {}
  for _, workspace in ipairs(require('nvim-slack.config').get_workspaces()) do
    if type(workspace.token) == 'string' and workspace.token ~= '' then
      rows[#rows + 1] = row_for(workspace)
    end
  end

  local prompt = ''

  local function make_finder()
    local needle = string.lower(vim.trim(prompt))
    local shown = {}
    for _, workspace in ipairs(rows) do
      local name = string.lower(name_of(workspace))
      if needle == '' or string.find(name, needle, 1, true) then
        shown[#shown + 1] = workspace
      end
    end
    return finders.new_table({
      results = shown,
      entry_maker = function(workspace)
        local name = name_of(workspace)
        return {
          value = workspace,
          display = name,
          ordinal = name,
        }
      end,
    })
  end

  local picker
  picker = pickers.new({}, {
    prompt_title = 'Workspaces',
    finder = make_finder(),
    -- Names are already the full list. A fuzzy sorter would hide a row
    -- whose name does not contain the prompt characters in order.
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
          require('nvim-slack.ui.buffer').switch_workspace(entry.value)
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

  picker:find()
end

function M.dismiss()
end

return M
