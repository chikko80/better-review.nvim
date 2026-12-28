-- What is a test: whole files by their name, and the test modules inside of normal files.
local diff = require("better-review.diff")
local syntax = require("better-review.syntax")
local M = {}

local NAMES = { "_test%.%w+$", "^test_.*%.py$", "%.test%.[jt]sx?$", "%.spec%.%w+$", "_spec%.%w+$", "^tests%.rs$" }

---@param path string
function M.is_file(path)
  local name = vim.fs.basename(path)
  return ("/" .. path):find("/tests?/") ~= nil or vim.iter(NAMES):any(function(pattern)
    return name:find(pattern) ~= nil
  end)
end

---Whether the file is one line until the user opens it
function M.starts_closed(file)
  return not file.whole and (diff.is_generated(file) or vim.g.review_fold_tests == true and M.is_file(file.path))
end

---Per file type: a word without which there is none, and the first and last lines of the test modules
M.modules = {
  rust = { hint = "cfg(", find = function(root, source)
    local found, start = {}, nil
    for node in root:iter_children() do
      local text = node:type() == "attribute_item" and vim.treesitter.get_node_text(node, source):gsub("%s", "")
      if text and (text:find("^#%[cfg%(test%)") or text:find("^#%[cfg%(all%(test[,)]")) then
        start = node:range() + 1
      elseif start and node:type() == "mod_item" then
        table.insert(found, { start, select(3, node:range()) + 1 })
        start = nil
      elseif not text and not node:type():find("comment") then
        start = nil
      end
    end
    return found
  end },
}

---@return { [1]: integer, [2]: integer }[]
local function modules_of(file, side)
  file.tests = file.tests or {}
  if not file.tests[side] then
    file.tests[side] = {}
    local path, lines = side == "old" and file.old_path or file.path, file[side .. "_lines"]
    local language = M.modules[vim.filetype.match({ filename = path }) or ""]
    if language and not M.is_file(path) and not diff.is_generated(file) and table.concat(lines, "\n"):find(language.hint, 1, true) then
      local parser, source = syntax.parser_for(path, lines)
      file.tests[side] = parser and language.find(parser:parse()[1]:root(), source) or {}
    end
  end
  return file.tests[side]
end

---Which test module all of a change is in
---@return integer?
function M.module(file, change)
  local module
  for _, side in ipairs({ "old", "new" }) do
    local first, count = change[side], change[side .. "_n"]
    if count > 0 then
      module = nil
      for i, range in ipairs(modules_of(file, side)) do
        module = range[1] <= first and first + count - 1 <= range[2] and i or module
      end
      if not module then
        return
      end
    end
  end
  return module
end

---The changes, with the test modules of a new file (or a deleted one) as their own ones: that is one change from top to bottom
---@param changed table the file, or diff.without_space() of it
---@return table[]
function M.split(file, changed)
  if changed.split then
    return changed.split
  end
  local out, is_split = {}, false
  for _, change in ipairs(changed.changes) do
    local side = change.old_n == 0 and "new" or change.new_n == 0 and "old" or nil
    local from, last = side and change[side], side and change[side] + change[side .. "_n"] - 1
    local function add(to)
      if from <= to then
        local part = { old = change.old, old_n = 0, new = change.new, new_n = 0 }
        part[side], part[side .. "_n"], from = from, to - from + 1, to + 1
        table.insert(out, part)
      end
    end
    for _, range in ipairs(side and modules_of(file, side) or {}) do
      if from < range[1] and range[1] <= last or from <= range[2] and range[2] < last then
        is_split = true
        add(range[1] - 1)
        add(math.min(range[2], last))
      end
    end
    if side then
      add(last)
    else
      table.insert(out, { old = change.old, old_n = change.old_n, new = change.new, new_n = change.new_n }) -- gets a key with the others
    end
  end
  changed.split = is_split and out or changed.changes
  return changed.split
end

return M
