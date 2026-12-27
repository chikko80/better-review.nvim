-- Which files are reviewed, kept on disk per merge request. A mark belongs to one version of a file's change:
-- it is gone when new commits change the file, and back if they are taken back. The change that only some of the
-- commits make is another version, so a file has a list of them.
local store = require("better-review.store")
local M = {}

local function version(file)
  return file.old_sha .. ":" .. file.new_sha
end

---@param mark string|string[]|nil one version alone is how it was saved before
local function versions(mark)
  return type(mark) == "table" and mark or { mark }
end

---Sets `reviewed` on the files that are
function M.load(id, files)
  local marks = store.read(id)
  for _, file in ipairs(files) do
    file.reviewed = vim.tbl_contains(versions(marks[file.path]), version(file))
  end
end

function M.set(id, file, reviewed)
  local marks = store.read(id) -- again: another nvim may have added some
  local list = vim.tbl_filter(function(mark)
    return mark ~= version(file)
  end, versions(marks[file.path]))
  if reviewed then
    table.insert(list, version(file))
  end
  marks[file.path] = #list > 0 and list or nil
  store.write(id, nil, marks)
  file.reviewed = reviewed
end

return M
