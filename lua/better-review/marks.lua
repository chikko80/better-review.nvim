-- Which files are reviewed, kept on disk per merge request. A mark belongs to one version of a file's change:
-- it is gone when new commits change the file, and back if they are taken back. The change that only some of the
-- commits make is another version, so a file has a list of them.
local store = require("better-review.store")
local M = {}
local NOT = "not " -- before a version: the user wants to read it, though only comments have changed

local function version(file)
  return file.old_sha .. ":" .. file.new_sha
end

---@param mark string|string[]|nil one version alone is how it was saved before
local function versions(mark)
  return type(mark) == "table" and mark or { mark }
end

---Sets `reviewed` on the files that are, and `only_comments` on those that count as that because no code has changed
function M.load(id, files)
  local marks = store.read(id)
  for _, file in ipairs(files) do
    local list = versions(marks[file.path])
    file.reviewed = vim.tbl_contains(list, version(file))
    if vim.g.review_skip_comment_only == true and not file.reviewed then
      file.only_comments = require("better-review.only_comments").check(file)
      file.reviewed = file.only_comments and not vim.tbl_contains(list, NOT .. version(file))
    end
  end
end

function M.set(id, file, reviewed)
  local marks = store.read(id) -- again: another nvim may have added some
  local list = vim.tbl_filter(function(mark)
    return mark ~= version(file) and mark ~= NOT .. version(file)
  end, versions(marks[file.path]))
  if reviewed then
    table.insert(list, version(file))
  elseif file.only_comments then
    table.insert(list, NOT .. version(file))
  end
  marks[file.path] = #list > 0 and list or nil
  store.write(id, nil, marks)
  file.reviewed = reviewed
end

return M
