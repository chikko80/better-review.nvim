-- Which files are reviewed, kept on disk per merge request. A mark belongs to one version of a file's change:
-- it is gone when new commits change the file, and back if they are taken back. The change that only some of the
-- commits make is another version, so a file has a list of them. Single changes are in there too, by their key
-- (see diff.name): those stay when something else in the file changes.
local store = require("better-review.store")
local diff = require("better-review.diff")
local M = {}
local NOT = "not " -- before a version: the user wants to read it, though only comments have changed
local CHANGE = "change " -- before the key of a single change

local function version(file)
  return file.old_sha .. ":" .. file.new_sha
end

---@param mark string|string[]|nil one version alone is how it was saved before
local function versions(mark)
  return type(mark) == "table" and mark or { mark }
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

---Sets `reviewed` on the files that are, and `only_comments` on those that count as that because no code has changed.
---`marked` has the keys of the single changes that are reviewed; all of them: the file is too.
---@param changes_of? fun(file: table): table[] those that are shown
function M.load(id, files, changes_of)
  local marks = store.read(id)
  for _, file in ipairs(files) do
    local list = versions(marks[file.path])
    file.marked = marked(list)
    local changes = changes_of and next(file.marked) and diff.name(file, changes_of(file)) or {}
    file.reviewed = vim.tbl_contains(list, version(file)) or #changes > 0 and vim.iter(changes):all(function(change)
      return file.marked[change.key] ~= nil
    end)
    if vim.g.review_skip_comment_only == true and not file.reviewed then
      file.only_comments = require("better-review.only_comments").check(file)
      file.reviewed = file.only_comments and not vim.tbl_contains(list, NOT .. version(file))
    end
  end
end

---@param changes table<string, boolean>? keys of single changes that are reviewed now, or not anymore
function M.set(id, file, reviewed, changes)
  local marks = store.read(id) -- again: another nvim may have added some
  local list = vim.tbl_filter(function(mark)
    local change = vim.startswith(mark, CHANGE) and mark:sub(#CHANGE + 1)
    return mark ~= version(file) and mark ~= NOT .. version(file) and not (change and changes and changes[change] ~= nil)
  end, versions(marks[file.path]))
  if reviewed then
    table.insert(list, version(file))
  elseif file.only_comments then
    table.insert(list, NOT .. version(file))
  end
  for key, on in pairs(changes or {}) do
    table.insert(list, on and CHANGE .. key or nil)
  end
  marks[file.path] = #list > 0 and list or nil
  store.write(id, nil, marks)
  file.reviewed, file.marked = reviewed, marked(list)
end

return M
