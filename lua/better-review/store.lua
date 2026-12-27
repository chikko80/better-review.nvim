-- What the user did in a review, kept on disk: one small JSON file per merge request and kind.
local M = {}

---@return string the file
function M.path(id, kind)
  return vim.fs.joinpath(vim.fn.stdpath("state"), "better-review.nvim", (id:gsub("/", "%%")) .. (kind and "." .. kind or "") .. ".json")
end

local function read(path)
  local handle = io.open(path)
  if not handle then
    return {}
  end
  local ok, data = pcall(vim.json.decode, handle:read("*a"))
  handle:close()
  return ok and type(data) == "table" and data or {}
end

local function write(path, data)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  -- Not in place: a full disk or a crash would leave half a file
  if vim.fn.writefile({ vim.json.encode(data) }, path .. ".new") ~= 0 or not vim.uv.fs_rename(path .. ".new", path) then
    error("Cannot save to " .. path)
  end
end

function M.read(id, kind)
  return read(M.path(id, kind))
end

function M.write(id, kind, data)
  write(M.path(id, kind), data)
end

---Changes a file that another nvim or an agent may be changing too: one after the other
---@param change fun(data: table): boolean? in place; false: leave the file as it is
function M.update(path, change)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local lock = path .. ".lock"
  local free = vim.wait(3000, function()
    local stat = vim.uv.fs_stat(lock)
    if stat and os.time() - stat.mtime.sec > 10 then -- of one that crashed
      vim.uv.fs_rmdir(lock)
    end
    return vim.uv.fs_mkdir(lock, tonumber("700", 8)) ~= nil
  end, 20)
  if not free then
    error("Cannot save, something else is writing to " .. path)
  end
  local ok, err = pcall(function()
    local data = read(path)
    if change(data) ~= false then
      write(path, data)
    end
  end)
  vim.uv.fs_rmdir(lock)
  if not ok then
    error(err, 0)
  end
end

return M
