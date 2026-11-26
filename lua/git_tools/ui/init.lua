local picker = require("git_tools.ui.picker")
local preview = require("git_tools.ui.preview")
local M = {
  open_file = picker.open_file,
  pick = picker.pick,
  preview = preview.preview,
  preview_float = preview.preview_float,
}

function M.scratch(lines, title, filetype)
  vim.cmd("tabnew")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_name(buf, "git-tools://" .. buf .. "/" .. title)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = filetype or "diff"
  vim.bo[buf].modifiable = false
  vim.keymap.set("n", "q", "<cmd>tabclose<cr>", { buffer = buf, silent = true, desc = "Close Git output" })
  return buf
end

return M
