-- Whole files as they are on disk, for a review without a change (`:Review file`).
local diff = require("better-review.diff")
local git = require("better-review.git")
local store = require("better-review.store")
local M = {}
local KIND = "files" -- the list of paths, in the state folder

---@return string id of the review: one per checkout
function M.id(root)
  return "files:" .. root
end

---@return string[] paths in the review, inside of the checkout
function M.paths(id)
  return store.read(id, KIND)
end

---@param change fun(paths: table<string, true>) in place
local function update(id, change)
  store.update(store.path(id, KIND), function(paths)
    local set = {}
    for i, path in ipairs(paths) do
      set[path], paths[i] = true, nil
    end
    change(set)
    vim.list_extend(paths, vim.tbl_keys(set))
    table.sort(paths) -- like in a diff
  end)
end

function M.add(id, paths)
  update(id, function(set)
    for _, path in ipairs(paths) do
      set[path] = true
    end
  end)
end

---@param path string? nil: all
function M.remove(id, path)
  update(id, function(set)
    for _, name in ipairs(path and { path } or vim.tbl_keys(set)) do
      set[name] = nil
    end
  end)
end

---A file like those of git.diff, but without changes. `whole` tells them apart.
---@param before table? the one from the last time, is kept if it is still the same
local function read(root, path, before)
  local handle = io.open(vim.fs.joinpath(root, path), "rb")
  local text = handle and handle:read("*a")
  if handle then
    handle:close()
  end
  local sha = text and vim.fn.sha256(text) or "gone"
  if before and before.new_sha == sha then
    return before
  end
  local binary = text ~= nil and text:find("\0", 1, true) ~= nil
  local none = { hunks = {}, changes = {}, added = 0, removed = 0 }
  return vim.tbl_extend("error", {
    path = path, old_path = path, status = "", old_sha = "", new_sha = sha, old_lines = {}, no_space = none,
    new_lines = text and not binary and diff.lines(text) or {}, whole = true, binary = binary, gone = not text,
  }, vim.deepcopy(none))
end

---@param before table[] those shown now
---@return table[] files
---@return boolean changed whether that is something else than before
function M.read(root, id, before)
  local by_path, files, changed = {}, {}, false
  for _, file in ipairs(before) do
    by_path[file.path] = file
  end
  for i, path in ipairs(M.paths(id)) do
    files[i] = read(root, path, by_path[path])
    changed = changed or files[i] ~= before[i]
  end
  return files, changed or #files ~= #before
end

---Lets the user pick files of the checkout: with snacks.nvim several (Tab), last used ones first
---@param cb fun(paths: string[]) inside of the checkout
function M.pick(root, cb)
  local prompt = "Add files to the review"
  if package.loaded["snacks"] and _G.Snacks then
    return Snacks.picker.smart({
      title = prompt, cwd = root, multi = { "recent", "files" }, filter = { cwd = root }, matcher = { sort_empty = false },
      confirm = function(picker)
        local paths = {}
        for _, item in ipairs(picker:selected({ fallback = true })) do
          local path = Snacks.picker.util.path(item)
          table.insert(paths, path and git.inside(root, path))
        end
        picker:close()
        vim.schedule(function() cb(paths) end)
      end,
    })
  end
  local listed = vim.system({ "git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard" }):wait()
  vim.ui.select(vim.split(listed.stdout, "\0", { plain = true, trimempty = true }), { prompt = prompt }, function(path)
    cb({ path })
  end)
end

return M
