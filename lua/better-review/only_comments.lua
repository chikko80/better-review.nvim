-- What is only a comment or an import in the changes. Treesitter says what they are.
local diff = require("better-review.diff")
local is_import = require("better-review.lsp").is_import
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
function M.query_of(lang)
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

local import_queries = {} ---@type table<string, vim.treesitter.Query|false> by language

---@return table<integer, true> lines with nothing but an import, or a part of one
local function imports_in(root, source, lines, lang)
  if import_queries[lang] == nil then
    local found = {}
    for name, named in pairs(vim.treesitter.language.inspect(lang).symbols) do
      if named and is_import(name) and not (lang:find("^php") and name == "use_declaration") then -- that one puts a trait into a class
        table.insert(found, ("(%s) @import"):format(name))
      end
    end
    import_queries[lang] = #found > 0 and vim.treesitter.query.parse(lang, table.concat(found, "\n"))
  end
  local out = {}
  for _, node in (import_queries[lang] and import_queries[lang]:iter_captures(root, source) or function() end) do
    local row, col, from, end_row, end_col = node:range(true)
    if end_col == 0 then -- some have their line end in them
      end_row, end_col = end_row - 1, #lines[end_row]
    end
    local text = source:sub(from + 1, from + 6)
    local exports = text:find("^pub") or text == "export" -- others may use it from here
    if not exports and not (lines[row + 1]:sub(1, col) .. lines[end_row + 1]:sub(end_col + 1)):find("%S") then
      for line = row + 1, end_row + 1 do
        out[line] = true
      end
    end
  end
  return out
end

---@class Reading
---@field code string[] the lines without comments, and without empty ones
---@field active string[] blocks of comments that do something
---@field only table<integer, true> lines with nothing but a comment
---@field idle table<integer, true> those of them that do nothing
---@field has_code table<integer, true> lines with something else, also the empty ones in a string
---@field imports table<integer, true> lines with nothing but an import, or a part of one

---@return Reading? nil: there is no parser, or it does not understand the file
local function read(path, lines)
  if #lines == 0 then
    return { code = {}, active = {}, only = {}, idle = {}, has_code = {}, imports = {} }
  end
  local parser, source = syntax.parser_for(path, lines)
  local query = parser and M.query_of(parser:lang())
  local root = query and parser:parse()[1]:root()
  if not root or root:has_error() then -- then a "comment" may be something else
    return
  end
  local code, blocks, pos = {}, {}, 1
  local last_comment -- row where the last one ended
  local lnum, has_code, block_of = 1, {}, {} -- the line that `pos` is in; per line
  local function walk(text, block, is_string)
    local parts = vim.split(text, "\n", { plain = true })
    for i, part in ipairs(parts) do
      if block and (i < #parts or part ~= "") then
        block_of[lnum] = block_of[lnum] or block
      elseif not block and (part:find("%S") or is_string and i < #parts) then
        has_code[lnum] = true
      end
      lnum = lnum + (i < #parts and 1 or 0)
    end
  end
  for id, node in query:iter_captures(root, source) do
    local row, _, from, end_row, end_col, to = node:range(true)
    if from + 1 >= pos then -- else it is a part of the one before
      local between = source:sub(pos, from)
      table.insert(code, between)
      walk(between)
      if query.captures[id] == "string" then
        table.insert(code, (source:sub(from + 1, to):gsub("\n", "\0"))) -- its empty lines count
        walk(source:sub(from + 1, to), nil, true)
        last_comment = nil
      else
        if last_comment and row <= last_comment + 1 and not between:find("%S") then
          blocks[#blocks] = blocks[#blocks] .. "\n" .. source:sub(from + 1, to)
        else
          table.insert(blocks, source:sub(from + 1, to))
        end
        table.insert(code, "\n")
        walk(source:sub(from + 1, to), #blocks)
        last_comment = end_col == 0 and end_row - 1 or end_row -- some have their line end in them
        if source:sub(from + 1, from + 2) == "#!" then -- what is below it is a normal comment
          last_comment = nil
        end
      end
      pos = to + 1
    end
  end
  table.insert(code, source:sub(pos))
  walk(source:sub(pos))
  local kept = {}
  for line in vim.gsplit(table.concat(code), "\n", { plain = true }) do
    line = line:gsub("%s+$", "")
    if line ~= "" then
      table.insert(kept, line)
    end
  end
  local out = { code = kept, active = {}, only = {}, idle = {}, has_code = has_code, imports = imports_in(root, source, lines, parser:lang()) }
  local is_active = {}
  for i, block in ipairs(blocks) do
    local lower = block:lower()
    is_active[i] = vim.iter(ACTIVE):any(function(pattern)
      return lower:find(pattern) ~= nil
    end)
    table.insert(out.active, is_active[i] and block or nil)
  end
  for line, block in pairs(block_of) do
    if not has_code[line] then
      out.only[line], out.idle[line] = true, not is_active[block] or nil
    end
  end
  return out
end

---One half of a file, read once
---@param side "old"|"new"
---@return Reading|false
local function reading(file, side)
  file.reading = file.reading or {}
  if file.reading[side] == nil then
    file.reading[side] = read(side == "old" and file.old_path or file.path, file[side .. "_lines"]) or false
  end
  return file.reading[side]
end

---Only for files that were there before under the same name. Empty lines may have changed too.
function M.check(file)
  if file.status ~= "M" or file.binary then
    return false
  end
  local old = reading(file, "old")
  local new = old and reading(file, "new")
  return new and vim.deep_equal(old.code, new.code) and vim.deep_equal(old.active, new.active)
end

---Whether both halves are understood, and no line became a comment, or code, without being changed itself (a new `/*` above it)
local function is_clear(file)
  if file.comments_clear == nil then
    file.comments_clear = false
    local old = not file.binary and file.status ~= "T" and not diff.is_generated(file) and reading(file, "old")
    local new = old and reading(file, "new")
    if not new then
      return false
    end
    local o, n = 1, 1
    local function same_until(line)
      while o < line do
        if old.only[o] ~= new.only[n] then
          return false
        end
        o, n = o + 1, n + 1
      end
      return true
    end
    for _, change in ipairs(file.changes) do
      if not same_until(change.old) then
        return false
      end
      o, n = change.old + change.old_n, change.new + change.new_n
    end
    file.comments_clear = same_until(#file.old_lines + 1)
  end
  return file.comments_clear
end

---The lines of a change that are only a comment, but not one that does something, or only an import
---@param with_imports boolean? else those are code
---@return { what: "comments"|"imports", old: table<integer, true>, new: table<integer, true> }[]? parts `all`: there is nothing else, but for empty lines
local function parts_of(file, change, with_imports)
  local cache = with_imports and "no_code" or "comments"
  if change[cache] == nil then
    change[cache] = false
    if is_clear(file) then
      local by_what, empty = { comments = { what = "comments", old = {}, new = {} }, imports = { what = "imports", old = {}, new = {} } }, {}
      local out, last = { all = true }, nil
      for _, side in ipairs({ "old", "new" }) do
        local read_ = file.reading[side]
        for line = change[side], change[side] + change[side .. "_n"] - 1 do
          local what = read_.idle[line] and "comments" or with_imports and read_.imports[line] and "imports"
          if what then
            by_what[what][side][line], last = true, by_what[what]
          elseif read_.has_code[line] or file[side .. "_lines"][line]:find("%S") then
            out.all = false
          else
            table.insert(empty, { side, line })
          end
        end
      end
      for _, place in ipairs(out.all and last and empty or {}) do
        last[place[1]][place[2]] = true
      end
      for _, what in ipairs({ "comments", "imports" }) do
        table.insert(out, (next(by_what[what].old) or next(by_what[what].new)) and by_what[what] or nil)
      end
      change[cache] = out
    end
  end
  return change[cache] or nil
end

---What of a change is hidden, see parts_of
function M.lines(file, change, with_imports)
  local parts = parts_of(file, change, with_imports)
  return parts and #parts > 0 and parts or nil
end

---Whether something in a change is more than a comment, an import or an empty line
function M.has_code(file, change)
  return not (parts_of(file, change, true) or {}).all
end

return M
