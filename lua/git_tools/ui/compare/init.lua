local api = vim.api
local scratch_buffer = require("base_tools.buffer").scratch
local footer = require("base_tools.footer")
local tab_view = require("base_tools.view")
local git, repository = require("git_tools.git"), require("git_tools.repository")
local compare = require("git_tools.compare_config")
local tree = require("git_tools.ui.compare.tree")
local M = { active = {} }
local View = {}
View.__index = View
local panel_ns = api.nvim_create_namespace("git_tools.view.panel")
local panel_rows_ns = api.nvim_create_namespace("git_tools.view.panel.rows")

local panel_badges = { staged = "S", unstaged = "W", untracked = "?", conflict = "!" }
local panel_badge_colors = {
  S = "GitToolsCompareAdd",
  W = "GitToolsCompareChange",
  ["?"] = "GitToolsCompareAdd",
  ["!"] = "GitToolsCompareConflict",
  A = "GitToolsCompareAdd",
  D = "GitToolsCompareDelete",
  U = "GitToolsCompareConflict",
}

local function panel_badge(item)
  return panel_badges[item.kind] or item.status or "M"
end

local function bar(text)
  return text:gsub("%%", "%%%%"):gsub("[\r\n]", " ")
end

local panel_key_labels = { ["<CR>"] = "Enter", ["<Tab>"] = "Tab", ["<S-Tab>"] = "Shift+Tab" }

local function panel_key_hint(lhs, label)
  return (panel_key_labels[lhs] or vim.fn.strtrans(lhs)) .. ": " .. vim.fn.strtrans(label)
end

function View:resize()
  if not self.tab or not api.nvim_tabpage_is_valid(self.tab) or not self.windows then
    return
  end
  local total = api.nvim_win_get_width(self.panel_win)
  for _, win in ipairs(self.windows) do
    if not api.nvim_win_is_valid(win) then
      return
    end
    total = total + api.nvim_win_get_width(win) + 1
  end
  local panel = math.min(32, math.max(18, math.floor(total * 0.18)))
  api.nvim_win_set_width(self.panel_win, panel)
  local width = math.floor((total - panel - #self.windows) / #self.windows)
  for _, win in ipairs(self.windows) do
    api.nvim_win_set_width(win, math.max(1, width))
  end
end

function View:ensure_pane_order()
  local anchor, reordered = self.panel_win, false
  for _, win in ipairs(self.windows) do
    if api.nvim_win_get_position(win)[2] <= api.nvim_win_get_position(anchor)[2] then
      api.nvim_win_set_config(win, { win = anchor, split = "right" })
      reordered = true
    end
    anchor = win
  end
  if reordered then
    self:resize()
  end
end

function M.parse_names(output, root)
  local fields, items, i = vim.split(output, "\0", { plain = true }), {}, 1
  while i < #fields do
    local status, path = fields[i], fields[i + 1]
    local old_path
    if status:match("^[RC]") then
      old_path, path = path, fields[i + 2]
      i = i + 1
    end
    items[#items + 1] = {
      kind = "revision",
      status = status,
      path = path,
      old_path = old_path,
      root = root,
      file = root .. "/" .. path,
      text = status .. " " .. path,
    }
    i = i + 2
  end
  return items
end

function M.blob(task, repo, revision, path, callback)
  if not revision then
    callback(nil, "")
    return
  end
  local args
  if revision:sub(1, 1) == ":" then
    args = { "ls-files", "--stage", "-z", "--", path }
  else
    args = { "ls-tree", "-z", revision, "--", path }
  end
  git.run(task, repo.root, args, function(err, output)
    if err then
      callback(err)
      return
    end
    local sha
    if revision:sub(1, 1) == ":" then
      local wanted = revision:match("^:(%d)") or "0"
      for _, record in ipairs(vim.split(output, "\0", { plain = true })) do
        local _, object, stage = record:match("^(%d+) (%x+) (%d+)\t")
        if stage == wanted then
          sha = object
          break
        end
      end
    else
      sha = output:match("^%d+ blob (%x+)\t")
    end
    if not sha then
      callback(nil, "")
      return
    end
    git.run(task, repo.root, { "cat-file", "blob", sha }, callback)
  end)
end

local function scratch(text, name, path)
  local buf = scratch_buffer({
    bufhidden = "wipe",
    name = function(id)
      return "git-tools://" .. id .. "/" .. name .. "/" .. path
    end,
  })
  local parsed = require("git_tools.hunks").text(text)
  if text:find("\0", 1, true) then
    parsed.lines = { "Binary content: use the Git patch preview or an external viewer." }
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, parsed.lines)
  vim.bo[buf].filetype = vim.filetype.match({ filename = path }) or ""
  vim.bo[buf].endofline = parsed.eol
  vim.bo[buf].modifiable = false
  return buf
end

function View:alive()
  return not self.closed and (not self.tab or api.nvim_tabpage_is_valid(self.tab))
end

function View:failed(err)
  git.notify(err)
  if not self.tab then
    self:cleanup()
  end
end

function View:can_publish()
  if api.nvim_get_current_tabpage() == (self.tab or self.origin_tab) then
    return true
  end
  if not self.tab then
    self:cleanup()
  end
  return false
end

function View:move_file(direction)
  if self.panel_items ~= self.items then
    return
  end
  local rows = self.panel_rows
  local current = self.panel_file_rows[self.selection_index] or api.nvim_win_get_cursor(self.panel_win)[1]
  for offset = 1, #rows do
    local node = rows[(current - 1 + direction * offset) % #rows + 1]
    if node.index and node.index ~= self.selection_index then
      return self:select(node.index, true)
    end
  end
end
function View:next_file()
  return self:move_file(1)
end
function View:previous_file()
  return self:move_file(-1)
end
function View:cleanup()
  if self.closed then
    return
  end
  self.closed = true
  self.task:close()
  if self.list_task then
    self.list_task:close()
  end
  if self.selection_task then
    self.selection_task:close()
  end
  if self.view then
    self.view:detach()
  end
  if self.panel_footer then
    self.panel_footer:close()
  end
  if self.group then
    api.nvim_del_augroup_by_id(self.group)
  end
  M.active[self] = nil
end
local function close_view(view)
  if view.tab and api.nvim_tabpage_is_valid(view.tab) then
    local previous = api.nvim_get_current_tabpage()
    api.nvim_set_current_tabpage(view.tab)
    local ok, err = pcall(vim.cmd, "tabclose")
    if api.nvim_tabpage_is_valid(previous) and previous ~= view.tab then
      api.nvim_set_current_tabpage(previous)
    end
    if not ok then
      return nil, err
    end
  end
  view:cleanup()
  return true
end

function View:close()
  local closed, err = close_view(self)
  if not closed then
    git.notify(err)
  end
  return closed
end

function View:decorate_panel()
  if not self:alive() or not api.nvim_buf_is_loaded(self.panel) then
    return
  end

  local icons = package.loaded["theme_tools.icons"]
  local get_icon = type(icons) == "table" and icons.get
  api.nvim_buf_clear_namespace(self.panel, panel_rows_ns, 0, -1)

  for index, node in ipairs(self.panel_rows or {}) do
    local row = index - 1
    api.nvim_buf_set_extmark(self.panel, panel_rows_ns, row, node.highlight_start, {
      end_col = node.highlight_end,
      hl_group = node.highlight,
    })

    if type(get_icon) == "function" then
      local icon, hl = get_icon(node.children and "directory" or "file", node.path)
      if icon and icon ~= "" then
        api.nvim_buf_set_extmark(self.panel, panel_rows_ns, row, node.icon_col, {
          virt_text = { { icon .. " ", hl } },
          virt_text_pos = "inline",
          hl_mode = "combine",
        })
      end
    end
  end
end

function View:highlight_panel_selection()
  api.nvim_buf_clear_namespace(self.panel, panel_ns, 0, -1)
  local row = self.panel_file_rows[self.current_index]
  if row and self.panel_items[self.current_index] == self.current then
    api.nvim_buf_set_extmark(self.panel, panel_ns, row - 1, 0, { line_hl_group = "GitToolsCompareSelected" })
    return row
  end
end

function View:render_panel()
  self.panel_rows, self.panel_file_rows = tree.rows(self.tree, self.collapsed)
  local lines = {}
  for row, node in ipairs(self.panel_rows) do
    local indent = string.rep("  ", node.depth)
    local name = vim.fn.strtrans(node.name)
    if node.children then
      local marker = self.collapsed[node.path] and "▸ " or "▾ "
      lines[row] = indent .. marker .. name
      node.icon_col = #indent + #marker
      node.highlight_start, node.highlight_end = #indent, #lines[row]
      node.highlight = "GitToolsCompareDirectory"
    else
      local badge = panel_badge(self.items[node.index])
      lines[row] = indent .. " " .. badge .. "  " .. name
      node.highlight_start, node.highlight_end = #indent + 1, #indent + 1 + #badge
      node.highlight = panel_badge_colors[badge:sub(1, 1)] or "GitToolsCompareChange"
      node.icon_col = node.highlight_end + 2
    end
  end
  if #lines == 0 then
    local hints = {}
    for _, binding in ipairs(self.panel_keymap) do
      if binding.primary == "refresh" or binding.primary == "close" then
        hints[#hints + 1] = panel_key_hint(binding.lhs, binding.hint)
      end
    end
    lines = { "No changed files." .. (#hints > 0 and " " .. table.concat(hints, "; ") or "") }
  end
  vim.bo[self.panel].modifiable = true
  api.nvim_buf_set_lines(self.panel, 0, -1, false, lines)
  vim.bo[self.panel].modifiable = false
  self.panel_items = self.items
  self:highlight_panel_selection()
  self:decorate_panel()
  local count = #self.items
  self.panel_footer:update({ right = count .. (count == 1 and " file" or " files") })
end

function View:panel_row()
  if self.panel_items == self.items then
    local row = api.nvim_win_get_cursor(self.panel_win)[1]
    return self.panel_rows[row], row
  end
end

function View:open_panel_row()
  local node, row = self:panel_row()
  if not node then
    return
  end
  if node.children then
    self.collapsed[node.path] = not self.collapsed[node.path] or nil
    self:render_panel()
    api.nvim_win_set_cursor(self.panel_win, { row, 0 })
    return true
  end
  return self:select(node.index)
end

local function change_snapshot(item)
  if item then
    return {
      path = item.path,
      old_path = item.old_path,
      file = item.file,
      kind = item.kind,
      status = item.status,
    }
  end
end

function View:run_panel_action(action)
  local spec = compare.actions[action]
  assert(spec, "Unknown Git compare panel action: " .. tostring(action))
  if not self:alive() or not api.nvim_win_is_valid(self.panel_win) then
    return false
  end
  return self[spec.method](self) == true
end

function View:panel_context()
  local node = self:panel_row()
  local row
  if node then
    row = { path = node.path, kind = node.children and "directory" or "file" }
    if node.children then
      row.collapsed = self.collapsed[node.path] == true
    else
      row.item = change_snapshot(self.items[node.index])
    end
  end

  return {
    root = self.repo.root,
    tab = self.tab,
    win = self.panel_win,
    buf = self.panel,
    row = row,
    current = change_snapshot(self.current),
    run = function(action)
      return self:run_panel_action(action)
    end,
  }
end

function View:run_panel_binding(binding)
  for _, action in ipairs(binding.actions) do
    if not self:alive() or not api.nvim_win_is_valid(self.panel_win) then
      return
    end
    local handled
    if type(action) == "function" then
      handled = action(self:panel_context())
    else
      handled = self:run_panel_action(action)
    end
    if handled == true then
      return
    end
  end
end

function View:attach_pane(win, resolve_conflict)
  local pane = self.view:attach_window(win, { win_options = { winfixwidth = false } })
  pane:map("n", "<Tab>", function()
    self:next_file()
  end, { desc = "Show next changed file", silent = true })
  pane:map("n", "<S-Tab>", function()
    self:previous_file()
  end, { desc = "Show previous changed file", silent = true })
  pane:map("n", "<M-z>", function()
    self.wrap = not self.wrap
    for _, window in ipairs(self.windows) do
      if api.nvim_win_is_valid(window) then
        vim.wo[window].wrap = self.wrap
      end
    end
  end, { desc = "Toggle diff wrapping", silent = true })
  pane:map("n", "q", function()
    self:close()
  end, { desc = "Close Git diff view", silent = true })
  pane:map("n", "<leader>gp", function()
    api.nvim_set_current_win(self.panel_win)
  end, { desc = "Focus Git file list", silent = true })

  if not resolve_conflict then
    return
  end
  local conflict = require("git_tools.conflict")
  for key, kind in pairs({ co = "ours", ct = "theirs", cb = "both" }) do
    pane:map("n", key, function()
      conflict.choose(kind, self.result)
    end, { desc = "Choose " .. kind .. " conflict changes", silent = true })
  end
  pane:map("n", "]x", function()
    conflict.nav("next")
  end, { desc = "Next conflict", silent = true })
  pane:map("n", "[x", function()
    conflict.nav("prev")
  end, { desc = "Previous conflict", silent = true })
  pane:map("n", "S", function()
    self:resolve()
  end, { desc = "Save and stage resolved file", silent = true })
  pane:map("n", "<leader>gb", function()
    local item, result = self.current, self.result
    M.blob(self.task, self.repo, ":1", item.path, function(err, content)
      if err then
        git.notify(err)
      else
        require("git_tools.ui").scratch(git.lines(content), "base/" .. item.path, vim.bo[result].filetype)
      end
    end)
  end, { desc = "Show conflict base version", silent = true })
end

function View:layout(merge)
  if not self.tab then
    vim.cmd("tabnew")

    self.tab, self.panel = api.nvim_get_current_tabpage(), api.nvim_get_current_buf()
    self.panel_win = api.nvim_get_current_win()
    self.view = tab_view.attach(self.tab, {
      on_close = function()
        self:cleanup()
      end,
    })

    vim.bo[self.panel].buftype = "nofile"
    vim.bo[self.panel].buflisted = false
    vim.bo[self.panel].bufhidden = "wipe"
    vim.bo[self.panel].swapfile = false
    api.nvim_buf_set_name(self.panel, "git-tools://" .. self.panel .. "/files")

    local panel_opts = {
      winfixwidth = true,
      number = false,
      relativenumber = false,
      signcolumn = "no",
      foldcolumn = "0",
      statuscolumn = "",
      wrap = false,
      list = false,
      spell = false,
      cursorline = true,
      winbar = "%=Changed Files%=",
    }
    local panel = self.view:attach_window(self.panel_win, {
      keymap_scope = "buffer",
      win_options = panel_opts,
    })

    require("git_tools.diff.theme").compare_panel(self.panel_win)

    self.group = api.nvim_create_augroup("GitToolsView" .. self.panel, { clear = true })

    api.nvim_create_autocmd("User", {
      group = self.group,
      pattern = { "ThemeToolsReady", "ThemeToolsIconsChanged" },
      callback = function()
        self:decorate_panel()
      end,
    })

    api.nvim_create_autocmd("VimResized", {
      group = self.group,
      callback = function()
        if self:alive() then
          self:resize()
        end
      end,
    })

    local hints = {}
    for _, binding in ipairs(self.panel_keymap) do
      panel:map("n", binding.lhs, function()
        self:run_panel_binding(binding)
      end, { desc = binding.desc, silent = true })

      hints[#hints + 1] = panel_key_hint(binding.lhs, binding.hint)
    end

    self.panel_footer = footer.attach(self.panel_win, {
      left = #hints > 0 and " " .. table.concat(hints, "  ") or "",
    })
  end

  if self.merge ~= merge or not self.windows then
    for _, win in ipairs(self.windows or {}) do
      if api.nvim_win_is_valid(win) then
        api.nvim_win_close(win, false)
      end
    end

    self.windows, self.merge = {}, merge

    -- Buffer and window autocmds may change focus as the panes open.
    local anchor = self.panel_win
    for index = 1, merge and 3 or 2 do
      local buf = scratch_buffer({ bufhidden = "wipe" })
      local win = api.nvim_open_win(buf, false, { win = anchor, split = "right" })
      self.windows[index] = win
      self:attach_pane(win, merge and index == 2)
      anchor = win
    end

    self:resize()
  end

  if self.panel_items ~= self.items then
    self:render_panel()
  end
end

local function revision_pane(revision, path, title)
  return {
    revision = revision,
    path = path,
    title = title or (revision and revision:sub(1, 10) or "Empty"),
  }
end

local function comparison_panes(view, item)
  local old_path = item.old_path or item.path
  if item.kind == "conflict" then
    local ours = revision_pane(":2", old_path, "Ours")
    local result = { file = item.file, title = "Result · editable" }
    local theirs = revision_pane(":3", item.path, "Theirs")
    return { ours, result, theirs }, 2
  end
  if item.kind == "staged" then
    local from = revision_pane(view.head, old_path, "HEAD")
    local to = revision_pane(":0", item.path, "Index")
    return { from, to }, 2
  end
  if view.from or view.opts.commit then
    local from = revision_pane(view.from, old_path, view.opts.from)
    local to = revision_pane(view.to, item.path, view.opts.to)
    return { from, to }, 2
  end
  local from = { file = item.file, title = "Working tree · editable" }
  local to = revision_pane(view.to or ":0", old_path, view.opts.to or "Index")
  return { from, to }, 1
end

local function read_panes(task, repo, panes, callback)
  local texts = {}
  local function read(index)
    if task.cancelled then
      return
    end
    local pane = panes[index]
    if not pane then
      callback(nil, texts)
    elseif pane.file then
      read(index + 1)
    else
      M.blob(task, repo, pane.revision, pane.path, function(err, text)
        if err then
          callback(err)
          return
        end
        texts[index] = text
        read(index + 1)
      end)
    end
  end
  read(1)
end

function View:select(index, keep_focus)
  if not self:alive() then
    return
  end

  local item = self.items[index]
  if not item then
    return
  end

  if self.selection_task then
    self.selection_task:close()
  end

  local task = git.task()
  self.selection_task = task
  self.selection_index = index
  local panes, result_index = comparison_panes(self, item)
  local merge = item.kind == "conflict"
  read_panes(task, self.repo, panes, function(err, texts)
    if task.cancelled or not self:alive() then
      return
    end
    if err then
      self:failed(err)
      return
    end
    if not self:can_publish() then
      return
    end
    local focused = api.nvim_get_current_win()
    self:layout(merge)
    local buffers = {}
    for i, pane in ipairs(panes) do
      if not pane.file then
        buffers[i] = scratch(texts[i], pane.title, item.path)
      elseif merge or vim.fn.filereadable(pane.file) == 1 or vim.fn.bufnr(pane.file) ~= -1 then
        buffers[i] = vim.fn.bufadd(pane.file)
        vim.fn.bufload(buffers[i])
      else
        buffers[i] = scratch("", "deleted", item.path)
      end
    end
    local result = buffers[result_index]
    for i, win in ipairs(self.windows) do
      api.nvim_win_call(win, function()
        vim.cmd("diffoff")
      end)
      api.nvim_win_set_buf(win, buffers[i])
      -- A reused buffer can restore its own window-local highlight mappings.
      require("git_tools.diff.theme").window(win)
      api.nvim_win_call(win, function()
        vim.cmd("diffthis")
      end)
      vim.wo[win].wrap = self.wrap
      vim.wo[win].number = true
      vim.wo[win].relativenumber = false
      -- Native diff underlines changed text when CursorLine covers the text area.
      vim.wo[win].cursorlineopt = "number"
      vim.wo[win].statuscolumn = ""
      vim.wo[win].signcolumn = "no"
      vim.wo[win].foldcolumn = "1"
      vim.wo[win].winbar = "%#GitToolsDiffHunk# " .. bar(panes[i].title) .. "%*  %<" .. bar(item.path)
    end
    self.current, self.result, self.current_index = item, result, index
    local row = self:highlight_panel_selection()
    if row then
      api.nvim_win_set_cursor(self.panel_win, { row, 0 })
    end
    if keep_focus and api.nvim_win_is_valid(focused) then
      api.nvim_set_current_win(focused)
    else
      local focus_index = merge and result_index or 1
      api.nvim_set_current_win(self.windows[focus_index])
    end
    -- Window setup and focus callbacks have run. Verify the resulting columns.
    self:ensure_pane_order()
    if self.opts.on_ready then
      self.opts.on_ready(self)
    end
  end)
  return true
end
function View:resolve(callback)
  if not self.current or self.current.kind ~= "conflict" then
    return
  end
  local buf, item = self.result, self.current
  if require("git_tools.conflict").has_markers(api.nvim_buf_get_lines(buf, 0, -1, false)) then
    (callback or git.notify)("Conflict markers remain in the result")
    return
  end
  local ok, err = pcall(api.nvim_buf_call, buf, function()
    vim.cmd("write")
  end)
  if not ok then
    (callback or git.notify)(err)
    return
  end
  if require("git_tools.conflict").has_markers(api.nvim_buf_get_lines(buf, 0, -1, false)) then
    (callback or git.notify)("Save hook introduced conflict markers")
    return
  end
  git.run(self.task, self.repo.root, { "add", "--", item.path }, function(add_err)
    if callback then
      callback(add_err)
    elseif add_err then
      git.notify(add_err)
    else
      vim.notify("Saved and staged resolution: " .. item.path)
    end
    if not add_err and self:alive() then
      self:refresh()
    end
  end)
end
function View:refresh()
  if not self:alive() then
    return
  end
  if self.list_task then
    self.list_task:close()
  end
  if self.selection_task then
    self.selection_task:close()
  end
  local task = git.task()
  self.list_task = task
  local function loaded(err, items)
    if task.cancelled or not self:alive() then
      return
    end
    if err then
      self:failed(err)
      return
    end
    if not self.tab and not self:can_publish() then
      return
    end
    self.items = items
    if not self.from and not self.opts.commit and not self.opts.staged and not self.opts.merge then
      local seen = {}
      for _, item in ipairs(items) do
        if item.kind ~= "staged" then
          seen[item.path] = true
        end
      end
      for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and vim.bo[buf].modified then
          local name = api.nvim_buf_get_name(buf)
          local path = name ~= "" and git.path(self.repo, name) or nil
          if path and not seen[path] then
            self.items[#self.items + 1] = { kind = "unstaged", path = path, file = name, text = "buffer    B " .. path }
            seen[path] = true
          end
        end
      end
    end
    if self.opts.include_unchanged and self.opts.path and #items == 0 then
      self.items = {
        {
          kind = "unstaged",
          path = self.opts.path,
          file = self.repo.root .. "/" .. self.opts.path,
          text = self.opts.path,
        },
      }
    end
    if self.opts.path then
      self.items = vim.tbl_filter(function(item)
        return item.path == self.opts.path
      end, items)
    end
    self.selection_index = nil
    self.tree = tree.build(self.items)
    local rows = tree.rows(self.tree, self.collapsed)
    for _, node in ipairs(rows) do
      if node.index then
        self:select(node.index)
        return
      end
    end
    local opening = not self.tab
    self:layout(#self.items > 0 and self.merge or false)
    if opening and not self.opts.merge then
      api.nvim_set_current_win(self.windows[1])
    end
  end
  if not self.opts.to and not self.opts.commit then
    repository.status(task, self.repo, function(err, items)
      if err then
        loaded(err)
        return
      end
      if self.opts.staged then
        items = vim.tbl_filter(function(item)
          return item.kind == "staged"
        end, items)
      end
      if self.opts.merge then
        items = vim.tbl_filter(function(item)
          return item.kind == "conflict"
        end, items)
      end
      loaded(nil, items)
    end)
    return true
  end
  local args
  if self.opts.commit and not self.from then
    args = { "diff-tree", "--root", "--no-commit-id", "-r", "--name-status", "-z", self.to }
  else
    args = { "diff", "--name-status", "-z", "--find-renames", self.from or self.to }
    if self.from then
      args[#args + 1] = self.to
    end
  end
  args[#args + 1] = "--"
  if self.opts.path then
    args[#args + 1] = self.opts.path
  end
  git.run(task, self.repo.root, args, function(err, output)
    loaded(err, not err and M.parse_names(output, self.repo.root) or nil)
  end)
  return true
end

local function active_view()
  for view in pairs(M.active) do
    if view:alive() and (view.tab or api.nvim_tabpage_is_valid(view.origin_tab)) then
      return view
    end
    view:cleanup()
  end
end

function M.open(opts)
  opts = require("git_tools.diff.window").options(opts)
  assert(not opts.from or opts.to or opts.commit, "GitTools compare requires 'to' when 'from' is set")
  local active = active_view()
  if active then
    local reason = active.tab and "Close the existing Git compare tab before opening another"
      or "Git compare is opening"
    vim.notify(reason, vim.log.levels.INFO, { title = "Git tools" })
    return nil, reason
  end
  local view = setmetatable({
    opts = opts,
    panel_keymap = vim.deepcopy(compare.panel_keymap),
    wrap = opts.wrap,
    task = git.task(),
    items = {},
    collapsed = {},
    origin_tab = api.nvim_get_current_tabpage(),
  }, View)
  M.active[view] = true

  git.discover(view.task, opts, function(err, repo)
    if err then
      git.notify(err)
      view:cleanup()
      return
    end

    view.repo = repo
    local history = require("git_tools.history")
    if opts.path and opts.path:sub(1, 1) == "/" then
      local relative, path_err = git.path(repo, opts.path)
      if path_err then
        git.notify(path_err)
        view:cleanup()
        return
      end
      opts.path = relative
    end

    if opts.commit then
      history.resolve(view.task, repo, opts.commit, function(commit_err, sha)
        if commit_err then
          git.notify(commit_err)
          view:cleanup()
          return
        end
        view.to = sha
        git.run(view.task, repo.root, { "rev-list", "--parents", "-n", "1", sha }, function(parent_err, output)
          if parent_err then
            git.notify(parent_err)
            view:cleanup()
            return
          end
          view.from = output:match("^%x+ (%x+)")
          view:refresh()
        end)
      end)
    elseif opts.to then
      history.resolve(view.task, repo, opts.from or opts.to, function(revision_err, sha)
        if revision_err then
          git.notify(revision_err)
          view:cleanup()
          return
        end
        if not opts.from then
          view.to = sha
          view:refresh()
          return
        end
        view.from = sha
        history.resolve(view.task, repo, opts.to, function(to_err, to)
          if to_err then
            git.notify(to_err)
            view:cleanup()
          else
            view.to = to
            view:refresh()
          end
        end)
      end)
    else
      history.resolve(view.task, repo, "HEAD", function(_, sha)
        view.head = sha
        view:refresh()
      end)
    end
  end)

  return view
end

function M.toggle(opts)
  local view = active_view()
  if view and view.tab then
    if view.tab == api.nvim_get_current_tabpage() then
      view:close()
      return
    end
    api.nvim_set_current_tabpage(view.tab)
    return view
  end

  return M.open(opts)
end

function M.close_all()
  local views, tabs = vim.tbl_keys(M.active), {}
  for _, view in ipairs(views) do
    if view.tab then
      tabs[view.tab] = view
    end
  end

  local current = api.nvim_get_current_tabpage()
  local destination = current
  while tabs[destination] do
    destination = tabs[destination].origin_tab
  end
  if not api.nvim_tabpage_is_valid(destination) then
    for _, tab in ipairs(api.nvim_list_tabpages()) do
      if not tabs[tab] then
        destination = tab
        break
      end
    end
  end
  if not api.nvim_tabpage_is_valid(destination) then
    return nil, "No editing tab is available outside GitTools Compare"
  end
  if destination ~= current then
    api.nvim_set_current_tabpage(destination)
  end

  for _, view in ipairs(views) do
    local closed, err = close_view(view)
    if not closed then
      return nil, err
    end
  end
  return true
end

function M.dispose()
  for _, view in ipairs(vim.tbl_keys(M.active)) do
    view:close()
    if not view.closed then
      view:cleanup()
    end
  end
end

return M
