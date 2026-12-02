vim.opt.rtp:prepend(vim.fn.getcwd())
local plugin = require("git_tools")
local options = { buffer = false }
local caller = vim.deepcopy(options)
plugin.setup(options)
assert(vim.deep_equal(caller, options), "setup mutated caller configuration")
local commands = vim.api.nvim_get_commands({})
local handlers = vim.api.nvim_get_autocmds({})
assert(commands.GitTools, "setup did not register :GitTools")
local function complete(line)
  return vim.fn.getcompletion(line, "cmdline", true)
end
local wildoptions = vim.o.wildoptions
vim.o.wildoptions = ""
assert(#complete("GitTools ") == 20)
assert(vim.deep_equal(complete("GitTools men"), { "menu" }))
assert(vim.deep_equal(complete("GitTools co"), { "compare", "config" }))
assert(vim.deep_equal(complete("set number | GitTools co"), { "compare", "config" }))
assert(vim.deep_equal(complete("GitTools compare"), { "compare" }))
assert(vim.deep_equal(vim.list_slice(complete("silent 1,2GitT compare "), 1, 2), { "HEAD", "HEAD~1" }))
assert(vim.deep_equal(complete("GitTools compare HEAD HEAD~"), { "HEAD~1" }))
assert(vim.deep_equal(complete("GitTools log HEAD~"), { "HEAD~1" }))
assert(#complete("GitTools compare HEAD HEAD~1 ") == 0)
assert(#complete("GitTools log HEAD ") == 0)
assert(#complete("GitTools status ") == 0)
assert(#complete("GitTools cmp") == 0)
vim.o.wildoptions = "fuzzy"
assert(vim.deep_equal(complete("GitTools cmp"), { "compare" }))
vim.o.wildoptions = wildoptions
local stage_hunk = plugin.stage_hunk
local stage_args
plugin.stage_hunk = function(args)
  stage_args = args
end
vim.cmd("1GitTools stage")
plugin.stage_hunk = stage_hunk
assert(vim.deep_equal(stage_args, { range = { 1, 1 } }), "GitTools stage must still dispatch to stage_hunk")
assert(not pcall(plugin.setup, false), "setup(false) must reject an invalid configuration type")
assert(not pcall(plugin.setup, { compare = { panel_keys = { refresh = "R" } } }), "legacy panel keys must be rejected")
assert(not pcall(plugin.setup, { compare = { keymap = { panel = { ["R"] = "refresh" } } } }))
assert(not pcall(plugin.setup, { compare = { keymap = { panel = { bindings = { o = "unknown" } } } } }))
assert(not pcall(plugin.setup, { compare = { keymap = { panel = { bindings = { o = { [2] = "open" } } } } } }))
assert(not pcall(plugin.setup, { command = { default = "missing" } }))
assert(vim.deep_equal(commands, vim.api.nvim_get_commands({})), "Invalid setup replaced commands")
assert(vim.deep_equal(handlers, vim.api.nvim_get_autocmds({})), "Invalid setup replaced handlers")
plugin.setup(caller)
assert(#vim.api.nvim_get_autocmds({}) == #handlers, "Repeated setup duplicated automatic handlers")

local buffers = require("git_tools.buffer")
local resolve = buffers.resolve
buffers.resolve = function()
  error("git.setup() must apply the buffer configuration already validated by BaseTools")
end
plugin.setup({ buffer = { debounce = 75, signs = true } })
buffers.resolve = resolve
local before = vim.deepcopy(buffers.config)
assert(before.debounce == 75 and before.signs)
local handlers = vim.api.nvim_get_autocmds({ group = "GitToolsBuffer" })
assert(not pcall(plugin.setup, { buffer = { debounce = -1 } }))
assert(not pcall(buffers.setup, { debounce = -1 }))
assert(vim.deep_equal(before, buffers.config))
assert(vim.deep_equal(handlers, vim.api.nvim_get_autocmds({ group = "GitToolsBuffer" })))
plugin.setup()
assert(buffers.config.debounce == 100 and not buffers.config.signs)
plugin.setup({ buffer = false })
assert(vim.fn.exists("#GitToolsBuffer") == 0)
plugin._dispose()
plugin._dispose()
assert(not vim.api.nvim_get_commands({}).GitTools, "dispose did not remove :GitTools")
plugin.setup(caller)
assert(vim.api.nvim_get_commands({}).GitTools, "setup did not restore :GitTools after disposal")

local select, compare = vim.ui.select, plugin.compare
local items, choose, previous_args
vim.ui.select = function(choices, options, callback)
  assert(options.prompt == "GitTools")
  assert(options.format_item(choices[3]) == "Compare working tree")
  assert(options.format_item(choices[4]) == "Compare last commit")
  items, choose = choices, callback
end
plugin.compare = function(args)
  previous_args = args or "working tree"
end
vim.cmd("GitTools menu")
assert(#items == 8 and items[3].id == "compare" and items[4].id == "last_commit")
assert(items[4].name == "compare HEAD~1 HEAD")
choose(items[3])
assert(previous_args == "working tree")
plugin.setup({ buffer = false, command = { default = "menu" } })
items = nil
vim.cmd.GitTools()
assert(items, "A configured default menu must open on a bare command")
choose(items[4])
assert(vim.deep_equal(previous_args, { commit = "HEAD" }))
vim.ui.select, plugin.compare = select, compare
plugin._dispose()
print("git-tools.nvim: setup input isolation, invalid configuration and registration lifetime passed")
