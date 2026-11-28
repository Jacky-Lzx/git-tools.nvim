local keymaps = require("base_tools.keymap")
local M = {}

local default_panel = require("git_tools.config").defaults("compare", "keymap", "panel")
local actions = {
  open = { order = 1, hint = "open", desc = "Open file diff or toggle folder", method = "open_panel_row" },
  next_file = { order = 2, hint = "next", desc = "Show next changed file", method = "next_file" },
  previous_file = { order = 3, hint = "previous", desc = "Show previous changed file", method = "previous_file" },
  refresh = { order = 4, hint = "refresh", desc = "Refresh Git diff view", method = "refresh" },
  close = { order = 5, hint = "close", desc = "Close Git diff view", method = "close" },
}
M.actions = actions

local function describe_binding(binding)
  local prefix = "compare.keymap.panel[" .. binding.lhs .. "]"
  assert(#binding.actions > 0, prefix .. " must contain a nonempty action list")
  assert(binding.desc ~= "", prefix .. ".desc must be nonempty")
  local hints = {}
  for _, action in ipairs(binding.actions) do
    if type(action) == "function" then
      hints[#hints + 1] = "custom action"
    else
      binding.primary = binding.primary or action
      hints[#hints + 1] = actions[action].hint
    end
  end
  binding.hint = not binding.desc_inherited and binding.desc or table.concat(hints, " / ")
  binding.desc = binding.desc or "Git compare: " .. binding.hint
end

local function resolve_panel(spec)
  local bindings = keymaps.resolve(spec, { name = "compare.keymap.panel", actions = actions, check_aliases = true })

  for _, binding in ipairs(bindings) do
    describe_binding(binding)
  end

  table.sort(bindings, function(a, b)
    local left = a.primary and actions[a.primary].order or 6
    local right = b.primary and actions[b.primary].order or 6
    if left ~= right then
      return left < right
    end
    return a.lhs < b.lhs
  end)
  return bindings
end

local function legacy_panel_keymap(keys)
  local keymap = {}
  local previous_key = "<S-Tab>"
  for default, action in pairs(default_panel) do
    local lhs = keys[action]
    if lhs == nil then
      lhs = default ~= previous_key and default
    end
    assert(
      lhs == false or type(lhs) == "string" and lhs ~= "",
      "compare.panel_keys." .. action .. " must be a nonempty key string or false"
    )
    if lhs then
      assert(not keymap[lhs], "compare.panel_keys: duplicate mapping " .. lhs)
      keymap[lhs] = action
    end
  end
  -- Legacy settings could already assign Shift+Tab to another action.
  if keys.previous_file == nil then
    local previous_raw = vim.keycode(previous_key)
    for lhs in pairs(keymap) do
      if vim.keycode(lhs) == previous_raw then
        return keymap
      end
    end
    keymap[previous_key] = "previous_file"
  end
  return keymap
end

local defaults = resolve_panel(default_panel)
M.panel_keymap = defaults

function M.normalize(opts)
  assert(opts == nil or type(opts) == "table", "compare options must be a table")
  if not opts then
    return
  end
  local keymap = opts.keymap
  assert(keymap == nil or type(keymap) == "table", "compare.keymap must be a table")
  if opts.panel_keys == nil then
    return opts
  end

  -- Translate legacy keys before the defaults supply a panel.
  local normalized = vim.tbl_extend("force", {}, opts)
  normalized.panel_keys = nil
  if not keymap or keymap.panel == nil then
    assert(type(opts.panel_keys) == "table", "compare.panel_keys must be a table")
    normalized.keymap = vim.tbl_extend("force", {}, keymap or {}, { panel = legacy_panel_keymap(opts.panel_keys) })
  end
  return normalized
end

function M.resolve(opts)
  return resolve_panel(opts.keymap.panel)
end

function M.configure(bindings)
  M.panel_keymap = bindings or defaults
end

return M
