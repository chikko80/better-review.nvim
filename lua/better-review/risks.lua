-- What a reviewer should not miss: tests that are gone, and new code that can crash or turns a warning off.
-- Better none than a wrong one: moved and changed lines do not count, and where it is not clear nothing is said.
local diff = require("better-review.diff")
local only_comments = require("better-review.only_comments")
local syntax = require("better-review.syntax")
local tests = require("better-review.tests")
local M = {}

---In the order of the lines above the review
---@type { [1]: string, [2]: string, [3]: string? }[] kind, how one is called, how more are called
M.kinds = {
  { "removed", "test removed", "tests removed" },
  { "off", "test turned off", "tests turned off" },
  { "check", "check removed from tests", "checks removed from tests" },
  { "crash", "new unwrap() / expect() / panic!" },
  { "unsafe", "new unsafe" },
  { "ignore", 'new "ignore this warning"' },
}

---@class review.Test
---@field name string
---@field first integer line of its first attribute
---@field last integer
---@field off integer? line that turns it off
---@field named integer line of its name

local function text_of(node, source)
  return (vim.treesitter.get_node_text(node, source):gsub("%s", ""))
end

---All tests, and the lines that are only for tests
---@return review.Test[]
---@return { [1]: integer, [2]: integer }[]
local function rust_tests(root, source)
  local found, ranges, by_node, is_test_file = {}, {}, {}, false
  for _, node in vim.treesitter.query.parse("rust", "(attribute_item) @a"):iter_captures(root, source) do
    local text, target = text_of(node, source), node:next_named_sibling()
    while target and (target:type() == "attribute_item" or target:type():find("comment")) do
      target = target:next_named_sibling()
    end
    if target then
      local line, last = node:start() + 1, target:end_() + 1
      local test = by_node[target:id()] or { first = line, last = last }
      by_node[target:id()] = test
      local name = (text:match("^#%[([%w_:]+)") or ""):match("[%w_]*$")
      if name == "test" or name == "rstest" or name:find("^test_") or name:find("_test$") then
        local field = target:field("name")[1]
        if target:type() == "function_item" and field and not test.name then
          test.name, test.named = text_of(field, source), field:start() + 1
          is_test_file = is_test_file or target:parent():equal(root) -- `#[cfg(test)] mod` is in another file then
          table.insert(found, test)
        end
      elseif name == "ignore" then
        test.off = line
      elseif text:find("^#%[cfg%(%a*%(?test[,)]") then
        table.insert(ranges, { line, last })
      end
    end
  end
  for _, test in ipairs(found) do
    table.insert(ranges, { test.first, test.last })
  end
  return found, is_test_file and { { 1, math.huge } } or ranges
end

local function python_tests(root, source, path)
  local found = {}
  if tests.is_file(path) then -- else it is a function with such a name
    for _, node in vim.treesitter.query.parse("python", "(function_definition) @f"):iter_captures(root, source) do
      local name = text_of(node:field("name")[1], source)
      if name:find("^test") then
        local outer = node:parent():type() == "decorated_definition" and node:parent() or node
        local test = { name = name, named = node:start() + 1, first = outer:start() + 1, last = node:end_() + 1 }
        for child in outer:iter_children() do
          local text = child:type() == "decorator" and text_of(child, source) or ""
          if text:find("[.@]skip%f[^%w_]") or text:find("[.@]xfail%f[^%w_]") then
            test.off = child:start() + 1
          end
        end
        table.insert(found, test)
      end
    end
  end
  return found, {}
end

---Per file type. All patterns are for one line, in which strings and comments are blank; those of `comments` are for the comments.
---`skip`: a line with this is fine. `fewer`: in a test with this in a new line, fewer checks may check the same.
---`words`: without one of them in the changed lines there is nothing to find, so the file is not read.
M.languages = {
  rust = {
    words = { "test", "ignore", "assert", "unwrap", "expect", "panic", "todo", "unimplemented", "unsafe", "allow" },
    tests = rust_tests,
    checks = { "[%w_]*assert[%w_]*!?%s*[%(%[{]", "%f[%w_]panic!" },
    fewer = { "%f[%w]for%f[^%w]", "%.all%(", "%s%[", "vec!%[", "#%[case" },
    skip = { "%.lock%(%)%.%w+%(", "%.read%(%)%.%w+%(", "%.write%(%)%.%w+%(", "assert!%(true%)" }, -- a poisoned lock has crashed already
    new = {
      crash = { "%.unwrap%(%)", "%.expect%(", "%f[%w_]panic!", "%f[%w_]todo!", "%f[%w_]unimplemented!" },
      unsafe = { "%f[%w_]unsafe%f[^%w_]" },
      ignore = { "#!?%[%s*allow%(", "#!?%[%s*expect%(" },
    },
    comments = {},
  },
  python = {
    words = { "test", "skip", "xfail", "assert", "raises", "noqa", "ignore", "pylint" },
    tests = python_tests,
    checks = { "%f[%w_]assert%f[^%w_]", "assert[%w_]+%(", "%.raises%(" },
    fewer = { "%f[%w]for%f[^%w]", "%f[%w]all%(", "[%[{]%s*$", "parametrize" },
    skip = {},
    new = {},
    comments = { ignore = { "#%s*noqa", "#%s*type:%s*ignore", "#%s*pylint:%s*disable", "#%s*pyright:%s*ignore", "#%s*ruff:%s*noqa" } },
  },
}

---@return string[] code the lines without strings and comments
---@return string[] comments the lines without anything else; none if the language has nothing to find there
local function split(root, source, lang, with_comments)
  local code, comments, pos = {}, {}, 1
  local function add(text, is_code, is_comment)
    local blank = (with_comments or not is_code) and text:gsub("[^\n]", " ")
    table.insert(code, is_code and text or blank)
    table.insert(comments, with_comments and (is_comment and text or blank) or nil)
  end
  local query = only_comments.query_of(lang)
  for id, node in query:iter_captures(root, source) do
    local _, _, from, _, _, to = node:range(true)
    if from + 1 >= pos then -- else it is a part of the one before
      add(source:sub(pos, from), true)
      add(source:sub(from + 1, to), false, query.captures[id] == "comment")
      pos = to + 1
    end
  end
  add(source:sub(pos), true)
  return vim.split(table.concat(code), "\n", { plain = true }), vim.split(table.concat(comments), "\n", { plain = true })
end

---@param text string
---@param patterns string[]
---@return { what: string, at: integer }[]
local function matches(text, patterns)
  local out = {}
  for _, pattern in ipairs(patterns) do
    for at, what in text:gmatch("()(" .. pattern .. ")") do
      table.insert(out, { what = what, at = at })
    end
  end
  return out
end

---What a line says, to find it again somewhere else; with the start of the call if it is only the end of one
local function key_of(lines, line)
  local key = ""
  repeat
    key = lines[line]:gsub("%s", "") .. key
    line = line - 1
  until not key:find("^[.)}]") or not lines[line]
  return (key:gsub("[;,]$", ""))
end

---Also helpers of tests, what only runs on the computer of a developer, and what a program wrote
local function is_never_shipped(path)
  return tests.is_file(path) or vim.fs.basename(path) == "build.rs" or vim.iter({ "tests?", "mocks?", "examples?", "bench", "benches", "fixtures?", "generated" }):any(function(word)
    return path:lower():find("%f[%a]" .. word .. "%f[%A]") ~= nil
  end)
end

---One half of a file
local function read(file, side, language)
  local path, lines = side == "old" and file.old_path or file.path, file[side .. "_lines"]
  local half = { file = file, side = side, language = language, lines = lines, code = {}, comments = {}, tests = {}, ranges = {}, changed = {} }
  local parser, source
  if #lines > 0 then
    parser, source = syntax.parser_for(path, lines)
  end
  if parser then
    local root = parser:parse()[1]:root()
    half.code, half.comments = split(root, source, parser:lang(), next(language.comments) ~= nil)
    half.tests, half.ranges = language.tests(root, source, path)
    if is_never_shipped(path) then
      half.ranges = { { 1, #lines } }
    end
  end
  for _, change in ipairs(file.changes) do
    for line = change[side], change[side] + change[side .. "_n"] - 1 do
      half.changed[line] = true
    end
  end
  return half
end

local function language_of(file)
  local language = not file.binary and not diff.is_generated(file) and M.languages[vim.filetype.match({ filename = file.path }) or ""]
  if not language then
    return
  end
  for _, change in ipairs(file.changes) do
    for _, side in ipairs({ "old", "new" }) do
      for line = change[side], change[side] + change[side .. "_n"] - 1 do
        for _, word in ipairs(language.words) do
          if file[side .. "_lines"][line]:find(word, 1, true) then
            return language
          end
        end
      end
    end
  end
end

---Takes one away of what is in both lists
---@param same fun(a: table, b: table): boolean
local function cancel(new, old, same)
  for i = #new, 1, -1 do
    for k, other in ipairs(old) do
      if same(new[i], other) then
        table.remove(new, i)
        table.remove(old, k)
        break
      end
    end
  end
end

local function same_key(a, b)
  return a.key == b.key
end

---New code of one kind that was not there before, in no file; not in tests
local function find_new(halves, kind, add)
  local function collect(half)
    local out = {}
    for line in pairs(half.changed) do
      local in_test = vim.iter(half.ranges):any(function(range)
        return range[1] <= line and line <= range[2]
      end)
      for _, where in ipairs(in_test and {} or { { half.code, half.language.new }, { half.comments, half.language.comments } }) do
        for _, found in ipairs(matches(where[1][line] or "", where[2][kind] or {})) do
          local key = key_of(half.lines, line)
          local ending = half.lines[line]:sub(found.at):gsub("[;,]?%s*$", "")
          table.insert(out, #matches(key, half.language.skip) == 0 and { line = line, what = found.what, key = key, ending = ending } or nil)
        end
      end
    end
    table.sort(out, function(a, b)
      return a.line < b.line
    end)
    return out
  end
  local gone, came = {}, {}
  for _, pair in ipairs(halves) do
    local old, new = collect(pair.old), collect(pair.new)
    cancel(new, old, same_key)
    table.insert(came, { pair = pair, new = new, old = old })
    vim.list_extend(gone, old)
  end
  for _, one in ipairs(came) do
    cancel(one.new, gone, function(a, b) -- moved here from another file; also with other names before `.expect("the message")`
      return a.key == b.key or #a.ending > 20 and a.ending == b.ending
    end)
    cancel(one.new, one.old, function() -- the line was changed, but had it before
      return true
    end)
    for _, item in ipairs(one.new) do
      add(kind, one.pair.new, item.line, "new " .. item.what:gsub("^%.", ""):gsub("^#!?%[%s*", ""):gsub("%($", "()"))
    end
  end
end

---How much of the first set is in the second one, 0 to 1
local function share(a, b)
  local both = 0
  for key in pairs(a) do
    both = both + (b[key] and 1 or 0)
  end
  return both / math.max(1, vim.tbl_count(a))
end

---Whether the second test is the first one with another name, or has it in it
local function is_like(a, b)
  local function words(test)
    local out = {}
    for word in test.name:gmatch("[^_]+") do
      out[word] = true
    end
    return out
  end
  local function body(test)
    local out = {}
    for line = test.named + 1, test.last do
      local key = test.half.lines[line]:gsub("%s", "")
      out[key] = #key > 3 or nil
    end
    return out
  end
  local name = words(a)
  return vim.tbl_count(name) >= 4 and share(name, words(b)) >= 0.6 or share(body(a), body(b)) >= 0.5
end

local function first_changed(test)
  if test.half.changed[test.named] then
    return test.named
  end
  for line = test.first, test.last do
    if test.half.changed[line] then
      return line
    end
  end
end

local function may_need_fewer(test)
  for line = test.first, test.last do
    if test.half.changed[line] and #matches(test.half.code[line], test.half.language.fewer) > 0 then
      return true
    end
  end
end

local function checks(test)
  local out = {}
  for line = test.first, test.last do
    for _ in ipairs(matches(test.half.code[line] or "", test.half.language.checks)) do
      local key = key_of(test.half.lines, line)
      table.insert(out, #matches(key, test.half.language.skip) == 0 and { line = line, key = key } or nil)
    end
  end
  return out
end

local function find_tests(halves, add)
  local old, new = {}, {}
  for _, pair in ipairs(halves) do
    for side, list in pairs({ old = old, new = new }) do
      for _, test in ipairs(pair[side].tests) do
        test.half = pair[side]
        table.insert(list, test)
      end
    end
  end
  local pairs_ = {}
  local function match(same)
    for i = #old, 1, -1 do
      for k, test in ipairs(new) do
        if same(old[i], test) then
          table.insert(pairs_, { table.remove(old, i), table.remove(new, k) })
          break
        end
      end
    end
  end
  match(function(a, b)
    return a.name == b.name and a.half.file == b.half.file
  end)
  match(function(a, b)
    return a.name == b.name
  end)
  for _, test in ipairs(old) do
    local is_there = vim.iter(new):any(function(other)
      return is_like(test, other)
    end)
    local line = not is_there and first_changed(test)
    if line then
      add("removed", test.half, line, "test removed")
    end
  end
  for _, pair in ipairs(pairs_) do
    local before, after = pair[1], pair[2]
    if after.off and not before.off then
      add("off", after.half, after.off, "test turned off")
    end
    if first_changed(before) and not may_need_fewer(after) then
      local was, is = checks(before), checks(after)
      local count = #was - #is
      cancel(was, is, same_key)
      for _, check in ipairs(was) do
        if count > 0 and before.half.changed[check.line] then
          add("check", before.half, check.line, "check removed")
          count = count - 1
        end
      end
    end
  end
end

---@param files table[] all that are shown
---@return { kind: string, file: table, side: "old"|"new", line: integer, text: string }[] in the order of the review
function M.find(files)
  local halves, out = {}, {}
  for _, file in ipairs(files) do
    local language = language_of(file)
    if language then
      table.insert(halves, { old = read(file, "old", language), new = read(file, "new", language) })
    end
  end
  local function add(kind, half, line, text)
    table.insert(out, { kind = kind, file = half.file, side = half.side, line = line, text = text })
  end
  find_tests(halves, add)
  for _, kind in ipairs({ "crash", "unsafe", "ignore" }) do
    find_new(halves, kind, add)
  end
  local place = {}
  for i, file in ipairs(files) do
    place[file] = i
  end
  table.sort(out, function(a, b)
    if a.file ~= b.file then
      return place[a.file] < place[b.file]
    end
    return a.line < b.line -- shortcut: the numbers of two halves, good enough to find the first one
  end)
  return out
end

---The lines above the review: how many there are of each kind
---@param list table[] see find
---@return table[] rows, like those of description.lua; `risk`: the first one of the kind
function M.rows(list)
  local rows = {}
  for _, kind in ipairs(M.kinds) do
    local all = vim.tbl_filter(function(risk)
      return risk.kind == kind[1]
    end, list)
    if #all > 0 then
      local text = ("  ! %d %s"):format(#all, #all > 1 and kind[3] or kind[2])
      table.insert(rows, { kind = "about", text = text, marks = { { from = 0, to = #text, group = "ReviewYellow" } }, risk = all[1] })
    end
  end
  return rows
end

return M
