-- Which files are reviewed, kept on disk per merge request. A mark belongs to one version of a file's change:
-- it is gone when new commits change the file, and back if they are taken back.
local M = {}

local function path_of(id)
  return vim.fs.joinpath(vim.fn.stdpath("state"), "review.nvim", (id:gsub("/", "%%")) .. ".json")
end

local function version(file)
  return file.old_sha .. ":" .. file.new_sha
end

local function read(id)
  local handle = io.open(path_of(id))
  if not handle then
    return {}
  end
  local ok, marks = pcall(vim.json.decode, handle:read("*a"))
  handle:close()
  return ok and type(marks) == "table" and marks or {}
end

---Sets `reviewed` on the files that are
function M.load(id, files)
  local marks = read(id)
  for _, file in ipairs(files) do
    file.reviewed = marks[file.path] == version(file)
  end
end

function M.set(id, file, reviewed)
  local marks = read(id) -- again: another nvim may have added some
  marks[file.path] = reviewed and version(file) or nil
  vim.fn.mkdir(vim.fs.dirname(path_of(id)), "p")
  vim.fn.writefile({ vim.json.encode(marks) }, path_of(id))
  file.reviewed = reviewed
end

return M
