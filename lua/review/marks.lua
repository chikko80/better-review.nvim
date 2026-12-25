-- Which files are reviewed, kept on disk per merge request. A mark belongs to one version of a file's change:
-- it is gone when new commits change the file, and back if they are taken back.
local store = require("review.store")
local M = {}

local function version(file)
  return file.old_sha .. ":" .. file.new_sha
end

---Sets `reviewed` on the files that are
function M.load(id, files)
  local marks = store.read(id)
  for _, file in ipairs(files) do
    file.reviewed = marks[file.path] == version(file)
  end
end

function M.set(id, file, reviewed)
  local marks = store.read(id) -- again: another nvim may have added some
  marks[file.path] = reviewed and version(file) or nil
  store.write(id, nil, marks)
  file.reviewed = reviewed
end

return M
