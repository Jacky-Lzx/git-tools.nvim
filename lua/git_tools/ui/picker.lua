local git = require("git_tools.git")
local M = {}

function M.open_file(item)
  if vim.fn.filereadable(item.file) == 1 or vim.fn.bufnr(item.file) ~= -1 then
    vim.cmd.edit(vim.fn.fnameescape(item.file))
    vim.api.nvim_win_set_cursor(0, { math.min(item.lnum or 1, vim.api.nvim_buf_line_count(0)), 0 })
    return vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  else
    git.notify("File is absent from the working tree: " .. item.path)
  end
end

function M.pick(opts, title, loader, preview, on_choice, extra)
  opts = vim.tbl_extend("force", {}, opts or {})

  -- Capture the source before the picker makes its input buffer current.
  if not opts.cwd then
    local buf = opts.buf or 0
    local name = vim.api.nvim_buf_get_name(buf)
    opts.cwd = vim.bo[buf].buftype == "" and name ~= "" and vim.fs.dirname(name) or vim.fn.getcwd()
  end

  local ok, selection = pcall(require, "selection_tools")
  if not ok then
    git.notify("Install selection-tools.nvim to use Git pickers")
    return
  end

  local config = vim.tbl_extend("force", {
    prompt = title,
    resume = false,
    cwd = opts.cwd,
    finder = function(ctx)
      local task = git.task()
      git.discover(task, opts, function(err, repo)
        if err then
          ctx.fail(err)
          return
        end

        loader(task, repo, function(load_err, items)
          if load_err then
            ctx.fail(load_err)
            return
          end

          ctx.set_items(items)
          ctx.done()
        end)
      end)

      return function()
        task:close()
      end
    end,
    format_item = function(item)
      return item.text
    end,
    preview = { enabled = true, providers = { preview } },
    on_choice = function(item)
      if item then
        (on_choice or M.open_file)(item)
      end
    end,
  }, extra or {}, opts.picker or {})

  if opts.picker and opts.picker.format_item and opts.picker.components == nil then
    config.components = nil
  elseif config.components == nil then
    config.components = require("git_tools.ui.picker_components").for_kind()
  end

  return selection.open(config)
end

return M
