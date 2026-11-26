local git = require("git_tools.git")
local M = {}

---Git entry with its repository root and fields specific to the loader.
---@alias git_tools.PreviewItem { root: string, [string]: any }

---@class git_tools.PreviewBufferMetadata
---@field owned? boolean Transfer buffer cleanup to the preview host.
---@field backend? "native"|"delta" Renderer that produced the buffer.
---@field title? string Preview title for hosts that display it.
---@field truncated? boolean Whether the renderer omitted any output.

---Fields used by the Git preview provider and renderer for one item.
---@class git_tools.PreviewContext
---@field item git_tools.PreviewItem Entry being previewed.
---@field win integer Window ID where the preview is shown.
---@field picker? table Owning picker, used for wrap state and keymaps when present.
---@field is_cancelled fun(): boolean Whether this request is stale or its window is closed.
---@field set_lines fun(lines: string[], filetype?: string, title?: string) Display text in the host's preview buffer.
---@field set_buffer? fun(buf: integer, metadata: git_tools.PreviewBufferMetadata): boolean Accept a rendered buffer.
---@field map? fun(mode: string, lhs: string, action: function, opts?: table): fun() Bind a key for the focused preview.

---@class git_tools.PreviewHandle
---@field close fun(self?: git_tools.PreviewHandle) Cancel pending work and release the renderer.
---@field resize fun(self?: git_tools.PreviewHandle) Resize an active renderer.

---@alias git_tools.PreviewLoaded fun(err: string?, lines?: string[], sources?: table)

---Create a diff preview provider. The loader supplies lines on success and may include source snapshots.
---@param loader fun(task: base_tools.ProcessGroup, item: git_tools.PreviewItem, done: git_tools.PreviewLoaded)
---@param opts? table Options passed to the diff renderer.
---@return fun(ctx: git_tools.PreviewContext): git_tools.PreviewHandle
function M.preview(loader, opts)
  return function(ctx)
    local task, renderer = git.task(), nil
    loader(task, ctx.item, function(err, lines, sources)
      if task.cancelled or ctx.is_cancelled() then
        return
      end

      if err then
        ctx.set_lines({ err }, "text", "Git error")
        return
      end

      if #lines == 0 then
        lines = { "No text changes." }
      end

      local function publish(snapshots)
        if task.cancelled or ctx.is_cancelled() then
          return
        end

        renderer = require("git_tools.diff").render(
          ctx,
          lines,
          vim.tbl_extend("force", {}, opts or {}, { cwd = ctx.item.root, sources = snapshots })
        )
      end

      if sources then
        publish(sources)
      else
        require("git_tools.diff.sources").git(task, ctx.item.root, lines, publish)
      end
    end)

    return {
      close = function()
        task:close()
        if renderer then
          renderer:close()
        end
      end,
      resize = function()
        if renderer then
          renderer:resize()
        end
      end,
    }
  end
end

---@param provider fun(ctx: git_tools.PreviewContext): git_tools.PreviewHandle?
function M.preview_float(item, provider, labels, on_confirm)
  local function geometry(height)
    local rows, columns = vim.o.lines - vim.o.cmdheight, vim.o.columns
    local width = math.max(1, math.min(112, math.floor(columns * 0.85), columns - 2))
    height = math.max(1, math.min(height, math.floor(rows * 0.65), rows - 2))

    return {
      relative = "editor",
      row = math.max(0, math.floor((rows - height - 2) / 2)),
      col = math.max(0, math.floor((columns - width - 2) / 2)),
      width = width,
      height = height,
    }
  end

  local view = require("base_tools.preview").open({
    config = vim.tbl_extend("force", geometry(1), { style = "minimal", border = "rounded" }),
    buf_options = { bufhidden = "hide", swapfile = false },
    keymap_scope = "buffer",
    border_labels = labels,
    scrollbar = true,
    enter = true,
    lines = { "Loading diff…" },
  })
  vim.bo[view.buf].modifiable = false

  local win = view.win
  ---@cast win integer
  local function fit()
    if view:valid() then
      view:update(geometry(view:content_height()))
    end
  end

  local function close()
    view:close()
  end

  view:map("n", "q", close, { nowait = true, desc = "Close Git preview" })
  view:map("n", "<Esc>", close, { nowait = true, desc = "Close Git preview" })
  if on_confirm then
    view:map("n", "<CR>", function()
      close()
      on_confirm(item)
    end, { desc = "Open full commit" })
  end

  local preview
  local resize = vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      fit()
      if preview then
        preview:resize()
      end
      fit()
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      vim.api.nvim_del_autocmd(resize)
      if preview then
        preview:close()
      end
      vim.schedule(function()
        view:close()
      end)
    end,
  })

  preview = provider({
    item = item,
    win = win,
    map = function(...)
      return view:map(...)
    end,
    is_cancelled = function()
      return not view:valid()
    end,

    set_lines = function(lines, filetype)
      vim.api.nvim_win_set_buf(win, view.buf)
      vim.bo[view.buf].modifiable = true
      vim.bo[view.buf].syntax = filetype or ""
      view:set_content({ lines = lines, language = filetype or false, scroll = "top" })
      vim.bo[view.buf].modifiable = false
      vim.schedule(fit)
    end,

    set_buffer = function(buf, metadata)
      vim.api.nvim_win_set_buf(win, buf)
      if metadata.owned then
        vim.bo[buf].bufhidden = "wipe"
      end

      vim.schedule(fit)
      return true
    end,
  })
end

return M
