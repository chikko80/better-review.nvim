-- Which files have real code in their changes: more than tests, documentation, comments and imports. If in doubt, they have.
local diff = require("better-review.diff")
local only_comments = require("better-review.only_comments")
local tests = require("better-review.tests")
local M = {}

local DOCS = { md = true, markdown = true, rst = true, adoc = true, asciidoc = true }
-- Without an ending or with .txt: other .txt files may be read by a program, like requirements.txt
local DOC_NAMES = { readme = true, changelog = true, changes = true, history = true, contributing = true, authors = true, license = true, licence = true, copying = true, notice = true, todo = true }

---@param path string
function M.is_docs(path)
  local name = vim.fs.basename(path):lower()
  return DOCS[name:match("%.([^.]+)$")] or DOC_NAMES[name:gsub("%.txt$", "")] or false
end

---@param changed table the file, or diff.without_space() of it
function M.has_code(file, changed)
  if changed.has_code == nil then
    local by_name = vim.iter({ file.path, file.old_path }):all(function(path) -- both: code may have been moved into a test
      return tests.is_file(path) or M.is_docs(path)
    end)
    local changes = tests.split(file, changed)
    changed.has_code = not by_name and (#changes == 0 or diff.is_generated(file) or not only_comments.check(file) and vim.iter(changes):any(function(change)
      return M.is_code(file, change)
    end))
  end
  return changed.has_code
end

---Whether a change of a file is more than a test, comments and imports
function M.is_code(file, change)
  return diff.is_generated(file) or not tests.module(file, change) and only_comments.has_code(file, change)
end

return M
