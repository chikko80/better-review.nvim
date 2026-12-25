-- Ties it together: opens a merge request, prepares its folder, and does what the keys say.
local git = require("review.git")
local gitlab = require("review.gitlab")
local marks = require("review.marks")
local view_module = require("review.view")

local M = {}
local reviews = {} ---@type table<string, table> by merge request

local USAGE = "Use :Review, :Review 90 or :Review <link to a merge request>"

local function warn(message)
  vim.notify(message, vim.log.levels.WARN)
end

local Review = {}
Review.__index = Review

---The lines above the file list, and the list
function Review:show_info()
  local folder, files = self.folder, self.view.files
  local reviewed = #vim.tbl_filter(function(file)
    return file.reviewed
  end, files)
  self.view.info = {
    { self.view.title, "ReviewPath" },
    { "folder: " .. folder.text, folder.bad and "ReviewRed" or "ReviewMuted" },
    { #files > 0 and ("reviewed: %d of %d"):format(reviewed, #files) or "", "ReviewMuted" },
    { "", "ReviewMuted" },
  }
  self.view:render_files()
end

function Review:set_folder(folder)
  self.folder = folder
  self:show_info()
end

function Review:toggle_reviewed()
  local file = self.view:file()
  if not file then
    return warn("There is no file here")
  end
  marks.set(self.id, file, not file.reviewed)
  local win, cursor = vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0)
  self:show_info()
  self.view:marked(file)
  if win == self.view.win.files then
    vim.api.nvim_win_set_cursor(win, cursor)
  end
end

function Review:fail(err)
  if #self.view.files == 0 then
    self.view:show({}, "Cannot show this merge request: " .. err)
  end
  vim.notify(err, vim.log.levels.ERROR)
end

function Review:load()
  local mr, root = self.mr, self.repo.root
  local function step(fn)
    return function(err, result)
      if self.view.closed or mr ~= self.mr then
        return
      elseif err then
        return self:fail(err)
      end
      fn(result)
    end
  end
  git.ensure(root, self.iid, { mr.base, mr.head }, step(function()
    git.diff(root, mr.base, mr.head, step(function(files)
      marks.load(self.id, files)
      for _, file in ipairs(files) do
        self.view.folded[file.path] = file.reviewed or nil
      end
      self.view:show(files, #files == 0 and "No changes" or nil)
      self:show_info()
    end))
  end))
end

function Review:prepare_folder()
  local head = self.mr.head
  self:set_folder({ text = "preparing…" })
  git.worktree(self.repo.root, self.iid, head, function(err, path, actual)
    if self.view.closed or head ~= self.mr.head then
      return
    elseif err then
      self:set_folder({ text = "failed, no gd", bad = true, err = "No folder for gd: " .. err })
      warn(self.folder.err)
    elseif actual ~= head then
      self:set_folder({ text = "on another commit", bad = true, path = path })
      warn(("%s is at %s, but !%d is at %s, so gd may be off. Update that folder yourself."):format(
        path, actual:sub(1, 8), self.iid, head:sub(1, 8)))
    else
      self:set_folder({ text = "ready", path = path })
    end
    if self.waiting then
      self.waiting()
    end
  end)
end

---Asks GitLab for the current commits. The diff is already on screen if they were known from last time.
function Review:fetch()
  gitlab.mr(self.repo, self.iid, function(err, mr)
    if self.view.closed then
      return
    elseif err then
      self:set_folder({ text = "failed, no gd", bad = true, err = "No folder for gd: " .. err })
      return self:fail(err)
    end
    local before = self.mr
    self.mr = mr
    self.view.title = ("!%d %s"):format(self.iid, mr.title)
    if not before or before.head ~= mr.head or before.base ~= mr.base or #self.view.files == 0 then
      self:load()
    else
      self.mr = before -- the same, and a running load() compares it
    end
    self:prepare_folder()
  end)
end

function Review:definition()
  local view = self.view
  local row, side = view:row()
  if not (row and row[side]) then
    return warn("There is no code here")
  elseif row.change and side == "old" then
    return warn("This line was removed, so there is nothing to follow in the new code")
  end
  local win, cursor = vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0)
  local function still_here()
    return not view.closed
      and vim.api.nvim_get_current_win() == win
      and view:row() == row
      and vim.deep_equal(vim.api.nvim_win_get_cursor(win), cursor)
  end
  if not self.folder.path then
    if self.folder.err then
      return warn(self.folder.err)
    end
    vim.notify("The folder is still being prepared, will jump when it is ready")
    self.waiting = function()
      self.waiting = nil
      if still_here() then
        self:definition()
      end
    end
    return
  end
  local path = vim.fs.joinpath(self.folder.path, row.file.path)
  if not vim.uv.fs_stat(path) then
    return warn("Not in the review's folder: " .. path)
  end
  require("review.lsp").definition({
    path = path,
    line = row.new,
    text = row.file.new_lines[row.new],
    col = cursor[2],
    still_here = still_here,
    go = function(spot)
      self:go_to(spot)
    end,
  })
end

---The path inside of the review's folder, if it is in there
function Review:relative(path)
  local folder, real = vim.uv.fs_realpath(self.folder.path), vim.uv.fs_realpath(path)
  return folder and real and vim.fs.relpath(folder, real)
end

---Shows a definition: in the review if it has that file, else in a floating window over it.
---@param spot review.Spot
function Review:go_to(spot)
  local view, path = self.view, self:relative(spot.path)
  if path and view:go_to_line(path, spot.line, spot.col, spot.lines[spot.line]) then
    return self.peek and self.peek:close()
  end
  if not (self.peek and self.peek:is_open()) then
    self.peek = require("review.peek").new({
      title = function(file)
        return self:relative(file) or vim.fn.fnamemodify(file, ":~")
      end,
      definition = function(peek)
        local from = vim.deepcopy(peek:spot())
        require("review.lsp").definition({
          path = from.path, line = from.line, text = from.lines[from.line], col = from.col,
          still_here = function()
            if not peek:is_open() or vim.api.nvim_get_current_win() ~= peek.win then
              return false
            end
            local now = peek:spot()
            return now.path == from.path and now.line == from.line and now.col == from.col
          end,
          go = function(next_spot)
            self:go_to(next_spot)
          end,
        })
      end,
      edit = function(file)
        view:open_code(function()
          vim.cmd("normal! m'")
          vim.cmd.edit(vim.fn.fnameescape(file.path))
          vim.api.nvim_win_set_cursor(0, { file.line, file.col })
          vim.cmd("normal! zz")
        end)
      end,
    })
  end
  self.peek:show(spot)
end

local keys -- modes, key, action, description

local function help()
  local lines = {}
  for _, key in ipairs(keys) do
    lines[#lines + 1] = ("  %-6s %s"):format(key[2], key[4])
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
  vim.api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded", title = " Review keys ",
    width = 66, height = #lines,
    row = math.max(0, math.floor((vim.o.lines - #lines) / 2) - 1), col = math.max(0, math.floor((vim.o.columns - 66) / 2)),
  })
  for _, lhs in ipairs({ "q", "<Esc>", "?" }) do
    vim.keymap.set("n", lhs, "<cmd>close<cr>", { buffer = buf, nowait = true })
  end
end

local function view_key(method, ...)
  local args = { ... }
  return function(view)
    view[method](view, unpack(args))
  end
end

keys = {
  { { "n", "x" }, "}", view_key("jump", "file", 1), "next file" },
  { { "n", "x" }, "{", view_key("jump", "file", -1), "previous file" },
  { { "n", "x" }, ")", view_key("jump", "change", 1), "next change" },
  { { "n", "x" }, "(", view_key("jump", "change", -1), "previous change" },
  { { "n", "x" }, "]c", view_key("jump", "change", 1), "next change" },
  { { "n", "x" }, "[c", view_key("jump", "change", -1), "previous change" },
  { "n", "<CR>", view_key("toggle"), "whole file / only changes; on hidden lines: show them" },
  { "n", "r", function(view)
    view.review:toggle_reviewed()
  end, "file is reviewed / not reviewed" },
  { "n", "gd", function(view)
    view.review:definition()
  end, "go to definition, Ctrl-o comes back" },
  { "n", "<Tab>", view_key("switch_window"), "file list / old half / new half" },
  { "n", "q", view_key("close"), "close the review" },
  { "n", "?", help, "this help" },
}

---Notes the open reviews in a global: `:restart` saves those with the session ('sessionoptions' has "globals").
local function remember()
  local links = {}
  for _, review in pairs(reviews) do
    if not review.view.closed then
      links[#links + 1] = ("https://%s/%s/-/merge_requests/%d"):format(review.repo.host, review.repo.path, review.iid)
    end
  end
  vim.g.ReviewOpen = #links > 0 and table.concat(links, " ") or nil
end

---The session brings back the review's tab too, but with nothing in it.
function M.close_empty_tabs()
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local empty = vim.iter(vim.api.nvim_tabpage_list_wins(tab)):all(function(win)
      local buf = vim.api.nvim_win_get_buf(win)
      return vim.api.nvim_buf_get_name(buf) == "" and vim.bo[buf].buftype == "" and not vim.bo[buf].modified
    end)
    if empty and #vim.api.nvim_list_tabpages() > 1 then
      vim.cmd("tabclose " .. vim.api.nvim_tabpage_get_number(tab))
    end
  end
end

---Opens the reviews again that were open before `:restart`.
function M.reopen()
  for link in (vim.g.ReviewOpen or ""):gmatch("%S+") do
    M.command(link)
  end
end

local function open(repo, iid)
  local id = ("%s/%s!%d"):format(repo.host, repo.path, iid)
  local review = reviews[id]
  if review and not review.view.closed then
    review.view:focus()
    return review:fetch()
  end
  local mr = gitlab.cached(repo, iid)
  local view = view_module.open(mr and ("!%d %s"):format(iid, mr.title) or "!" .. iid, keys)
  review = setmetatable({ id = id, repo = repo, iid = iid, mr = mr, view = view }, Review)
  view.review, reviews[id] = review, review
  view.on_close = remember
  remember()
  view:show({}, "Loading…")
  review:set_folder({ text = "waiting for GitLab" })
  review:fetch()
  if mr then
    review:load()
  end
end

local function select(repo)
  vim.notify("Getting the open merge requests…")
  gitlab.open_mrs(repo, function(err, mrs)
    if err then
      return vim.notify(err, vim.log.levels.ERROR)
    elseif #mrs == 0 then
      return vim.notify("No open merge requests in " .. repo.path)
    end
    vim.ui.select(mrs, {
      prompt = "Open merge requests",
      format_item = function(mr)
        return ("!%d  %s  (%s)"):format(mr.iid, mr.title, mr.author)
      end,
    }, function(mr)
      if mr then
        open(repo, mr.iid)
      end
    end)
  end)
end

---The checkout of a linked project: here, or a folder in or next to this one.
local function checkout_of(here, host, path)
  if here and here.host == host and here.path == path then
    return here
  end
  local name = vim.fs.basename(path)
  local cwd = vim.fn.getcwd()
  for _, parent in ipairs({ cwd, vim.fs.dirname(here and here.root or cwd) }) do
    local dir = vim.fs.joinpath(parent, name)
    local repo = vim.fn.isdirectory(dir) == 1 and git.repo(dir)
    if repo and repo.host == host and repo.path == path then
      return repo
    end
  end
end

---@param arg string number, link, or empty to pick one
function M.command(arg)
  arg = vim.trim(arg)
  local repo = git.repo(vim.fn.getcwd())
  local host, path, iid = arg:match("^https?://([^/]+)/(.-)/%-/merge_requests/(%d+)")
  if host then
    repo = checkout_of(repo, host, path)
    if not repo then
      return warn(("No checkout of %s found here. Start nvim in it, or in the folder next to it."):format(path))
    end
  else
    iid = arg:match("^!?(%d+)$")
    if not iid and arg ~= "" then
      return warn(USAGE)
    elseif not repo then
      return warn("This folder is not a git checkout with an `origin`")
    end
  end
  if iid then
    open(repo, tonumber(iid))
  else
    select(repo)
  end
end

return M
