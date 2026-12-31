-- Ties it together: opens a merge request (on GitHub a pull request, but the code says merge request), prepares its folder, and does what the keys say.
-- A review of local changes has `against` (the default branch) and no `iid`; nothing of it may ask GitLab or GitHub.
-- One of whole files (`:Review file`) is like that too, with `whole`: there are no changes and no commits in it.
local actions = require("better-review.actions")
local chapters = require("better-review.chapters")
local chat = require("better-review.chat")
local commits = require("better-review.commits")
local diff = require("better-review.diff")
local drafts = require("better-review.drafts")
local forge_of = require("better-review.forge")
local git = require("better-review.git")
local keymap = require("better-review.keys")
local marks = require("better-review.marks")
local menu = require("better-review.menu")
local progress = require("better-review.progress")
local real_code = require("better-review.real_code")
local status = require("better-review.status")
local store = require("better-review.store")
local tests = require("better-review.tests")
local view_module = require("better-review.view")
local whole = require("better-review.whole")

local M = {}

for name, value in pairs(store.read("settings")) do -- what was toggled last, also in an earlier nvim
  vim.g["review_" .. name] = value
end

local function set(name, value)
  vim.g["review_" .. name] = value
  store.write("settings", nil, vim.tbl_extend("force", store.read("settings"), { [name] = value }))
end

local SETTINGS = {
  "keys", "claude_config", "claude_command", "claude_model", "claude_effort", "chapters_tree", "projects", "rex_session",
  -- How it starts, each has a key to switch it
  "one_file", "one_column", "map", "hide_reviewed", "hide_drafts", "hide_commits", "real_code", "hide_comments", "fold_tests", "skip_moved_files", "ignore_space", "grey_unfolded",
}

---Nobody has to call it. What was toggled last counts more, as with `vim.g.review_<name>`.
---@param opts table<string, any>? see "Settings" in the README
function M.setup(opts)
  local toggled = store.read("settings")
  for name, value in pairs(opts or {}) do
    if not vim.tbl_contains(SETTINGS, name) then
      vim.notify(("better-review.nvim: there is no setting `%s`"):format(name), vim.log.levels.WARN)
    elseif toggled[name] == nil then
      vim.g["review_" .. name] = value
    end
  end
end

local reviews = {} ---@type table<string, table> by merge request

local USAGE = "Use :Review, :Review 90, :Review <link to a merge or pull request>, :Review all, :Review local or :Review file"

---How to see all commits again
local function all_commits()
  return ("%s, then %s"):format(keymap.show("commits"), keymap.show("commit_all"))
end

local function warn(message)
  vim.notify(message, vim.log.levels.WARN)
end

local Review = {}
Review.__index = Review

---What it is about, all of it
function Review:everything()
  return self.whole and "all these files" or self.against and "all local changes" or "the whole " .. self.forge.what
end

---@return integer threads that keep it from being merged
function Review:count_open()
  return #vim.tbl_filter(function(thread)
    return thread.resolvable and not thread.optional and not thread.resolved
  end, drafts.merge(self.threads, {}, {}, self.changes))
end

---The lines above the file list, and the list
function Review:show_info()
  local folder = self.folder
  self.view.info = {
    { self.view.title, "ReviewPath" },
    { self.whole and "whole files, no changes" or self.against and "not in " .. self.against or "folder: " .. folder.text, folder.bad and "ReviewRed" or "ReviewMuted" },
    { "", "ReviewMuted", counts = true }, -- see View:count_reviewed()
    { "", "ReviewMuted" },
  }
  if self.elsewhere > 0 then
    table.insert(self.view.info, 4, { ("%d comment%s on other commits"):format(self.elsewhere, self.elsewhere == 1 and "" or "s"), "ReviewMuted" })
  end
  if self.session then
    table.insert(self.view.info, 3, { ("session: %s, %s"):format(self.session.name, require("better-review.agents").status(self.session)[1]), "ReviewMuted" })
  end
  if self.merge and self.shown_fetch then -- else the open threads are not known yet
    for i, problem in ipairs(require("better-review.merge").info(self.merge, self:count_open())) do
      table.insert(self.view.info, #self.view.info, problem.bar and problem or { (i == 1 and "merge: " or "       ") .. problem[1], problem[2] })
    end
  end
  if self.place then
    local at, below = self.place, self.place.below
    table.insert(self.view.info, 2, { ("stack: %d of %d%s"):format(at.at, #at.stack.mrs, below and (", on top of %s%d"):format(self.forge.sign, below.iid) or ""), "ReviewMuted" })
  end
  self.view:render_files()
end

---Asks for the other open ones, to know which it builds on
function Review:find_stack()
  self.forge.open_mrs({ self.repo }, function(answers)
    if not self.view.closed and answers[1].mrs then -- else it says that it does not know
      self.place = require("better-review.stacks").of(answers[1].mrs)[self.iid] or false
      self:show_info()
    end
  end)
end

---Takes effect with the next render()
function Review:set_description(mr)
  local uploads = ("](https://%s/%s/uploads/"):format(self.repo.host, self.repo.path):gsub("%%", "%%%%")
  self.view.description = mr.description and mr.description:gsub("%]%(/uploads/", uploads)
end

function Review:set_folder(folder)
  self.folder = folder
  self:show_info()
end

---What a mark of the whole file says, see marks.set_all
function Review:whole_mark(file, on)
  local changes = {}
  local lists = { self.view:changes(file) }
  if not on then
    for _, changed in ipairs({ file, diff.without_space(file) }) do
      vim.list_extend(lists, { changed.changes, tests.split(file, changed) }) -- tests may have been closed or open when they were marked
    end
  end
  for _, list in ipairs(lists) do
    for _, change in ipairs(diff.name(file, list)) do
      changes[change.key] = on
    end
  end
  return { file = file, reviewed = on, changes = changes }
end

---Marks the file under the cursor as reviewed, or takes the mark away. On a folder in the file list: all files in it,
---and only if all of them are marked it takes the marks away.
function Review:toggle_reviewed()
  local file = self.view:file()
  if file then
    return self:toggle_files({ file }, file)
  end
  local files, which = self.view:folder()
  if #files == 0 then
    return warn(which and ("All files %s are hidden"):format(which) or "There is no file here")
  end
  self:toggle_files(files, nil, which) -- a closed folder does not show it
end

---Marks these files as reviewed. Only if all of them are, it takes the marks away.
---@param files table[] at least one
---@param here table? the file under the cursor
---@param which string? says which files these are, for the message
function Review:toggle_files(files, here, which)
  local open = vim.tbl_filter(function(one)
    return not one.reviewed
  end, files)
  local on = #open > 0
  files = on and open or files
  self:mark(vim.tbl_map(function(one)
    return self:whole_mark(one, on)
  end, files))
  self.view:marked(files, here)
  if which then
    vim.notify(("%s: %d file%s %s"):format(on and "Reviewed" or "Not reviewed anymore", #files, #files == 1 and "" or "s", which))
  end
end

---Whether a change is reviewed, alone or with its file
local function is_marked(file, key)
  return file.marked[key] ~= nil or file.reviewed and not file.partly
end

---Marks the change under the cursor as reviewed, or takes the mark away; on closed tests all of theirs. With all of them the file is reviewed.
---Where no change is, it goes to the next one that is not reviewed. In the code map: the function under the cursor.
function Review:toggle_reviewed_change()
  local item = self.view:map_item()
  if item and not (item.keys and item.keys[1]) then
    return warn("Nothing to review in this line")
  elseif item then
    local ticked, more, on = require("better-review.map").tick(self.view.map_items, item)
    return self:mark_changes({ { file = item.file, keys = ticked, more = more } }, item.file, on)
  end
  local row = self.view:row()
  if not row then
    return warn("There is no change here")
  elseif not row.key then
    return self.view:jump("open_change", 1)
  end
  local keys = { [row.key] = true }
  for _, change in ipairs(row.changes or {}) do
    keys[change.key] = true
  end
  self:mark_changes({ { file = row.file, keys = keys } }, row.file, not is_marked(row.file, row.key))
end

---Like toggle_reviewed_change, for this change and all that are the same, in all files.
---On the name of a file: like toggle_reviewed, for all files of its type.
function Review:toggle_reviewed_same()
  local files, type = self.view:same_type()
  if type then
    return self:toggle_files(files, self.view:file(), "of type " .. type)
  end
  local row = self.view:row()
  local same = row and row.key and row.what ~= "tests" and self.view:same_as(row.file, row.key)
  if not same then
    return self:toggle_reviewed_change()
  end
  local list, by_file, count = {}, {}, 0
  local on = not is_marked(row.file, row.key)
  for _, one in ipairs(same) do
    if on ~= is_marked(one.file, one.key) then
      if not by_file[one.file] then
        by_file[one.file] = { file = one.file, keys = {} }
        table.insert(list, by_file[one.file])
      end
      by_file[one.file].keys[one.key] = true
      count = count + 1
    end
  end
  self:mark_changes(list, row.file, on)
  vim.notify(("%s: %d change%s in %d file%s"):format(on and "Reviewed" or "Not reviewed anymore", count, count == 1 and "" or "s", #list, #list == 1 and "" or "s"))
end

---@param list { file: table, keys: table<string, true>, more: table<string, boolean>? }[] more: see map.tick
---@param here table the file under the cursor
function Review:mark_changes(list, here, on)
  self:mark(vim.tbl_map(function(one)
    local file, changes = one.file, {}
    local to_review, _, rest = self.view:to_review(file)
    for _, change in ipairs(vim.list_extend(vim.list_slice(to_review), rest)) do
      changes[change.key] = is_marked(file, change.key) and file.reviewed or nil -- the others stay reviewed
    end
    for key in pairs(one.keys) do
      changes[key] = on
    end
    local function is_open(change)
      local now = changes[change.key]
      return now == false or now == nil and not file.marked[change.key]
    end
    local all, partly = not vim.iter(to_review):any(is_open), vim.iter(rest):any(is_open)
    changes = vim.tbl_extend("force", changes, one.more or {})
    -- Taking a mark away: only from what does not count, and the file is still reviewed
    return { file = file, reviewed = (on or #rest > 0) and all, partly = partly, changes = changes }
  end, list))
  self.view:marked_changes(list, here, on)
end

---@param list table[] see marks.set_all
function Review:mark(list)
  local step = self.view:remember(vim.tbl_map(function(one)
    return one.file
  end, list))
  local taken = vim.iter(list):any(function(one)
    return one.file.reviewed and not one.reviewed
  end)
  local before, reviewed = marks.set_all(self.id, list), store.read(self.id, "reviewed")
  step.open = store.read(self.id, "open")
  for _, one in ipairs(list) do
    self.view.revealed[one.file.path] = not one.file.reviewed and self.view.revealed[one.file.path] or nil -- else a test would go with its first mark
  end
  local noted = vim.iter(self.view.files):all(function(other)
    return other.reviewed and not other.partly
  end) and self:note_reviewed(self.shown)
  step.marks, step.reviewed = before, noted and reviewed or nil
  self:save_progress(taken)
  table.insert(self.steps, step)
  local win, cursor = vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0)
  self:show_info()
  if self.view:in_list() then
    vim.api.nvim_win_set_cursor(win, { math.min(cursor[1], vim.api.nvim_buf_line_count(0)), cursor[2] })
  end
end

---@param step 1|-1
function Review:jump_to_warning(step)
  if #self.view.risks == 0 then
    return warn("No warnings")
  end
  self.view:jump("warning", step)
end

---Takes back the last marking, as it was before, and goes back to where that was
function Review:undo_mark()
  local step = table.remove(self.steps)
  if not step then
    return warn("No marks to take back")
  end
  marks.restore(self.id, step.marks)
  if step.reviewed then
    store.write(self.id, "reviewed", next(step.reviewed) and step.reviewed or vim.empty_dict())
  end
  store.write(self.id, "open", next(step.open) and step.open or vim.empty_dict())
  self:load_marks(self.view.files)
  self.view:recall(step)
  self:show_info()
  local count = vim.tbl_count(step.marks)
  vim.notify(("Took back the last marks, in %d file%s"):format(count, count == 1 and "" or "s"))
end

---Takes away all marks, also those for older commits. undo_mark() brings them back.
function Review:reset()
  local view = self.view
  local step = view:remember(view.files)
  step.marks, step.reviewed, step.open = store.read(self.id), store.read(self.id, "reviewed"), store.read(self.id, "open")
  store.write(self.id, nil, vim.empty_dict())
  store.write(self.id, "reviewed", vim.empty_dict())
  table.insert(self.steps, step)
  view.revealed = {}
  self:show_files(view.files, self.shown)
  self:save_progress(true)
  if view.visible[1] then
    view:go_to_file(view.visible[1])
  end
  vim.notify(("All marks are gone. %s brings them back"):format(keymap.show("undo_mark")))
end

function Review:fail(err)
  if #self.view.files == 0 then
    self.view:show({}, (self.against and "Cannot show the local changes: " or "Cannot show this " .. self.forge.what .. ": ") .. err)
  end
  vim.notify(err, vim.log.levels.ERROR)
end

---Notes up to which commit the user has reviewed. Called when all files are marked, and for an approval.
---@param shown table? what was on screen then, see commits.version
---@return boolean? noted
function Review:note_reviewed(shown)
  local sha = shown and not self.against and commits.reviewed(self.commits, store.read(self.id, "reviewed").head, shown)
  if sha then
    store.write(self.id, "reviewed", { head = sha })
    if sha == self.commits[1].sha then
      progress.save(self.id, sha, 0, 0)
    end
    return true
  end
end

---Saves how much is left, for the overview
---@param taken boolean? see progress.count
function Review:save_progress(taken)
  local shown, newest = self.shown, self.commits[1]
  if self.against or not shown or not newest then
    return
  end
  local all = not shown.picked or commits.reviewed(self.commits, store.read(self.id, "reviewed").head, shown) == newest.sha
  progress.count(self.id, newest.sha, self.view.files, function(file)
    local real = real_code.has_code(file, self.view:changed(file))
    local changes = real and self.view:to_review(file, true) or {}
    return real, #changes > 0 and vim.iter(changes):all(function(change)
      return file.marked[change.key] ~= nil
    end)
  end, all, taken)
end

---After a rebase the commits of the last review are gone. The files that make the same change as then are
---marked, and if nothing else has changed the user has reviewed this one too.
---@param list { sha: string }[] the commits there are now
---@param files table[] all that they change
---@param cb fun()
function Review:keep_reviewed(list, files, cb)
  local mr, old = self.mr, not self.against and store.read(self.id, "reviewed") or {}
  if not old.head or old.compared == mr.head or commits.index(list, old.head) then
    return cb()
  end
  git.diff_since_split(self.repo.root, mr.base, old.head, function(err, before)
    if self.view.closed or mr ~= self.mr then
      return
    elseif err then -- git has cleaned them up
      return cb()
    end
    local same = diff.same(before, files)
    for _, file in ipairs(same) do
      marks.set(self.id, file, true)
    end
    local all = #files > 0 and #same == #files and #before == #files -- else it has lost a file
    -- compared: only once, the user may take a mark away
    store.write(self.id, "reviewed", all and { head = mr.head } or { head = old.head, compared = mr.head })
    if all then
      vim.notify("Rebased, but the changes are the same: still reviewed")
    end
    cb()
  end)
end

---What there is to pick from in local changes, and what was there when an agent was told
---@return table[] list
---@return integer? seen see commits.since
function Review:since_told(list)
  local told = store.read(self.id, "told")
  if not told.head or told.tree == self.mr.tree then
    return list
  end
  local with, seen = commits.since(list, self.mr, told)
  if with and git.whole(self.repo.root, told.tree) then
    return with, seen
  end
  store.write(self.id, "told", vim.empty_dict())
  vim.notify("What was there when you told an agent is gone (a rebase?), so all is shown")
  return list
end

---@param opening boolean? the user just opened it: if there are commits since their last review, shows only those
function Review:load(opening)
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
  local function ensure(cb)
    if self.against then
      return cb()
    end
    git.ensure(self.repo, self.forge, self.iid, { mr.base, mr.head }, cb)
  end
  ensure(step(function()
    git.commits(root, mr.base, mr.commit or mr.head, step(function(list)
      if mr.commit and mr.commit ~= mr.head then
        table.insert(list, 1, { sha = mr.head, parent = mr.commit, short = "now", title = "not committed" })
      end
      git.diff(root, mr.base, mr.head, step(function(files)
        self:keep_reviewed(list, files, step(function()
          local last = opening and not self.against and store.read(self.id, "reviewed").head
          local seen = last and commits.index(list, last)
          if last and not seen then
            vim.notify("The commits of your last review are gone (a rebase?), so all are shown. Files with the same changes are still marked")
          end
          local before = self.new
          local all = before and not self.picked -- the user wanted to see all of it
          if self.against then
            list, seen = self:since_told(list)
            self.new = seen and { 1, seen - 1 }
          end
          local kept
          if seen and seen > 1 or last and not seen then
            -- says so itself
          elseif self.against and self.picked and not opening then
            vim.notify("The code has changed, so all of it is shown again")
          elseif not self.against and not opening and self.commits[1] then
            local count
            kept, count = commits.keep(self.picked, list, self.commits[1].sha)
            local again = self.picked and not kept and ", so all are shown again" or ""
            if count ~= 0 then
              vim.notify((count and ("%d new commit%s"):format(count, count == 1 and "" or "s") or "There are new commits") .. again)
            end
          end
          self.commits, self.full, self.picked = list, files, nil
          self.view:set_commits(list, seen)
          if not opening then
            self.start = self.start or self.view:place(true)
          end
          if self.new and not all then
            if not before then
              vim.notify("Only what changed since you told an agent is shown. All: " .. all_commits())
            end
            self.start = opening and {} or self.start
            return self:pick(self.new)
          elseif not self.against and seen and seen > 1 then
            vim.notify(("%d new commit%s since your last review, the rest is hidden. All: %s"):format(seen - 1, seen == 2 and "" or "s", all_commits()))
            self.start = {}
            return self:pick({ 1, seen - 1 })
          elseif kept then
            return self:pick(kept)
          end
          self:show_files(files, mr)
        end))
      end))
    end))
  end))
end

function Review:load_marks(files)
  marks.load(self.id, files, function(file)
    return self.view:to_review(file)
  end)
end

---@param version table see commits.version
function Review:show_files(files, version)
  self.shown = version
  if files ~= self.view.files then -- other commits: the old steps may not fit anymore
    self.steps = {}
  end
  self:load_marks(files)
  for _, file in ipairs(files) do
    local folded, opened = self.view.folded, self.view.opened
    if file.reviewed then
      opened[file.path] = opened[file.path] or true -- who opens the file wants to see it
    elseif opened[file.path] == true then
      opened[file.path] = nil
    end
    if file.reviewed then
      folded[file.path] = "auto" -- opens again if it has open threads, see View:set_threads
    elseif folded[file.path] ~= false then -- false: opened by the user, stays open
      folded[file.path] = tests.starts_closed(file) and "auto" or nil
    end
  end
  local picked = version.picked
  self.view.part = version.new and "new since you told an agent" or picked and ("%d of %d commits"):format(picked[2] - picked[1] + 1, #self.commits) or nil
  self.view:show_map(self.wants_map and #files > 0 and not require("better-review.map").problem(files))
  local sorted = chapters.sort(self.chapters.on and self.chapters or nil, files)
  if sorted and self.chapters.head ~= (self.mr.tree or self.mr.head) then
    sorted.old = ("Code changed since Claude read it. Press %s twice to chapterize again"):format(keymap.show("toggle_chapters"))
  end
  self.view:set_chapters(sorted)
  local empty = self.whole and ("No files here. %s adds some"):format(keymap.show("add_file"))
  self.view:show(files, #files == 0 and (empty or self.against and "Nothing here that is not in " .. self.against or "No changes") or nil)
  if self.start and #files > 0 then
    self.view:go_to_place(self.start)
    self.start = nil
  end
  self:show_info()
  self:show_threads()
  self:load_map()
  self:save_progress() -- a setting may have made it complete
end

---Reads which function calls which, for the code map
function Review:load_map()
  local head = self.shown and self.shown.head
  if not self.view.map or not head or self.map_head == head then
    return
  end
  self.map_head = head
  self.view:set_functions(nil)
  require("better-review.map").fetch(self.repo.root, head, function(err, all)
    if self.view.closed or self.map_head ~= head then
      return
    elseif err then
      self.map_head = nil -- the next try reads it again
      self.view:show_map(false)
      return vim.notify(err, vim.log.levels.ERROR)
    end
    self.view:set_functions(all)
  end)
end

---Opens or closes the code map on the right. Says why, if there can be no map.
function Review:toggle_map()
  local on = not self.view.map
  if on and not self.shown then
    return warn("The changes are still loading, try again in a moment")
  end
  local problem = on and require("better-review.map").problem(self.view.files)
  if problem then
    return vim.notify(problem, vim.log.levels.ERROR)
  end
  self.wants_map = on
  set("map", on)
  self.view:show_map(on)
  self:load_map()
end

---The chapters in place of the folders, or back. Claude reads the change only if it has not yet, or if the user wants it again.
function Review:toggle_chapters()
  if not self.shown or not self.full or #self.full == 0 then
    return warn(self.full and "There are no files to chapterize" or "Still loading, try again in a second")
  elseif self.reading or chapters.state(self.id) == "reading" then
    return warn("Claude is still chapterizing")
  elseif self.view.chapters then
    return self:show_chapters(false)
  elseif not self.chapters.chapters then
    return self:read_chapters()
  end
  local why = chapters.outdated(self.chapters, self.mr.tree or self.mr.head)
  if not why then
    return self:show_chapters(true)
  end
  vim.ui.select({ "Show the chapters from before", "Chapterize again" }, { prompt = why }, function(_, choice)
    if choice == 1 then
      self:show_chapters(true)
    elseif choice == 2 then
      self:read_chapters()
    end
  end)
end

---@param on boolean
function Review:show_chapters(on)
  self.chapters.on = on
  store.write(self.id, "chapters", self.chapters)
  self:show_files(self.view.files, self.shown)
  vim.api.nvim__redraw({ winbar = true })
end

function Review:read_chapters()
  if not self.folder.path then
    return warn(self.folder.err or "The folder is still being prepared, try again in a second")
  end
  local head = self.mr.tree or self.mr.head
  chapters.set_reading(self.id, { pid = vim.uv.os_getpid() })
  local finish = status.start("Chapterizing, you can go on…", "Chapters")
  self.reading = chapters.ask(self.folder.path, self.view.title, self.full, self.view.description, function(err, saved)
    self.reading = nil
    chapters.set_reading(self.id, nil)
    if self.view.closed then
      return finish("Stopped, the review is closed", vim.log.levels.WARN)
    elseif err then
      return finish("No chapters: " .. err, vim.log.levels.ERROR)
    end
    saved.head = head
    self.chapters = saved
    self:show_chapters(true)
    local spots = #self.view.chapters.spots
    finish(("%d chapters, %s"):format(#self.view.chapters.list, spots == 0 and "nothing suspicious found" or ("%d suspicious spot%s, see the list"):format(spots, spots == 1 and "" or "s")))
  end)
end

---After the overview let Claude read it, here or in another nvim: shows the new chapters
function Review:take_chapters()
  local saved = store.read(self.id, "chapters")
  if self.shown and not self.reading and saved.chapters and not vim.deep_equal(saved.chapters, self.chapters.chapters) then
    self.chapters = saved
    self:show_chapters(true)
  end
end

---Shows a function that the review does not change
function Review:open_function(fn)
  if not self.folder.path then
    return warn(self.folder.err or "The folder is still being prepared, try again in a moment")
  end
  local path = vim.fs.joinpath(self.folder.path, fn.path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return warn("Not in the review's folder: " .. path)
  end
  self:go_to({ path = path, line = math.min(fn.first, #lines), lines = lines, col = 0 })
end

---Switches a setting that says what has to be read, and shows the files again
---@param what string for the message
function Review:toggle_rule(name, what)
  if not self.shown then
    return warn("Still loading, try again in a second")
  end
  set(name, vim.g["review_" .. name] ~= true)
  self.view:close_again(name)
  self:show_files(self.view.files, self.shown)
  vim.api.nvim__redraw({ winbar = true })
  vim.notify(("%s: %s"):format(what, vim.g["review_" .. name] and "on" or "off"))
end

---Keeps where the user is, for the next time
function Review:save_place()
  if not self.start then -- else nothing was shown yet
    store.write(self.id, "place", self.view:place() or vim.empty_dict())
  end
end

---Shows only some of the commits
---@param picked { [1]: integer, [2]: integer }? nil: all
function Review:pick(picked)
  self.picked = picked
  self.view:set_picked(picked)
  local version, mr = commits.version(self.mr, self.commits, picked), self.mr
  version.new = picked and self.new and vim.deep_equal(picked, self.new) or nil -- what came after an agent was told
  local function show(files)
    for path, lines in pairs(self.view.unfolded) do
      self.view.unfolded[path] = lines == true or nil -- the numbers of single lines are others now
    end
    self:show_files(files, version)
  end
  if not picked then
    return show(self.full)
  end
  git.diff(self.repo.root, version.base, version.head, function(err, files)
    if self.view.closed or self.picked ~= picked or self.mr ~= mr then
      return -- another choice was made meanwhile
    elseif err then
      self.picked = self.shown and self.shown.picked
      self.view:set_picked(self.picked)
      vim.notify(err, vim.log.levels.ERROR)
      return not self.shown and self:show_files(self.full, mr)
    end
    show(files)
  end)
end

---Whether there are enough commits; says so if not
---@param count integer 1 to show them, 2 to pick from them
function Review:has_commits(count)
  if #self.commits < count then
    warn(self.full and (self.against and "There is nothing to pick from" or "This " .. self.forge.what .. " has only one commit") or "The commits are not loaded")
  end
  return #self.commits >= count
end

---Whether the code shown is older than the one in the folder
function Review:is_older()
  return self.shown.head ~= self.mr.head
end

---@param asked boolean? the user wants to know that it worked
function Review:prepare_folder(asked)
  local mr = self.mr
  local head, name = mr.head, self.forge.sign .. self.iid
  local function done(folder, warning)
    if self.view.closed or head ~= self.mr.head then
      return
    end
    self:set_folder(folder)
    if warning then
      warn(warning)
    elseif asked then
      vim.notify(("The folder is at the newest version of %s"):format(name))
    end
    if self.waiting then
      self.waiting()
    end
  end
  self:set_folder({ text = "preparing…" })
  git.worktree(self.repo.root, self.forge.wt .. self.iid, head, mr.source, function(err, path, actual)
    if err then
      err = "No folder with the code, so no gd and no questions: " .. err
      return done({ text = "failed, no gd", bad = true, err = err }, err)
    elseif actual == head then
      return done({ text = "ready", path = path })
    end
    local function stays(why)
      done({ text = "on another commit", bad = true, path = path, old = true }, ("%s is at %s, but %s is at %s, so gd may be off. Not updated: %s. Try again with %s"):format(
        path, actual:sub(1, 8), name, head:sub(1, 8), why, keymap.show("send")))
    end
    git.ensure(self.repo, self.forge, self.iid, { head }, function(failed)
      if failed then
        return stays(failed)
      end
      git.update_folder(self.repo, path, head, mr.source, function(why)
        if why then
          return stays(why)
        end
        vim.cmd.checktime() -- files of it that are open
        done({ text = "ready", path = path })
      end)
    end)
  end)
end

function Review:fetch_threads()
  local mr = self.mr
  self.fetches = (self.fetches or 0) + 1
  local number = self.fetches
  local included = vim.tbl_filter(function(change)
    return change.done
  end, self.changes)
  self.forge.threads(self.repo, self.iid, mr, function(err, threads)
    if self.view.closed or mr.head ~= self.mr.head then
      return
    elseif err then
      return warn("Cannot show the comments: " .. err)
    elseif number < (self.shown_fetch or 0) then
      return -- a later one was faster
    end
    self.shown_fetch = number
    self:forget(included)
    self.threads = threads
    self:show_threads()
  end)
end

function Review:forget(changes)
  self.changes = vim.tbl_filter(function(change)
    return not vim.tbl_contains(changes, change)
  end, self.changes)
end

local leaving = false

---Shows a change at once, while GitLab is still being told
---@param change table see drafts.merge
---@param say { [1]: string, [2]: string, [3]: string } what is being done, that it is done, that it failed
---@param request fun(cb: fun(err: string?))
---@param failed fun(err: string)? the change is off the screen again
function Review:change(change, say, request, failed)
  table.insert(self.changes, change)
  self:show_threads()
  local finish = status.start(say[1], self.forge.name)
  request(function(err)
    if err then
      self:forget({ change })
    end
    change.done = true
    if not self.view.closed then
      self:show_threads()
      self:fetch_threads()
    end
    if not err then
      return finish(say[2])
    elseif not (leaving and change.draft) then -- that one is kept
      finish(("%s: %s"):format(say[3], err), vim.log.levels.ERROR)
    end
    if failed then
      failed(err)
    end
  end)
end

---Before nvim closes: what is on screen has to get to GitLab. A new comment that does not is kept as an unsent one.
local function finish_changes()
  leaving = true
  for _, review in pairs(reviews) do
    if not review.view.closed then
      review:save_place()
    end
  end
  vim.wait(10000, function()
    return vim.iter(reviews):all(function(_, review)
      return vim.iter(review.changes):all(function(change)
        return change.done
      end)
    end)
  end, 20)
  for _, review in pairs(reviews) do
    for _, change in ipairs(review.changes) do
      if change.draft and not change.done then
        drafts.save(review.id, change.draft)
      end
    end
  end
  leaving = false
end

vim.api.nvim_create_autocmd("VimLeavePre", { group = vim.api.nvim_create_augroup("better-review.leave", {}), callback = finish_changes })

---In a review, comments wait here until they are sent together. Else each one is posted at once.
---Without a merge request they always stay here.
function Review:reviewing()
  return self.against ~= nil or store.read(self.id, "mode").review == true or #drafts.open(self.id) > 0
end

function Review:set_reviewing(on)
  store.write(self.id, "mode", { review = on })
  self:show_mode()
end

function Review:show_mode()
  if self.against then
    local count = #drafts.open(self.id)
    return self.view:set_mode(count > 0 and ("%d open comment%s"):format(count, count == 1 and "" or "s") or nil)
  end
  self.view:set_mode(self:reviewing() and ("REVIEW · %d not sent"):format(#drafts.open(self.id)) or nil)
end

---Starts a review, or ends it
function Review:toggle_reviewing()
  if self.against then
    return warn("Without a merge request your comments always stay here")
  end
  if #drafts.open(self.id) > 0 then
    return self:finish()
  end
  self:set_reviewing(not self:reviewing())
end

function Review:show_threads()
  self:show_mode()
  self.shown_drafts = drafts.all(self.id)
  local threads, elsewhere = drafts.merge(self.threads, self.shown_drafts, self.full or {}, self.changes), 0
  self.all_threads = threads
  if self.shown and self.shown.picked then
    threads, elsewhere = commits.place(threads, self.full, self.view.files, self.shown)
  end
  self.elsewhere = elsewhere
  self:show_info()
  self.view:set_threads(threads)
end

---Lets the user pick one of all comments, and goes there
function Review:list_comments()
  if not self.shown then
    return warn("Still loading, try again in a second")
  elseif #self.all_threads == 0 then
    return warn("There are no comments")
  end
  local comments = require("better-review.comments")
  comments.show(comments.items(self.all_threads, self.full, self.against and self:everything() or "the " .. self.forge.what), function(thread)
    if self.view:go_to_thread(thread.id) then
      return
    elseif self.shown.picked then
      self:pick(nil)
      if self.view:go_to_thread(thread.id) then
        return vim.notify("This comment is not in the commits you picked, so all are shown again")
      end
    end
    warn("This comment is gone")
  end)
end

---Changes a comment that is on GitLab already
---@param text string? what was typed before, if GitLab did not take it
function Review:edit(note, text)
  require("better-review.input").open({
    title = "Change your comment on " .. self.forge.name,
    text = text or (note.body:gsub("\r", "")),
    save = function(new)
      if new == "" then
        return warn("Not changed: a comment cannot be empty")
      end
      self:change({ edit = note.edit, body = new }, { "Changing your comment…", "Comment changed", self.forge.name .. " did not take the change" }, function(cb)
        self.forge.edit(self.repo, self.iid, note, new, cb)
      end, function()
        self:edit(note, new)
      end)
    end,
  })
end

---Writes a comment, changes one of the user's, or answers one of somebody else or an agent.
function Review:comment()
  local about = self.view:commented()
  if not about then
    return warn("Go to a line of code, the name of a file or a comment first")
  elseif about.thread and (about.thread.notes[1].sending or about.note and about.note.sending) then
    return warn(("This comment is still on its way to %s, try again in a second"):format(self.forge.name))
  elseif about.note and about.note.edit and require("better-review.agents").is_mine(about.note) then
    return self:edit(about.note)
  end
  local draft, title = about.note and about.note.draft, nil
  if draft then
    title = "Change your comment"
  elseif about.thread then
    draft, title = { reply_to = about.thread.id }, "Reply to " .. about.thread.notes[1].author
  else
    draft = drafts.new(about, self.shown)
    if self.shown.picked and about.line then
      commits.note_place(draft, about.file, self.full, self.mr.head)
    end
    title = ("Comment on %s%s"):format(vim.fs.basename(about.file.path), about.line and ":" .. require("better-review.threads").lines(about) or " (the whole file)")
  end
  self:write(draft, title)
end

---Writes a comment that is not about a certain file
function Review:comment_all()
  if not self.shown then
    return warn("Still loading, try again in a second")
  end
  self:write({}, "Comment on " .. self:everything())
end

---Opens the window for a new or unsent comment
---@param text string? what was typed before, if GitLab did not take it
function Review:write(draft, title, text)
  local parent = drafts.find(self.id, draft.reply_to)
  -- What is about something that is only here stays here
  local reviewing = self:reviewing() or parent ~= nil or drafts.find(self.id, draft.id) ~= nil
  require("better-review.input").open({
    title = title,
    text = text or draft.body,
    enter = reviewing and "save" or "post to " .. self.forge.name,
    save = function(new)
      if reviewing then
        drafts.save(self.id, vim.tbl_extend("force", draft, {
          id = draft.id or drafts.new_id(), body = new, at = draft.at or os.date("!%Y-%m-%dT%H:%M:%SZ"),
        }))
        if parent and parent.resolved then
          drafts.resolve(self.id, parent.id, false) -- there is something open again
        end
        if not self.view.closed then
          self:show_threads()
        end
      elseif new ~= "" then
        local comment = vim.tbl_extend("force", draft, {
          id = ("sending-%d"):format(vim.uv.hrtime()), body = new, at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        })
        local say = { "Posting your comment…", "Comment posted", self.forge.name .. " did not take the comment" }
        self:change({ draft = comment, author = self.forge.my_name(self.repo) }, say, function(cb)
          self:send(comment, self.full, self.mr, cb)
        end, function()
          if leaving then -- no window any more to try again in
            return drafts.save(self.id, comment)
          end
          self:write(draft, title, new)
        end)
      end
    end,
  })
end

function Review:send(draft, files, mr, cb)
  self.forge.send(self.repo, self.iid, {
    body = draft.body, reply_to = draft.reply_to, position = draft.path and drafts.position(draft, files, mr) or nil,
  }, cb)
end

function Review:delete_comment()
  local row = self.view:row()
  local note = row and row.note
  if note and note.sending then
    return warn(("This comment is still on its way to %s, try again in a second"):format(self.forge.name))
  end
  local here = note and (note.draft or note.agent and not note.agent.reply_to and note.agent) -- not the answer of an agent
  if not here and not (note and note.edit) then
    return warn("Go to a comment of yours")
  end
  local text = vim.fn.strcharpart((note.body:gsub("%s+", " ")), 0, 60)
  local question = here and "Delete this comment?" or ("Delete this comment on %s, for everyone?"):format(self.forge.name)
  if vim.fn.confirm(question .. "\n" .. text, "&Yes\n&No", 1) ~= 1 then
    return
  elseif here then
    drafts.delete(self.id, here)
    return self:show_threads()
  end
  self:change({ edit = note.edit }, { "Deleting your comment…", "Comment deleted", self.forge.name .. " did not delete the comment" }, function(cb)
    self.forge.delete(self.repo, self.iid, note, cb)
  end)
end

---Marks the thread under the cursor as resolved, or opens it again
function Review:toggle_resolved()
  local row = self.view:row()
  local thread = row and row.thread
  if not thread then
    return warn("Go to a comment first")
  elseif not thread.resolvable then
    return warn(self.forge.name .. " cannot resolve this comment")
  elseif vim.iter(self.changes):any(function(change)
    return change.resolve == thread.id and not change.done
  end) then
    return warn(("Still telling %s, try again in a second"):format(self.forge.name))
  end
  local resolved = not thread.resolved
  self.view.closed_threads[thread.id] = nil -- resolved: folds, open again: unfolds
  if thread.here then
    drafts.resolve(self.id, thread.id, resolved)
    return self:show_threads()
  end
  local say = resolved and { "Resolving the comment…", "Comment resolved", self.forge.name .. " did not resolve the comment" }
    or { "Opening the comment again…", "Comment is open again", self.forge.name .. " did not open the comment" }
  self:change({ resolve = thread.id, resolved = resolved }, say, function(cb)
    self.forge.resolve(self.repo, self.iid, thread.id, resolved, cb)
  end)
end

---Gives comments to an agent
---@param items table[] see open_items
---@param on_gitlab boolean where they are, and where the answers go
function Review:tell_agent(items, on_gitlab)
  local agents = require("better-review.agents")
  local folder = self.folder.path or self.repo.root
  agents.tell(self.repo.root, folder, agents.text(items, {
    title = self.view.title, folder = folder, push = not self.against, whole = self.whole,
    link = self.iid and self.forge.link(self.repo, self.iid) or nil, what = self.forge.what,
    answer = on_gitlab and self.forge.answer(self.repo, self.iid, agents.SIGN) or agents.answer_here(drafts.file(self.id)),
  }), self:remember_told(), self.session, self.forge.what)
end

---@return fun()? for local changes: remembers them, to show later only what the agent has changed
function Review:remember_told()
  local mr = self.mr
  return self.against and not self.whole and function()
    -- What was on screen, not what is on disk now: the agent may have started, and the user has not seen that
    self.new = nil
    if git.keep(self.repo.root, mr.tree) then
      store.write(self.id, "told", { base = mr.base, commit = mr.commit, head = mr.head, tree = mr.tree })
    else
      store.write(self.id, "told", vim.empty_dict())
      warn("Could not remember the code as it is now (too big?), so the next time all changes are shown")
    end
  end or nil
end

---Gives an answer of the chat to an agent, which fixes the code: the chat itself can only read
---@param question review.Question
function Review:fix(question)
  local agents = require("better-review.agents")
  vim.ui.input({
    prompt = "Fix it. Anything to add? ",
    win = { keys = { i_esc = { "<esc>", { "cmp_close", "cancel" }, mode = "i", expr = true } } }, -- snacks.nvim: else it takes two
  }, function(extra)
    if not extra then
      return
    end
    local before = {}
    for _, one in ipairs(chat.of(self.id).questions) do
      if one == question then
        break
      elseif one.answer then
        table.insert(before, one)
      end
    end
    local folder = self.folder.path or self.repo.root
    agents.tell(self.repo.root, folder, agents.fix_text(question, vim.list_slice(before, math.max(1, #before - 2)), { -- "and how?" needs what was said before
      title = self.view.title, folder = folder, push = not self.against, extra = vim.trim(extra),
      link = self.iid and self.forge.link(self.repo, self.iid) or nil, what = self.forge.what,
    }), self:remember_told(), self.session, self.forge.what, "the answer to fix")
  end)
end

---The user's comments that are only here, for tell_agent
---@param list table[] drafts
function Review:open_items(list)
  local threads = drafts.merge(self.threads, drafts.all(self.id), self.full or {}, self.changes)
  return vim.tbl_map(function(draft)
    local thread = vim.iter(threads):find(function(t)
      return vim.iter(t.notes):any(function(note)
        return (note.draft or note.agent or {}).id == draft.id
      end)
    end)
    return { id = draft.id, thread = thread, draft = draft }
  end, list)
end

---Threads on GitLab that are open and in which the user wrote something
function Review:open_on_gitlab()
  local items = {}
  for _, thread in ipairs(self.threads) do
    if thread.resolvable and not thread.resolved and vim.iter(thread.notes):any(require("better-review.agents").is_mine) then
      items[#items + 1] = { id = thread.id, thread = thread }
    end
  end
  return items
end

---Sends one after the other. What is sent is deleted here at once, so nothing is sent twice.
---@param tell boolean? then an agent is told about those that GitLab or GitHub took
function Review:send_comments(tell)
  if self.sending then
    return warn("Still sending")
  end
  self.sending = true
  local list, mr, files, sent = drafts.open(self.id), self.mr, self.full or {}, 0
  local items = self:open_items(list)
  local finish = status.start(("Sending %d comment%s…"):format(#list, #list == 1 and "" or "s"), self.forge.name)
  local function next_one()
    local draft = list[sent + 1]
    local function done(err)
      self.sending = false
      if err then
        finish(("Sent %d of %d comments, the others are still here. Try again with %s. %s: %s"):format(sent, #list, keymap.show("send"), self.forge.name, err),
          vim.log.levels.ERROR)
      else
        finish(("Sent %d comments"):format(sent))
        self:set_reviewing(false)
      end
      if not self.view.closed then
        self:show_threads()
        self:fetch_threads()
      end
      local posted = vim.tbl_filter(function(item)
        return item.posted
      end, items)
      if tell and #posted > 0 then
        self:tell_agent(posted, true)
      end
    end
    if not draft then
      return done()
    end
    self:send(draft, files, mr, function(err, id)
      if err then
        return done(err)
      end
      drafts.delete(self.id, draft)
      table.insert(self.changes, { draft = draft, author = self.forge.my_name(self.repo), done = true })
      if not self.view.closed then
        self:show_threads()
      end
      sent = sent + 1
      items[sent].posted, items[sent].id = id ~= nil, id
      next_one()
    end)
  end
  next_one()
end

---It is merged or closed, so there is nothing left to do here: closes it like `q`
---@param stay fun() instead, if something would be lost
function Review:close_finished(stay)
  if self.view.closed then
    return
  end
  local open = #drafts.open(self.id)
  if open > 0 then
    warn(("The review stays open: %d comment%s only here"):format(open, open == 1 and " is" or "s are"))
    return stay()
  elseif vim.fn.mode() ~= "n" or vim.api.nvim_win_get_config(0).relative ~= "" then -- the user is writing or reading something
    return stay()
  end
  self.view:close()
end

---What the menu needs to know about the merge request
---@param jobs table[] see merge.waiting_jobs
---@param chapterize table?
---@return review.About
function Review:menu_facts(jobs, chapterize)
  local merge, mr = require("better-review.merge"), self.mr
  local seen = progress.last(self.id, mr.head)
  local function changed()
    if not self.view.closed then
      self:fetch()
    end
  end
  local text, possible = "Merge", true
  -- "✓ ready", as the file list says: GitLab's status is from before `x` resolved the last thread
  if self.merge and self.merge.status and self.shown_fetch and select(2, merge.is_ready(self.merge, self:count_open())) ~= "✓ ready" then
    text, possible = merge.entry(self.repo, self.merge, self:count_open())
  end
  return {
    repo = self.repo, state = self.merge, session = self.session, jobs = jobs, chapterize = chapterize, changed = changed,
    mr = { iid = self.iid, title = mr.title, head = mr.head, target = mr.target, source = mr.source }, unseen = actions.unseen(mr.head, seen),
    merge = { text, function()
      merge.run_from_review(self.repo, self.iid, mr.head, seen == mr.head, function()
        return not self.view.closed
      end, function(merged)
        if merged then
          return self:close_finished(changed)
        end
        changed()
      end)
    end, not possible },
    approved = function()
      self:note_reviewed(mr) -- all of it, also with only some commits shown
      progress.save(self.id, mr.head, 0, 0)
    end,
    closed = function() self:close_finished(changed) end,
  }
end

---@param jobs table[]? see merge.waiting_jobs; nil: asks for them first
function Review:finish(jobs)
  if not jobs then
    local win = vim.api.nvim_get_current_win()
    return require("better-review.merge").waiting_jobs(self.repo, self.iid, not self.against and self.merge or {}, function(found)
      if not self.view.closed and vim.api.nvim_get_current_win() == win then -- else the user went on
        self:finish(found)
      end
    end)
  end
  local all, open, to_tell = #drafts.all(self.id), #drafts.open(self.id), drafts.open(self.id, true)
  local posted, can_tell = self:open_on_gitlab(), require("better-review.agents").can_tell()
  local choices = {}
  local function offer(text, action)
    table.insert(choices, { text, action })
  end
  local question, in_chat = self.view:question()
  local function offer_fix()
    local text = question.text:gsub("%s+", " ")
    offer("Tell an agent to fix it: " .. vim.fn.strcharpart(text, 0, 50) .. (vim.fn.strchars(text) > 50 and "…" or ""), function()
      self:fix(question)
    end)
  end
  local can_fix = can_tell and question and question.answer
  if can_fix and in_chat then
    offer_fix()
  end
  if #to_tell > 0 and can_tell then
    offer(self.against and "Tell an agent" or "Keep them here, tell an agent", function()
      self:tell_agent(self:open_items(to_tell), false)
    end)
  end
  if open > 0 and not self.against then
    if can_tell then
      offer(("Post them to %s, tell an agent"):format(self.forge.name), function()
        self:send_comments(true)
      end)
    end
    offer("Post them to " .. self.forge.name, function()
      self:send_comments()
    end)
  end
  if #posted > 0 and can_tell then
    offer(("Tell an agent about your %d open comment%s on %s"):format(#posted, #posted == 1 and "" or "s", self.forge.name), function()
      self:tell_agent(posted, true)
    end)
  end
  if can_fix and not in_chat then
    offer_fix()
  end
  local chapterize
  if self.shown and not self.whole and #(self.full or {}) > 0 then
    local reading = self.reading or chapters.state(self.id) == "reading"
    local old = self.chapters.chapters and self.chapters.head ~= (self.mr.tree or self.mr.head)
    local note = reading and " (Claude is at it)" or (self.chapters.chapters and " again" or "") .. (old and (self.against and " (code changed)" or " (new commits)") or "")
    chapterize = { "Chapterize" .. note, function()
      if reading then
        return warn("Claude is still chapterizing")
      end
      self:read_chapters()
    end, reading }
  end
  if self.against then
    table.insert(choices, chapterize)
  else
    vim.list_extend(choices, actions.choices(self:menu_facts(jobs, chapterize)))
  end
  if self.folder.old then
    offer("Update the folder to the newest version", function()
      self:prepare_folder(true)
    end)
  end
  local said = #chat.of(self.id).questions
  if said > 0 then
    offer("New chat: delete the one there is", function()
      if vim.fn.confirm(("Delete the chat with %d question%s and all answers?"):format(said, said == 1 and "" or "s"), "&Yes\n&No", 2) == 1 then
        chat.clear(self.id)
        self:watch_chat()
        if self.view.chat then
          self.view:render_chat()
        end
      end
    end)
  end
  if self.shown and (next(store.read(self.id)) or store.read(self.id, "reviewed").head) then
    offer("Reset the review: take away all my marks", function()
      local count = #vim.tbl_filter(function(file)
        return file.reviewed and not file.skipped
      end, self.view.files)
      if vim.fn.confirm(("Take away all your marks? %d file%s reviewed. Comments stay"):format(count, count == 1 and " is" or "s are"), "&Yes\n&No", 2) == 1 then
        self:reset()
      end
    end)
  end
  if self.whole then
    offer("Start over: delete all comments, take out all files", function()
      if vim.fn.confirm(("Take out all %d files and delete all %d comments, also resolved ones and answers?"):format(#self.full, all), "&Yes\n&No", 2) == 1 then
        for _, draft in ipairs(drafts.all(self.id)) do
          drafts.delete(self.id, draft)
        end
        whole.remove(self.id)
        self:read_files()
      end
    end)
  elseif all > 0 then
    offer("Delete them", function()
      if vim.fn.confirm(("Delete all %d comments that are only here, also resolved ones and answers?"):format(all), "&Yes\n&No", 2) == 1 then
        for _, draft in ipairs(drafts.all(self.id)) do
          drafts.delete(self.id, draft)
        end
        if not self.against then
          self:set_reviewing(false)
        end
        self:show_threads()
      end
    end)
  end
  if #choices == 0 then
    return warn("You have no comments here. Write some with " .. keymap.show("comment"))
  end
  actions.choose(choices, open == 0 and (self.whole and "No open comments" or "No unsent comments")
    or ("Your %d %s comment%s"):format(open, self.against and "open" or "unsent", open == 1 and "" or "s"))
end

---Goes to the box where a question is typed. Claude knows the change. What is selected goes along: lines or a comment; the name of a file also without a selection. It can only read. The answer comes in the chat.
function Review:ask()
  local view = self.view
  local about
  local row, selected = view:row(), vim.fn.mode() ~= "n"
  if selected or not row or row.kind == "header" then -- no row: in the file list, or a window without files
    about = view:commented()
    if selected and not about and vim.api.nvim_get_current_win() ~= view.win.chat then
      return warn("Select lines of code, the name of a file or a comment")
    end
  end
  if not self:can_ask() then
    return
  elseif about or view:typed() == "" then -- else it goes on with the question that is there
    self.asks = about
    view.asks_about = about and self:place_of(about).where or nil
  end
  if not view.chat then
    self:toggle_chat()
  end
  view:write_question()
end

---@return boolean? if not, the user is told why
function Review:can_ask()
  if not (self.shown and self.full) then
    return warn("Still loading, try again in a second")
  elseif not self.folder.path then
    return warn(self.folder.err or "The folder is still being prepared, try again in a second")
  elseif self.whole and #self.full == 0 then
    return warn("There are no files to ask about")
  end
  return true
end

---@param about table see View:commented
---@return table question see chat.lua, without its text
function Review:place_of(about)
  local on = about.thread or about
  local path = about.thread and on.path or not about.thread and on.file.path or nil
  local place = path and path .. (on.line and ":" .. require("better-review.threads").lines(on) or "")
  return {
    where = about.thread and "the comment" .. (place and " on " .. place or "") or place,
    path = path, side = on.side, line = on.from or on.line,
  }
end

---@return string? the chapters for the chat, also while the folders are shown
function Review:chapters_text()
  if not self.chapters.chapters then
    return
  end
  return chapters.text(self.view.chapters or chapters.sort(self.chapters, vim.list_slice(self.full))) -- a copy: it is sorted in place
end

---@return boolean? sent
function Review:send_question(text)
  if not self:can_ask() then
    return
  end
  local view, about = self.view, self.asks
  local question = about and self:place_of(about) or {}
  question.text, question.head = text, self:chat_head()
  self.asks, view.asks_about = nil, nil
  chat.ask(chat.of(self.id), question, {
    folder = self.folder.path, title = view.title, description = view.description, files = self.full, whole = self.whole, about = about,
    chapters = self:chapters_text(),
  })
  self:show_answer(question, true)
  return true
end

function Review:watch_chat()
  chat.of(self.id).on_change = function(question)
    self:show_answer(question)
  end
  chat.of(self.id).on_tick = function()
    if self.view.chat and self.view:on_screen() then
      self.view:render_chat(true)
      if self.view.chat_at_end then -- else the user has scrolled up to read
        self.view:end_of_chat()
      end
    end
  end
end

---The code that is on the screen; nil for whole files, those are as they are on disk
function Review:chat_head()
  return self.mr and (self.mr.tree or self.mr.head)
end

---@param question table one that is new, or has an answer now
---@param is_new boolean?
function Review:show_answer(question, is_new)
  local view = self.view
  if view.chat then
    view:render_chat()
    view:end_of_chat(is_new)
  end
  if not is_new and not (view.chat and view:on_screen()) then
    vim.notify(("%s: %s · %s shows it"):format(question.err and "No answer" or "Answer ready", question.where or question.text:gsub("%s+", " "):sub(1, 40), keymap.show("toggle_chat")))
  end
end

---Opens or closes the chat with Claude on the right. It takes the place of the code map.
function Review:toggle_chat()
  local view, on = self.view, not self.view.chat
  if on then
    self.wants_map = false
  end
  view:show_right(on and "chat" or nil)
end

---@param place { path: string, side: "old"|"new"|nil, line: integer?, asked: boolean? } asked: the number is from the code on the screen, not from the folder
function Review:go_from_chat(place)
  local view = self.view
  local file = vim.iter(view.files):find(function(one)
    return one.path == place.path
  end)
  vim.api.nvim_set_current_win(view.win.new)
  if file and not place.line then
    view:reveal(file)
    return view:go_to_file(file)
  elseif file and place.side == "old" then
    return view:go_to_line_of(file, "old", math.min(place.line, #file.old_lines))
  elseif file and place.asked and view:go_to_line(file.path, math.min(place.line, #file.new_lines), 0, file.new_lines[math.min(place.line, #file.new_lines)]) then
    return
  end
  local path = vim.fs.joinpath(self.folder.path, place.path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or #lines == 0 then
    return warn("Not in the review's folder: " .. place.path)
  end
  self:go_to({ path = path, line = math.max(1, math.min(place.line or 1, #lines)), lines = lines, col = 0 })
end

---A path that Claude has named: from the folder, or only the end of it
---@return string?
function Review:find_path(path)
  local ends = vim.tbl_filter(function(file)
    return file.path == path or vim.endswith(file.path, "/" .. path)
  end, self.full or {})
  if #ends == 1 or ends[1] and ends[1].path == path then
    return ends[1].path
  end
  local full = self.folder.path and vim.fs.normalize(vim.fs.joinpath(self.folder.path, path))
  local stat = full and vim.fs.relpath(self.folder.path, full) and vim.uv.fs_stat(full)
  return stat and stat.type == "file" and path or nil
end

---Asks again while GitLab is still checking whether it can be merged
---@param tries integer
function Review:watch_merge(tries)
  if tries == 0 or not require("better-review.merge").is_checking(self.merge) then
    return
  end
  vim.defer_fn(function()
    if self.view.closed then
      return
    end
    self.forge.mr(self.repo, self.iid, function(err, mr)
      if not err and not self.view.closed then
        self.merge = mr.merge
        self:show_info()
        self:watch_merge(tries - 1)
      end
    end)
  end, 2000)
end

---Whether the user is in the review and not in the middle of something, like writing a comment
function Review:is_idle()
  return vim.api.nvim_get_mode().mode == "n" and vim.tbl_contains(vim.tbl_values(self.view.win), vim.api.nvim_get_current_win())
end

---Reads whole files again, and shows them if something has changed
---@param place table? go there, see View:go_to_place, and open that file
function Review:read_files(place)
  local files, changed = whole.read(self.repo.root, self.id, self.full or {})
  if changed or not self.full then
    if place then
      self.start = nil
    elseif self.full then
      self.start = self.start or self.view:place(true)
    end
    self.mr, self.full = self.mr or {}, files
    self:show_files(files, self.mr)
  end
  local file = place and vim.iter(files):find(function(f)
    return f.path == place.path
  end)
  if file then
    self.view:open_file(file)
    self.view:go_to_place(place)
  end
end

function Review:add_files()
  whole.pick(self.repo.root, function(paths)
    if #paths > 0 and not self.view.closed then
      whole.add(self.id, paths)
      self.view:focus()
      self:read_files({ path = paths[1] })
    end
  end)
end

---Takes the file under the cursor out, with its comments
function Review:remove_file()
  local file = self.view:file()
  if not file then
    return warn("There is no file here")
  end
  local comments = vim.tbl_filter(function(draft)
    return draft.path == file.path
  end, drafts.all(self.id))
  local question = ("Take out %s and delete its %d comment%s?"):format(file.path, #comments, #comments == 1 and "" or "s")
  if #comments > 0 and vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then
    return
  end
  for _, draft in ipairs(comments) do
    drafts.delete(self.id, draft)
  end
  local next_file = vim.iter(self.full):find(function(other)
    return other.path > file.path
  end) or self.full[#self.full - 1]
  self.start = next_file and { path = next_file.path }
  whole.remove(self.id, file.path)
  self:read_files()
end

---Looks at the folder again
---@param by_itself boolean? the user did not ask for it, so it must not disturb
function Review:fetch_local(by_itself)
  if self.whole then
    return self:read_files()
  end
  self.reads = (self.reads or 0) + 1
  local number = self.reads
  git.snapshot(self.repo.root, self.against, function(err, mr)
    if self.view.closed or number ~= self.reads or by_itself and (err or not self:is_idle()) then
      return
    elseif err then
      return self:fail(err)
    end
    local before = self.mr
    if not before or before.base ~= mr.base or before.head ~= mr.head or before.commit ~= mr.commit or not self.full then
      self.mr = mr
      self:load(not before)
    end
  end)
end

vim.api.nvim_create_autocmd("FocusGained", { group = vim.api.nvim_create_augroup("better-review.focus", {}), callback = function()
  for _, review in pairs(reviews) do
    if not review.view.closed and review.full and review:is_idle() then
      if review.against then
        review:fetch_local(true)
      else
        review:look()
      end
    end
  end
end })

---Asks GitLab for the current commits. The diff is already on screen if they were known from last time.
function Review:fetch()
  if self.against then
    return self:fetch_local()
  end
  self.forge.mr(self.repo, self.iid, function(err, mr)
    if self.view.closed then
      return
    elseif err then
      self:set_folder({ text = "failed, no gd", bad = true, err = "No folder with the code, so no gd and no questions: " .. err })
      return self:fail(err)
    end
    self:take(mr)
  end)
end

---@param mr review.Mr what GitLab says now
---@param by_itself boolean? the user did not ask for it: the folder is only looked at if there are new commits
function Review:take(mr, by_itself)
  local before, opening = self.mr, not self.fetched
  self.mr, self.fetched, self.merge = mr, true, mr.merge
  self:watch_merge(5)
  self.view.title = ("%s%d %s"):format(self.forge.sign, self.iid, mr.title)
  self:set_description(mr)
  local is_new = not before or before.head ~= mr.head or before.base ~= mr.base or #(self.full or {}) == 0
  if is_new then
    self:load(opening)
  else
    before.start, before.title, before.target, before.source = mr.start, mr.title, mr.target, mr.source
    self.mr = before -- the same, and a running load() compares it
  end
  if is_new or not by_itself then
    self:prepare_folder()
    self:find_stack()
  end
  self:fetch_threads()
  local link = self.forge.link(self.repo, self.iid)
  require("better-review.agents").sessions_of({ link }, function(by_link)
    if not self.view.closed then
      self.session = by_link[link]
      self:show_info()
    end
  end)
end

---Looks for new commits and comments when the user comes back. Must not disturb: new commits are downloaded first,
---nothing changes if the user is busy by then, and what fails is tried again the next time.
function Review:look()
  if self.looking then
    return
  end
  self.looking = true
  local before = self.mr
  self.forge.mr(self.repo, self.iid, function(err, mr)
    if err or self.view.closed then
      self.looking = false
      return
    end
    git.ensure(self.repo, self.forge, self.iid, { mr.base, mr.head }, function(failed)
      self.looking = false
      if not failed and not self.view.closed and self.mr == before and self:is_idle() then
        self:take(mr, true)
      end
    end)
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
    if view.closed or vim.api.nvim_get_current_win() ~= win then
      return false
    end
    local now = view:row() -- another table if comments came in meanwhile
    return now and now.file == row.file and now.new == row.new and vim.api.nvim_win_get_cursor(win)[2] == cursor[2]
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
  local line = row.new
  if self:is_older() then
    line = commits.map(row.file.new_lines, vim.fn.readfile(path))(line)
    if not line then
      return warn("Newer commits changed this line, and gd only knows the newest code")
    end
  end
  require("better-review.lsp").definition({
    path = path,
    line = line,
    text = row.file.new_lines[row.new],
    col = cursor[2],
    still_here = still_here,
    about = function(file)
      return self:about(file)
    end,
    go = function(spot)
      self:go_to(spot)
    end,
  })
end

---The path inside of the review's folder, if it is in there
function Review:relative(path)
  return git.inside(self.folder.path, path)
end

---@return string name
---@return boolean in_review
function Review:about(path)
  local name = self:relative(path)
  return name or vim.fn.fnamemodify(path, ":~"), vim.iter(self.view.files):any(function(file)
    return file.path == name
  end)
end

---Shows a definition: in the review if it has that file, else in a floating window over it.
---@param spot review.Spot
function Review:go_to(spot)
  local view, path, line = self.view, self:relative(spot.path), spot.line
  if path and self:is_older() then
    local file = vim.iter(view.files):find(function(f)
      return f.path == path
    end)
    line = file and commits.map(spot.lines, file.new_lines)(line)
  end
  if path and line and view:go_to_line(path, line, spot.col, spot.lines[spot.line]) then
    return self.peek and self.peek:close()
  end
  if not (self.peek and self.peek:is_open()) then
    self.peek = require("better-review.peek").new({
      title = function(file)
        return (self:about(file))
      end,
      definition = function(peek)
        local from = vim.deepcopy(peek:spot())
        require("better-review.lsp").definition({
          path = from.path, line = from.line, text = from.lines[from.line], col = from.col, client = from.client,
          still_here = function()
            if not peek:is_open() or vim.api.nvim_get_current_win() ~= peek.win then
              return false
            end
            local now = peek:spot()
            return now.path == from.path and now.line == from.line and now.col == from.col
          end,
          about = function(file)
            return self:about(file)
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

local keys, box_keys -- modes, action (its key is in keys.lua), what it does, description
local open

-- true: only for whole files, false: only for changes
local ONLY_WHOLE = { add_file = true, remove_file = true }
for _, action in ipairs({ "next_change", "prev_change", "next_warning", "prev_warning", "reviewed_change", "reviewed_same", "next_commit", "prev_commit",
  "commits", "toggle_commits", "next_in_stack", "prev_in_stack", "description", "session", "start_review", "toggle_one_column", "toggle_spaces",
  "toggle_grey", "toggle_comments", "toggle_tests", "toggle_moved_files", "toggle_map", "toggle_chapters", "toggle_real_code" }) do
  ONLY_WHOLE[action] = false
end

---@param is_whole boolean
local function keys_for(is_whole)
  return vim.tbl_filter(function(key)
    local only = ONLY_WHOLE[key[2]]
    return only == nil or only == is_whole
  end, keys)
end

---@param own table[] from keymap.resolve
local function long_help(view, own)
  local lines, titles = {}, {}
  local function add(title, group)
    vim.list_extend(lines, #lines > 0 and { "", " " .. title } or { " " .. title })
    titles[#titles + 1] = #lines - 1
    vim.list_extend(lines, keymap.help(group))
  end
  for _, group in ipairs(menu.groups(own)) do
    add(group.title, group.keys)
  end
  if not view.whole then
    add("In the box with the commits", keymap.resolve(box_keys))
  end
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.api.nvim_strwidth(line) + 2)
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, row in ipairs(titles) do
    vim.api.nvim_buf_set_extmark(buf, vim.api.nvim_create_namespace("better-review.menu"), row, 0, { end_col = #lines[row + 1], hl_group = "Title" })
  end
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
  vim.api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded", title = " Review keys ",
    width = width, height = #lines,
    row = math.max(0, math.floor((vim.o.lines - #lines) / 2) - 1), col = math.max(0, math.floor((vim.o.columns - width) / 2)),
  })
  keymap.closes(buf, { "close", "help" })
end

local function help(view)
  local own = keymap.resolve(keys_for(view.whole == true))
  menu.open(view, vim.api.nvim_get_current_buf() == view.buf.commits and view.box_keys or own, function()
    long_help(view, own)
  end)
end

local function view_key(method, ...)
  local args = { ... }
  return function(view)
    view[method](view, unpack(args))
  end
end

local function step_commit(by)
  return function(view)
    local review = view.review
    if review:has_commits(2) then
      review:pick(commits.step(review.picked, by, #review.commits))
    end
  end
end

local function id_of(repo, iid)
  return ("%s/%s!%d"):format(repo.host, repo.path, iid)
end

---Opens the next one of the stack in place of this one. `q` still goes back to where the first was opened from.
local function step_in_stack(by)
  return function(view)
    local review = view.review
    local place, what = review.place, review.forge.what
    if review.against or place == false then
      return warn(review.against and "Local changes are not in a stack" or ("This %s is not in a stack"):format(what))
    elseif not place then
      return warn("The stack is not known yet, try again in a moment")
    end
    local mr = place.stack.mrs[place.at + by]
    if not mr then
      return warn(("This is the %s %s of the stack"):format(by > 0 and "last" or "first", what))
    end
    local from = vim.b[view.buf.new].review_from
    open(review.repo, mr.iid)
    local buf = reviews[id_of(review.repo, mr.iid)].view.buf.new
    vim.b[buf].review_from = vim.b[buf].review_from or from
    view:close()
  end
end

---@param on boolean?
local function show_box(view, on)
  if view.box ~= on then
    view:show_box(on)
    set("hide_commits", not on)
  end
end

local close_key = { "n", "close", view_key("close"), "close the review" }
local window_key = { "n", "switch_window", view_key("switch_window"), "file list / old half / new half (or one column) / commits" }
local description_key = { "n", "description", function(view)
  if view.review.against then
    return warn("Local changes have no description")
  end
  require("better-review.description").float(view.description, view.title, "description", view.review.forge.what)
end, "description in a floating window / close it" }
local help_key = { "n", "help", help, "this help" }
local step_keys = {
  { "n", "next_commit", step_commit(1), "only the next commit; after the newest: all" },
  { "n", "prev_commit", step_commit(-1), "only the commit before; before the oldest: all" },
  { "n", "toggle_commits", function(view)
    if view.review:has_commits(1) then
      show_box(view, not view.box)
    end
  end, "show / hide the box with the commits" },
  { { "n", "x" }, "commits", function(view)
    if view.review:has_commits(1) then
      show_box(view, true)
      vim.api.nvim_set_current_win(view.win.commits)
    end
  end, "go to the box with the commits" },
}

box_keys = {
  { "n", "commit_toggle", function(view)
    local review = view.review
    review:pick(commits.toggle(review.picked, vim.fn.line("."), #review.commits))
  end, "add or remove a commit; always a row without gaps" },
  { "x", "commit_toggle", function(view)
    local from, to = vim.fn.line("v"), vim.fn.line(".")
    vim.cmd("normal! \27") -- ends the selection
    view.review:pick(commits.only(from, to, #view.review.commits))
  end, "only the selected commits" },
  { "n", "commit_only", function(view)
    view.review:pick(commits.only(vim.fn.line("."), vim.fn.line("."), #view.review.commits))
  end, "only this commit" },
  { "n", "commit_all", function(view)
    view.review:pick(nil)
  end, "all commits" },
  { "n", "commit_leave", view_key("enter_code"), "back to the code" },
}

keys = {
  { { "n", "x" }, "next_file", view_key("jump", "file", 1), "next file" },
  { { "n", "x" }, "prev_file", view_key("jump", "file", -1), "previous file" },
  { { "n", "x" }, "next_unreviewed", view_key("jump", "to_review", 1), "next file that is not reviewed" },
  { { "n", "x" }, "prev_unreviewed", view_key("jump", "to_review", -1), "previous file that is not reviewed" },
  { { "n", "x" }, "first_unreviewed", view_key("go_to_first_unreviewed"), "first file that is not reviewed" },
  { { "n", "x" }, "next_change", view_key("jump", "change", 1), "next change" },
  { { "n", "x" }, "prev_change", view_key("jump", "change", -1), "previous change" },
  { { "n", "x" }, "next_comment", view_key("jump", "comment", 1), "next comment" },
  { { "n", "x" }, "prev_comment", view_key("jump", "comment", -1), "previous comment" },
  { { "n", "x" }, "next_warning", function(view)
    view.review:jump_to_warning(1)
  end, "next warning" },
  { { "n", "x" }, "prev_warning", function(view)
    view.review:jump_to_warning(-1)
  end, "previous warning" },
  { "n", "open", view_key("toggle"), "whole file / only changes; opens hidden lines and comments; goes to a warning" },
  { "n", "reviewed", function(view)
    view.review:toggle_reviewed()
  end, "file or folder is reviewed / not reviewed" },
  { "n", "reviewed_change", function(view)
    view.review:toggle_reviewed_change()
  end, "change is reviewed / not reviewed" },
  { "n", "reviewed_same", function(view)
    view.review:toggle_reviewed_same()
  end, "the same for all changes like this one; on a file's name: all files of its type" },
  { "n", "undo_mark", function(view)
    view.review:undo_mark()
  end, "take back the last marks" },
  { { "n", "x" }, "comment", function(view)
    view.review:comment()
  end, "comment; on a comment: change yours, or answer; on a file's name: on the file" },
  { "n", "comment_all", function(view)
    view.review:comment_all()
  end, "comment on the whole merge or pull request, or all local changes" },
  { "n", "list_comments", function(view)
    view.review:list_comments()
  end, "list of all comments, goes to the one you pick" },
  { "n", "delete_comment", function(view)
    view.review:delete_comment()
  end, "delete your comment" },
  { "n", "resolve", function(view)
    view.review:toggle_resolved()
  end, "comment is resolved (folds it) / open again" },
  { { "n", "x" }, "ask", function(view)
    view.review:ask()
  end, "ask Claude about the change; on a file's name: about the file; with lines or a comment selected: about those" },
  { "n", "start_review", function(view)
    view.review:toggle_reviewing()
  end, "start a review: comments wait until you send them; again: end it" },
  { "n", "send", function(view)
    view.review:finish()
  end, "menu: tell an agent, post to GitLab or GitHub, approve" },
  { "n", "fold", view_key("toggle_fold"), "close the file to one line / open it" },
  { "n", "toggle_grey", function()
    set("grey_unfolded", vim.g.review_grey_unfolded == false)
    vim.cmd("redraw!")
  end, "unfolded code: grey / normal colors" },
  { "n", "toggle_one_column", function(view)
    view:toggle_one_column()
    set("one_column", view.one_column)
  end, "side by side / one column" },
  { "n", "toggle_spaces", function(view)
    view:toggle_space()
    set("ignore_space", view.ignore_space)
  end, "ignore changes of spaces only / show them" },
  { "n", "toggle_one_file", function(view)
    view:toggle_one_file()
    set("one_file", view.one_file)
  end, "only this file / all files in one long scroll" },
  { "n", "toggle_reviewed_files", function(view)
    view:toggle_hide_reviewed()
    set("hide_reviewed", view.hide_reviewed)
  end, "hide reviewed files / show them" },
  { "n", "toggle_real_code", function(view)
    local review = view.review
    view:toggle_real_code(function()
      review:load_marks(view.files)
    end)
    review:save_progress()
    set("real_code", view.real_code)
    vim.notify("Only real code: " .. (view.real_code and "on" or "off"))
  end, "only real code: hide tests, docs, imports and comments / show them" },
  { "n", "toggle_comments", function(view)
    view.review:toggle_rule("hide_comments", "Hide changes of comments")
  end, "hide changes of code comments / show them" },
  { "n", "toggle_tests", function(view)
    view.review:toggle_rule("fold_tests", "Close tests")
  end, "close tests to one line / show them" },
  { "n", "toggle_moved_files", function(view)
    view.review:toggle_rule("skip_moved_files", "Skip files that only moved")
  end, "files that only moved are reviewed by themselves / not" },
  { "n", "toggle_map", function(view)
    view.review:toggle_map()
  end, "code map on the right: the changed functions in the order they are called / close it (Rust)" },
  { "n", "toggle_chat", function(view)
    view.review:toggle_chat()
  end, "chat with Claude on the right: your questions and the answers / close it" },
  { "n", "toggle_chapters", function(view)
    view.review:toggle_chapters()
  end, "chapterize: Claude puts the files into chapters, in the order to read them, and names suspicious spots / folders" },
  { "n", "next_in_stack", step_in_stack(1), "next merge request of the stack, it builds on this one" },
  { "n", "prev_in_stack", step_in_stack(-1), "the merge request before in the stack" },
  { "n", "add_file", function(view)
    view.review:add_files()
  end, "add files (Tab picks several)" },
  { "n", "remove_file", function(view)
    view.review:remove_file()
  end, "take this file out" },
  { "n", "definition", function(view)
    view.review:definition()
  end, "go to definition" },
  { "n", "session", function(view)
    require("better-review.agents").go_to(view.review.session)
  end, "go to the Claude session that made it" },
  { "n", "back", view_key("go_back"), "back, also from a definition and to the file shown before" },
  step_keys[1],
  step_keys[2],
  step_keys[3],
  step_keys[4],
  description_key,
  window_key,
  close_key,
  help_key,
}

---Notes the open reviews in a global: `:restart` saves those with the session ('sessionoptions' has "globals").
local function remember()
  local links = {}
  for _, review in pairs(reviews) do
    if not review.view.closed then
      links[#links + 1] = review.against and (review.whole and "whole:" or "") .. vim.uri_from_fname(review.repo.root) or review.forge.link(review.repo, review.iid)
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
    if vim.startswith(link, "file:") then
      M.open_local(vim.uri_to_fname(link))
    elseif vim.startswith(link, "whole:") then
      M.open_files(vim.uri_to_fname(link:sub(#"whole:" + 1)))
    else
      M.command(link)
    end
  end
end

---Goes to an open review and looks for what is new
---@param behind boolean? does not go there
---@return boolean whether there is one
local function focus(id, behind)
  local review = reviews[id]
  if not review or review.view.closed then
    return false
  end
  if not behind then
    review.view:focus()
  end
  review:fetch()
  return true
end

---@param fields table of the review: id, repo, and what it is about
---@param behind boolean? see View.open
local function create(title, fields, behind)
  local unknown = keymap.unknown()
  if #unknown > 0 then
    warn("better-review.nvim, keys: there is no " .. table.concat(unknown, ", "))
  end
  local in_box = vim.list_extend({ description_key, window_key, close_key, help_key }, vim.list_extend(vim.list_slice(step_keys), box_keys))
  local own = keys_for(fields.whole == true)
  for _, key in ipairs(fields.whole and keys or {}) do
    if ONLY_WHOLE[key[2]] == false then
      table.insert(own, { key[1], key[2], function()
        warn("These are whole files, there are no changes")
      end, "only for changes" })
    end
  end
  local view = view_module.open(title, keymap.resolve(own), keymap.resolve(in_box), fields.whole, behind)
  local review = setmetatable(vim.tbl_extend("error", { threads = {}, changes = {}, commits = {}, steps = {}, elsewhere = 0, view = view, forge = forge_of(fields.repo) }, fields), Review)
  view.review, reviews[review.id] = review, review
  review.start = store.read(review.id, "place")
  view.box = vim.g.review_hide_commits ~= true
  review.chapters = review.whole and {} or store.read(review.id, "chapters")
  review.wants_map = not review.whole and vim.g.review_map == true
  view.open_function = function(fn)
    review:open_function(fn)
  end
  view.chat_lines = function(width, live)
    return chat.rows(chat.of(review.id), width, review:chat_head(), function(path)
      return review:find_path(path)
    end, live)
  end
  view.on_question = function(text)
    return review:send_question(text)
  end
  view.on_read = function()
    review:save_progress()
  end
  view.go_from_chat = function(place)
    review:go_from_chat(place)
  end
  review:watch_chat()
  local answers = assert(vim.uv.new_fs_poll()) -- an agent may write some
  answers:start(drafts.file(review.id), 1000, vim.schedule_wrap(function()
    if not view.closed and not vim.deep_equal(drafts.all(review.id), review.shown_drafts) then
      review:show_threads()
    end
  end))
  local sorted = assert(vim.uv.new_fs_poll())
  sorted:start(store.path(review.id, "chapters"), 1000, vim.schedule_wrap(function()
    if not view.closed and not review.whole then
      review:take_chapters()
    end
  end))
  view.on_close = function()
    answers:close()
    sorted:close()
    if review.reading then
      review.reading:kill("sigterm")
    end
    chat.of(review.id).on_change, chat.of(review.id).on_tick = nil, nil -- it goes on
    review:save_place()
    remember()
  end
  remember()
  view:show({}, "Loading…")
  review:show_mode()
  return review
end

function open(repo, iid, behind)
  local id = id_of(repo, iid)
  if focus(id, behind) then
    return
  end
  local forge = forge_of(repo)
  local mr = forge.cached(repo, iid)
  local review = create(forge.sign .. iid .. (mr and " " .. mr.title or ""), { id = id, repo = repo, iid = iid, mr = mr }, behind)
  review:set_folder({ text = "waiting for " .. forge.name })
  review:fetch()
  if mr then
    review:set_description(mr)
    review:load(true)
  end
end

---Reviews what the checkout has that the default branch has not, committed or not
function M.open_local(dir)
  local checkout, err = git.checkout(dir)
  if not checkout then
    return warn(err)
  end
  local id = ("local:%s!%s"):format(checkout.root, checkout.branch)
  if focus(id) then
    return
  end
  local review = create("Local changes: " .. checkout.branch, { id = id, repo = { root = checkout.root }, against = checkout.against })
  review:set_folder({ text = "ready", path = checkout.root })
  review:fetch()
end

---Reviews whole files of a checkout. The list of them stays until the user takes them out.
---@param dir string
---@param path string? one to add
---@param place table? where to go in it
function M.open_files(dir, path, place)
  local root = git.root(dir)
  if not root then
    return warn("This folder is not a git checkout")
  end
  local id = whole.id(root)
  local name = path and git.inside(root, path)
  if name then
    whole.add(id, { name })
    place = vim.tbl_extend("error", { path = name }, place or {})
  elseif #whole.paths(id) == 0 then
    return warn("Open a file first, then :Review file")
  end
  local review = reviews[id]
  if review and not review.view.closed then
    review.view:focus()
  else
    review = create("Files: " .. vim.fs.basename(root), { id = id, repo = { root = root }, against = "", whole = true })
    review:set_folder({ text = "ready", path = root })
  end
  review:read_files(place)
end

---The file in the current window, at the cursor
local function open_current_file()
  local path = vim.api.nvim_buf_get_name(0)
  if vim.bo.buftype ~= "" or vim.fn.filereadable(path) == 0 then
    return M.open_files(vim.fn.getcwd())
  elseif vim.bo.modified then
    warn("This file has changes that are not saved, the review shows what is on disk")
  end
  local line = vim.fn.line(".")
  M.open_files(vim.fs.dirname(path), path, { side = "new", line = line, text = vim.fn.getline(line) })
end

---The list of all open ones
---@param repo table? nil: of all projects
---@param popup boolean?
local function overview(repo, popup)
  local list, rex = require("better-review.list"), require("better-review.rex")
  list.show(repo, {
    id = id_of,
    last = function(repo, mr)
      return progress.last(id_of(repo, mr.iid), mr.head)
    end,
    approved = function(repo, mr) -- counts as reviewed, as inside of a review
      store.write(id_of(repo, mr.iid), "reviewed", { head = mr.head })
      progress.save(id_of(repo, mr.iid), mr.head, 0, 0)
    end,
    hide_drafts = function(on)
      set("hide_drafts", on)
    end,
    open = function(project, mr, done, behind)
      local name = forge_of(project).sign .. mr.iid
      local function here()
        local from = vim.api.nvim_get_current_buf()
        open(project, mr.iid, behind)
        vim.b[reviews[id_of(project, mr.iid)].view.buf.new].review_from = from
        if behind then
          vim.notify(("Opened %s in the background"):format(name))
        end
      end
      if repo or not rex.is_here() then
        return here()
      end
      local go = behind and rex.open_behind or rex.open
      go(project, mr.iid, forge_of(project).link(project, mr.iid), here, function(err)
        if err then
          vim.notify(("Cannot open %s: %s"):format(name, err), vim.log.levels.ERROR)
        elseif behind then
          vim.notify(("Opened %s in the nvim of %s"):format(name, vim.fs.basename(project.path)))
        elseif done then
          done()
        end
      end)
    end,
  }, popup)
end

---The checkout of a linked project: here, or a folder in or next to this one.
local function checkout_of(here, host, path)
  local function is_it(repo)
    return repo and repo.host == host and repo.path:lower() == path:lower()
  end
  if is_it(here) then
    return here
  end
  local name = vim.fs.basename(path)
  local cwd = vim.fn.getcwd()
  for _, parent in ipairs({ cwd, vim.fs.dirname(here and here.root or cwd) }) do
    local dir = vim.fs.joinpath(parent, name)
    local repo = vim.fn.isdirectory(dir) == 1 and git.repo(dir)
    if is_it(repo) then
      return repo
    end
  end
end

---@param arg string number, link, "all", "local", "file", or empty for the list
---@param popup boolean? see list.show
---@param behind boolean? opens a merge request without going there
function M.command(arg, popup, behind)
  arg = vim.trim(arg)
  if arg == "all" then
    return overview(nil, popup)
  end
  if arg == "local" then
    return M.open_local(vim.fn.getcwd())
  end
  if arg == "file" then
    return open_current_file()
  end
  local repo = git.repo(vim.fn.getcwd())
  local iid, link = git.parse_mr(arg)
  if link then
    repo = checkout_of(repo, link.host, link.path)
    if not repo then
      return warn(("No checkout of %s found here. Start nvim in it, or in the folder next to it."):format(link.path))
    end
  elseif not iid and arg ~= "" then
    return warn(USAGE)
  elseif not repo then
    return warn("This folder is not a git checkout with an `origin`")
  end
  if iid then
    open(repo, iid, behind)
  else
    overview(repo)
  end
end

return M
