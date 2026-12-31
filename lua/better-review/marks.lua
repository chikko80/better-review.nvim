-- Which files are reviewed, kept on disk per merge request. A mark belongs to one version of a file's change:
-- it is gone when new commits change the file, and back if they are taken back. The change that only some of the
-- commits make is another version, so a file has a list of them. Single changes are in there too, by their key
-- (see diff.name): those stay when something else in the file changes.
local store = require("better-review.store")
local M = {}
local NOT = "not " -- before a version: the user wants to read it, though it was skipped
local CHANGE = "change " -- before the key of a single change
local PART = CHANGE .. "fn " -- before the key of a function in the code map, which may be only a part of a change

local function version(file)
  return file.old_sha .. ":" .. file.new_sha
end

---@param mark string|string[]|nil one version alone is how it was saved before
local function versions(mark)
  return type(mark) == "table" and mark or { mark }
end

---Why nobody has to read the file, if the user wants such files skipped
---@param changes table[] those that are to be read
---@param total integer all that are shown
---@return string?
local function reason(file, changes, total)
  if vim.g.review_skip_moved_files == true and file.status == "R" and file.old_sha == file.new_sha then
    return "only moved"
  elseif vim.g.review_hide_comments == true and (#changes == 0 and total > 0 or require("better-review.only_comments").check(file)) then
    return "only comments"
  end
end

---@return table<string, true> keys of changes
local function marked(list)
  local keys = {}
  for _, mark in ipairs(list) do
    if vim.startswith(mark, CHANGE) then
      keys[mark:sub(#CHANGE + 1)] = true
    end
  end
  return keys
end

---Sets `reviewed` on the files that are, and `skipped` on those that count as that by themselves: it says why.
---`marked` has the keys of the single changes that are reviewed; all of them: the file is too.
---`partly`: only real code counts, and there is something else in it that nobody has reviewed.
---@param changes_of? fun(file: table): table[], integer, table[]? those that are to be read, how many are shown, and those that do not count
function M.load(id, files, changes_of)
  local marks = store.read(id)
  for _, file in ipairs(files) do
    local list = versions(marks[file.path])
    file.marked = marked(list)
    local changes, total, rest = {}, 0, nil
    if changes_of then
      changes, total, rest = changes_of(file)
    end
    local whole = vim.tbl_contains(list, version(file))
    file.reviewed = whole or #changes > 0 and vim.iter(changes):all(function(change)
      return file.marked[change.key] ~= nil
    end)
    file.partly = not whole and file.reviewed and vim.iter(rest or {}):any(function(change)
      return file.marked[change.key] == nil
    end) or nil
    file.skipped = not file.reviewed and reason(file, changes, total) or nil
    file.reviewed = file.reviewed or file.skipped ~= nil and not vim.tbl_contains(list, NOT .. version(file))
  end
end

---@param changes table<string, boolean>? keys of single changes that are reviewed now, or not anymore
local function set(marks, file, reviewed, changes, partly)
  local takes_away = vim.tbl_contains(vim.tbl_values(changes or {}), false)
  local list = vim.tbl_filter(function(mark)
    if takes_away and vim.startswith(mark, PART) then -- its change may be the one that is not reviewed anymore
      return false
    end
    local change = vim.startswith(mark, CHANGE) and mark:sub(#CHANGE + 1)
    return mark ~= version(file) and mark ~= NOT .. version(file) and not (change and changes and changes[change] ~= nil)
  end, versions(marks[file.path]))
  if reviewed and partly then
    -- its marked changes say so, but only as long as nothing else counts
  elseif reviewed then
    table.insert(list, version(file))
  elseif file.skipped then
    table.insert(list, NOT .. version(file))
  end
  for key, on in pairs(changes or {}) do
    table.insert(list, on and CHANGE .. key or nil)
  end
  marks[file.path] = #list > 0 and list or nil
  file.reviewed, file.marked, file.partly = reviewed, marked(list), reviewed and partly or nil
end

---@param list { file: table, reviewed: boolean, changes: table<string, boolean>?, partly: boolean? }[] partly: see load()
---@return table<string, string[]|false> before what was saved for these files, see restore()
function M.set_all(id, list)
  local marks, before = store.read(id), {} -- again: another nvim may have added some
  for _, one in ipairs(list) do
    before[one.file.path] = marks[one.file.path] or false
    set(marks, one.file, one.reviewed, one.changes, one.partly)
  end
  store.write(id, nil, marks)
  return before
end

---@param before table<string, string[]|false> see set_all
function M.restore(id, before)
  local marks = store.read(id)
  for path, list in pairs(before) do
    marks[path] = list or nil
  end
  store.write(id, nil, marks)
end

function M.set(id, file, reviewed, changes)
  M.set_all(id, { { file = file, reviewed = reviewed, changes = changes } })
end

return M
