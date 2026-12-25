-- What the user did in a review, kept on disk: one small JSON file per merge request and kind.
local M = {}

local function path_of(id, kind)
  return vim.fs.joinpath(vim.fn.stdpath("state"), "review.nvim", (id:gsub("/", "%%")) .. (kind and "." .. kind or "") .. ".json")
end

function M.read(id, kind)
  local handle = io.open(path_of(id, kind))
  if not handle then
    return {}
  end
  local ok, data = pcall(vim.json.decode, handle:read("*a"))
  handle:close()
  return ok and type(data) == "table" and data or {}
end

function M.write(id, kind, data)
  local path = path_of(id, kind)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  -- Not in place: a full disk or a crash would leave half a file
  if vim.fn.writefile({ vim.json.encode(data) }, path .. ".new") ~= 0 or not vim.uv.fs_rename(path .. ".new", path) then
    error("Cannot save to " .. path)
  end
end

return M
