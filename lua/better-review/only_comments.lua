-- Whether only comments of a file have changed. Treesitter says what a comment is.
local syntax = require("better-review.syntax")
local M = {}

-- Comments that a program or a reviewer goes by: a change of one is not skipped
local ACTIVE = {
  "^#!", "safety", "noqa", "nosec", "nolint", "lint:", "eslint", "tslint", "biome", "prettier", "@ts%-", "type: ?ignore", "mypy:", "pyright:",
  "pylint", "pragma", "fmt: ?%a+", "rustfmt", "clippy", "shellcheck", "go:%a", "%+build", "coding[:=]", "@jsx", "webpack", "istanbul", "luacheck",
  "stylua", "%-%-%-@diagnostic", "syntax=",
}

local queries = {} ---@type table<string, vim.treesitter.Query|false> by language

---The comments and the strings of a language; false if it has no comments
local function query_of(lang)
  if queries[lang] == nil then
    local found, has_comments = {}, false
    for name, named in pairs(vim.treesitter.language.inspect(lang).symbols) do
      local comment = name:lower():find("comment") -- XML says Comment
      if named and not name:find("^_") and (comment or name:find("string") or name:find("heredoc") or name:find("scalar")) then
        has_comments = has_comments or comment ~= nil
        local capture = ("(%s) @%s"):format(name, comment and "comment" or "string")
        if pcall(vim.treesitter.query.parse, lang, capture) then -- not every symbol can be asked for
          table.insert(found, capture)
        end
      end
    end
    queries[lang] = has_comments and vim.treesitter.query.parse(lang, table.concat(found, "\n")) or false
  end
  return queries[lang]
end

---@return string[]? code the lines without comments, and without empty ones
---@return string[]? active blocks of comments that do something
local function read(path, lines)
  local parser, source = syntax.parser_for(path, lines)
  local query = parser and query_of(parser:lang())
  local root = query and parser:parse()[1]:root()
  if not root or root:has_error() then -- then a "comment" may be something else
    return
  end
  local code, blocks, pos = {}, {}, 1
  local last_comment -- row where the last one ended
  for id, node in query:iter_captures(root, source) do
    local row, _, from, end_row, end_col, to = node:range(true)
    if from + 1 >= pos then -- else it is a part of the one before
      local between = source:sub(pos, from)
      table.insert(code, between)
      if query.captures[id] == "string" then
        table.insert(code, (source:sub(from + 1, to):gsub("\n", "\0"))) -- its empty lines count
        last_comment = nil
      else
        if last_comment and row <= last_comment + 1 and not between:find("%S") then
          blocks[#blocks] = blocks[#blocks] .. "\n" .. source:sub(from + 1, to)
        else
          table.insert(blocks, source:sub(from + 1, to))
        end
        table.insert(code, "\n")
        last_comment = end_col == 0 and end_row - 1 or end_row -- some have their line end in them
        if source:sub(from + 1, from + 2) == "#!" then -- what is below it is a normal comment
          last_comment = nil
        end
      end
      pos = to + 1
    end
  end
  table.insert(code, source:sub(pos))
  local kept = {}
  for line in vim.gsplit(table.concat(code), "\n", { plain = true }) do
    line = line:gsub("%s+$", "")
    if line ~= "" then
      table.insert(kept, line)
    end
  end
  return kept, vim.tbl_filter(function(block)
    local lower = block:lower()
    return vim.iter(ACTIVE):any(function(pattern)
      return lower:find(pattern) ~= nil
    end)
  end, blocks)
end

---Only for files that were there before under the same name. Empty lines may have changed too.
function M.check(file)
  if file.status ~= "M" or file.binary then
    return false
  end
  local old, old_active = read(file.old_path, file.old_lines)
  if not old then
    return false
  end
  local new, new_active = read(file.path, file.new_lines)
  return vim.deep_equal(old, new) and vim.deep_equal(old_active, new_active)
end

return M
