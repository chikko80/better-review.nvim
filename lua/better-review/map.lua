-- The code map: the changed functions as a tree, in the order the program calls them. It starts at `main` and only
-- shows the ways that lead to a change. Pure functions, except for M.fetch.
local M = {}

local TYPES, DELETED, OTHER, TESTS = "Types and constants", "Deleted functions", "Other changes", "Tests"

---@param fn table
local function is_main(fn)
  return fn.name == "main" and not fn.owner and not fn.test and not fn.path:find("/examples/") and not fn.path:find("/benches/") and not vim.endswith(fn.path, "build.rs")
    and not ("/" .. fn.path):find("/%.") -- like .scratch
end

---Which functions a file's changes are in. Sets `change` on them.
---@param changes table[] of the file, that are shown
---@param inside table[] the functions of the file
---@param others table[] its types and constants
---@param covered table<integer, true> lines of the old code that are in deleted functions
---@return table[] changes that are in none of them
local function assign(file, changes, inside, others, covered)
  local outside, old_text = {}, nil
  local function in_function(line)
    return vim.iter(inside):any(function(fn) return fn.first <= line and line <= fn.last end)
  end
  for _, change in ipairs(changes) do
    local last, rest, old = change.new + math.max(change.new_n, 1) - 1, true, {}
    for line = change.old, change.old + change.old_n - 1 do
      table.insert(old, not covered[line] and file.old_lines[line] or nil)
    end
    if #old < change.old_n then -- the empty lines between deleted functions are no change of something else
      old = vim.tbl_filter(function(text) return text:find("%S") ~= nil end, old)
    end
    for _, fn in ipairs(vim.list_extend(vim.list_slice(inside), others)) do
      local from, to = math.max(fn.first, change.new), math.min(fn.last, last)
      local count = math.max(0, to - from + 1)
      for line = from, fn.kind == "trait" and to or 0 do -- its functions are in the map themselves
        count = count - (in_function(line) and 1 or 0)
      end
      -- Removed lines are before `new`: right before a function they are not in it
      if count > 0 and (change.new_n > 0 or change.new > fn.first) then
        fn.change = fn.change or { added = 0, removed = 0, line = from, keys = {}, parts = {} }
        fn.change.added = fn.change.added + (change.new_n > 0 and count or 0)
        fn.change.removed = fn.change.removed + (rest and #old or 0)
        table.insert(fn.change.keys, change.key)
        table.insert(fn.change.parts, change.new_n > 0 and ("%d-%d"):format(from - fn.first, to - fn.first) or "")
        if rest then
          vim.list_extend(fn.change.parts, old)
        end
        rest = false
      end
    end
    if rest and (change.new_n > 0 or #old > 0) then
      table.insert(outside, change)
    end
  end
  for _, fn in ipairs(vim.list_extend(vim.list_slice(inside), others)) do
    if fn.change then
      old_text = old_text or table.concat(file.old_lines, "\n")
      fn.change.new = fn.change.added >= fn.last - fn.first + 1 and fn.change.removed == 0 or not old_text:find((fn.kind or "fn") .. "%s+" .. fn.name .. "%f[^%w_]")
    end
  end
  return outside
end

---The functions that a file does not have anymore. Sets `change` on them; their lines are those of the old code.
---@param changes table[] of the file, that are shown
---@param inside table[] the functions the file has now
---@return table[] functions
---@return table<integer, true> covered the removed lines that are in them
local function find_deleted(file, changes, inside)
  local path, removed, names = file.old_path or file.path, {}, false
  for _, change in ipairs(changes) do
    for line = change.old, change.old + change.old_n - 1 do
      removed[line] = change
      names = names or file.old_lines[line]:find("%f[%w_]fn%s+[%w_]") ~= nil
    end
  end
  if not names or not vim.endswith(path, ".rs") then -- reading all of the file takes a moment
    return {}, {}
  end
  local calls = require("better-review.calls")
  file.old_functions = file.old_functions or (calls.functions(table.concat(file.old_lines, "\n")))
  local function id(fn) return (fn.owner or "") .. "::" .. fn.name end
  local fewer, found, covered = {}, {}, {} -- there may be more than one with the same name, like `from`
  for _, fn in ipairs(file.old_functions) do
    fewer[id(fn)] = (fewer[id(fn)] or 0) + 1
  end
  for _, fn in ipairs(inside) do
    fewer[id(fn)] = (fewer[id(fn)] or 0) - 1
  end
  for _, fn in ipairs(file.old_functions) do
    if removed[fn.named] and fewer[id(fn)] > 0 then
      fewer[id(fn)] = fewer[id(fn)] - 1
      fn.path, fn.file, fn.deleted, fn.test = path, file, true, fn.test or calls.is_test(path)
      fn.change = { added = 0, removed = 0, keys = {}, parts = {} }
      for line = fn.first, fn.last do
        local change = removed[line]
        if change then
          covered[line], fn.change.removed = true, fn.change.removed + 1
          if fn.change.keys[#fn.change.keys] ~= change.key then
            table.insert(fn.change.keys, change.key)
          end
        end
      end
      table.insert(found, fn)
    end
  end
  return found, covered
end

---What is reviewed in a line of the map: `keys` of its changes, and a `key` of its own, because a change can be in
---several lines, like that of a new file. It stays the same while the function and what changed in it do.
local function add_keys(item)
  local fn, text = item.fn, nil
  if fn and fn.change then
    item.keys = fn.change.keys
    text = vim.list_extend({ fn.owner or "", fn.deleted and "deleted" or "" }, fn.change.parts)
    vim.list_extend(text, vim.list_slice(fn.deleted and item.file.old_lines or item.file.new_lines, fn.first, fn.last))
  elseif item.outside then
    item.keys = vim.tbl_map(function(change) return change.key end, item.outside)
    text = item.keys
  end
  item.key = text and "fn " .. vim.fn.sha256(table.concat(text, "\n")):sub(1, 16)
end

---The shortest ways from `starts` to everything, where changed functions count nothing: so a changed function is
---below the changed one that calls it.
---@param parent table<integer, integer|false> filled in; false for a start
local function walk(all, starts, parent)
  local cost, levels = {}, { [0] = {} }
  for _, i in ipairs(starts) do
    if parent[i] == nil then
      cost[i], parent[i] = 0, false
      table.insert(levels[0], i)
    end
  end
  local level = 0
  while levels[level] do
    local list, at = levels[level], 1
    while list[at] do
      local i = list[at]
      if cost[i] == level then
        for _, to in ipairs(all[i].to) do
          local next_cost = level + (all[to[1]].change and 0 or 1)
          if cost[to[1]] and next_cost < cost[to[1]] or parent[to[1]] == nil then
            cost[to[1]], parent[to[1]] = next_cost, i
            levels[next_cost] = levels[next_cost] or {}
            table.insert(levels[next_cost], to[1])
          end
        end
      end
      at = at + 1
    end
    level = level + 1
  end
end

---The program a `main` is of
local function program(path)
  return path:match("/bin/([^/]+)%.rs$") or path:match("/bin/([^/]+)/") or path:match("([^/]+)/src/main%.rs$") or path
end

---@param all table[] see calls.link
---@param others table[] types and constants, see calls.functions
---@param files table[] of the review
---@param changes_of fun(file: table): table[] those that are shown
---@return table[] items, with `keys` and `key` if something changed there (see add_keys): `title` with `count`, or `fn` (also a type) with `guide` (the lines of the tree) and `way` (the unchanged functions up to it, if it is one) with `id`, or `file` with `outside`; `section` is the title they are below
function M.build(all, others, files, changes_of)
  local by_path = {}
  for i, fn in ipairs(all) do
    fn.i, fn.change = i, nil
    by_path[fn.path] = by_path[fn.path] or {}
    table.insert(by_path[fn.path], fn)
  end
  local others_by_path = {}
  for _, other in ipairs(others) do
    other.change = nil
    others_by_path[other.path] = others_by_path[other.path] or {}
    table.insert(others_by_path[other.path], other)
  end
  local rest, changed_others, deleted = {}, { [true] = {}, [false] = {} }, {} -- by whether they are of tests
  for _, file in ipairs(files) do
    local changes = require("better-review.diff").name(file, changes_of(file))
    local inside = by_path[file.path] or {}
    local gone, covered = find_deleted(file, changes, inside)
    local outside = assign(file, changes, inside, others_by_path[file.path] or {}, covered)
    for _, fn in ipairs(gone) do
      table.insert(fn.test and changed_others[true] or deleted, fn)
    end
    if #outside > 0 or #changes == 0 then
      table.insert(rest, { file = file, changes = outside })
    end
    for _, fn in ipairs(by_path[file.path] or {}) do
      fn.file = file
    end
    for _, other in ipairs(others_by_path[file.path] or {}) do
      other.file = file
      if other.change then
        table.insert(changed_others[other.test or false], other)
      end
    end
  end

  for _, fn in ipairs(deleted) do
    local now = vim.iter(all):find(function(other)
      return other.change and other.change.new and other.name == fn.name and other.owner == fn.owner and other.path ~= fn.file.path
    end)
    fn.now_in = now and now.path
  end

  local parent, mains = {}, {}
  for i, fn in ipairs(all) do
    if is_main(fn) then
      table.insert(mains, i)
    end
  end
  -- The program that reaches the most changes comes first, of several the biggest: the others only get what is left
  local reach = {}
  for _, i in ipairs(mains) do
    local reached, changed = {}, 0
    walk(all, { i }, reached)
    for at in pairs(reached) do
      changed = changed + (all[at].change and 1 or 0)
    end
    reach[i] = { changed, vim.tbl_count(reached) }
  end
  table.sort(mains, function(a, b)
    local x, y = reach[a], reach[b]
    return x[1] > y[1] or x[1] == y[1] and (x[2] > y[2] or x[2] == y[2] and a < b)
  end)
  for _, i in ipairs(mains) do
    walk(all, { i }, parent)
  end
  local from_main = vim.deepcopy(parent)

  local callers = {}
  for i, fn in ipairs(all) do
    for _, to in ipairs(fn.to) do
      callers[to[1]] = callers[to[1]] or {}
      table.insert(callers[to[1]], i)
    end
  end
  -- What main does not reach starts where the callers end; in tests at the changed functions that no other of them calls
  local function start_rest(tests)
    local left = vim.tbl_filter(function(fn)
      return fn.change and parent[fn.i] == nil and (fn.test or false) == tests
    end, all)
    if not tests then
      local queue, seen, tops = vim.tbl_map(function(fn) return fn.i end, left), {}, {}
      for _, i in ipairs(queue) do -- grows on the way
        local count = #queue
        for _, up in ipairs(seen[i] and {} or callers[i] or {}) do
          if not all[up].test then
            table.insert(queue, up)
          end
        end
        if not seen[i] and #queue == count then
          table.insert(tops, i)
        end
        seen[i] = true
      end
      walk(all, tops, parent)
    end
    for _, only_top in ipairs({ true, false }) do -- false: those that call each other in a circle
      for _, fn in ipairs(left) do
        local called = vim.iter(callers[fn.i] or {}):any(function(i)
          return all[i].change and parent[i] == nil and (all[i].test or false) == tests
        end)
        if parent[fn.i] == nil and not (only_top and called) then
          walk(all, { fn.i }, parent)
        end
      end
    end
  end
  start_rest(false)
  local before_tests = vim.deepcopy(parent)
  start_rest(true)

  local needed, children = {}, {}
  for _, fn in ipairs(all) do
    local i = fn.change and fn.i
    while i and not needed[i] do
      needed[i] = true
      local up = parent[i]
      if up then
        children[up] = children[up] or {}
        table.insert(children[up], i)
      end
      i = up
    end
  end

  local items = {}
  ---@param guide string the lines of the tree before it
  ---@param below_guide string those before what it calls
  local function add(i, guide, below_guide, section, way)
    local fn, below = all[i], children[i] or {}
    local line_of = {}
    for _, to in ipairs(fn.to) do
      line_of[to[1]] = line_of[to[1]] or to[2]
    end
    table.sort(below, function(a, b)
      if line_of[a] ~= line_of[b] then
        return line_of[a] < line_of[b]
      end
      return a < b
    end)
    if not fn.change and not is_main(fn) then
      way = vim.list_extend(way or {}, { fn })
      if #below == 1 and not all[below[1]].change then -- nothing happens here: one line for the whole way
        return add(below[1], guide, below_guide, section, way)
      end
    end
    table.insert(items, { guide = guide, below_guide = below_guide, way = way, id = way and fn.path .. ":" .. fn.first, fn = fn, file = fn.file, section = section, program = is_main(fn) and program(fn.path) or nil,
      more_callers = fn.change and #vim.tbl_filter(function(caller)
        return caller ~= parent[i] and (fn.test or not all[caller].test)
      end, callers[i] or {}) or 0 })
    for n, child in ipairs(below) do
      local is_last = n == #below
      add(child, below_guide .. (is_last and "└ " or "├ "), below_guide .. (is_last and "  " or "│ "), section)
    end
  end
  local function size(i)
    local sum = all[i].change and 1 or 0
    for _, child in ipairs(children[i] or {}) do
      sum = sum + size(child)
    end
    return sum
  end
  local function section(title, wanted)
    local tops, count = {}, 0
    for i in ipairs(all) do
      if needed[i] and parent[i] == false and wanted(i) then
        local top = { i = i, size = size(i) }
        table.insert(tops, top)
        count = count + top.size
      end
    end
    table.sort(tops, function(a, b)
      return a.size > b.size or a.size == b.size and a.i < b.i
    end)
    local more = title == TESTS and changed_others[true] or {}
    if #tops + #more > 0 then
      table.insert(items, { title = title, count = count + #more })
    end
    for _, other in ipairs(more) do
      table.insert(items, { guide = "", fn = other, file = other.file, section = title })
    end
    for _, top in ipairs(tops) do
      add(top.i, "", "", title)
    end
  end
  local function flat(title, list)
    if #list > 0 then
      table.insert(items, { title = title, count = #list })
    end
    for _, other in ipairs(list) do
      table.insert(items, { guide = "", fn = other, file = other.file, section = title })
    end
  end
  flat(TYPES, changed_others[false])
  section("What calls what, from main", function(i) return from_main[i] ~= nil end)
  section("No way from main found", function(i) return from_main[i] == nil and before_tests[i] ~= nil end)
  flat(DELETED, deleted)
  if #rest > 0 then
    table.insert(items, { title = OTHER, count = #rest })
    for _, entry in ipairs(rest) do
      table.insert(items, { file = entry.file, outside = entry.changes, section = OTHER })
    end
  end
  section(TESTS, function(i) return before_tests[i] == nil end)
  vim.iter(items):each(add_keys)
  return items
end

---Whether all changes in a function, or outside of them in a file, are reviewed
local function is_reviewed(item)
  local marked = item.file.marked or {}
  return item.file.reviewed and not item.file.partly or #item.keys > 0 and (marked[item.key] or vim.iter(item.keys):all(function(key)
    return marked[key] ~= nil
  end)) or false
end

---Marks one line of the map as reviewed, or takes the mark away. A change that is in other lines too is reviewed with the last of them.
---@param items table[] all of them
---@param item table with `keys`
---@return table<string, true> keys of the changes that are reviewed now, or not anymore
---@return table<string, boolean> more keys of lines of the map, see add_keys
---@return boolean on
function M.tick(items, item)
  local on, marked, keys, more = not is_reviewed(item), item.file.marked or {}, {}, {}
  local others = vim.tbl_filter(function(other)
    return other ~= item and other.keys ~= nil and other.file == item.file
  end, items)
  for _, key in ipairs(item.keys) do
    local open = on and vim.iter(others):any(function(other)
      return vim.tbl_contains(other.keys, key) and not marked[other.key]
    end)
    if open and not marked[key] then
      more[item.key] = true
    else
      keys[key] = true
    end
  end
  if not on then
    more[item.key] = false
    for _, other in ipairs(others) do -- they stay as they are
      if marked[other.key] or is_reviewed(other) and vim.iter(other.keys):any(function(key) return keys[key] end) then
        more[other.key] = true
      end
    end
  end
  return keys, more, on
end

---What a function is called in Rust: `Books::new`, and `books::load` if it is in no type
local function qualified(fn)
  local folder, name = fn.path:match("([^/]*)/?([^/]+)%.rs$")
  local module = name == "mod" and folder or name
  local of = fn.owner or not fn.kind and module ~= "main" and module ~= "lib" and not fn.path:find("/bin/") and module
  return of and of .. "::" or "", fn.name
end

local function full_name(fn)
  return table.concat({ qualified(fn) })
end

---The start of the way, and as many of its last steps as there is room for
---@return string
---@return boolean cut whether steps are missing
local function way_text(way, room)
  local names = vim.tbl_map(full_name, way)
  local text = table.concat(names, " › ")
  for from = 3, #names do
    if vim.api.nvim_strwidth(text) <= room then
      return text, from > 3
    end
    text = names[1] .. " › … › " .. table.concat(names, " › ", from)
  end
  if #names < 2 or vim.api.nvim_strwidth(text) <= room then
    return text, #names > 2
  end
  return "… › " .. names[#names], true
end

---@param closed table<string, boolean> titles
---@param opened table<string, boolean> ways (their `id`) of which each step has a line
---@param room integer how wide it can be
---@param add fun(item: table?, parts: { [1]: string, [2]: string? }[]) gets each line, as texts with their colors
function M.draw(items, closed, opened, room, add)
  add(nil, { { " " }, { "+", "ReviewGreen" }, { " new  ", "ReviewMuted" }, { "~", "ReviewYellow" }, { " changed  ", "ReviewMuted" }, { "-", "ReviewRed" }, { " deleted  ", "ReviewMuted" },
    { "✓", "ReviewGreen" }, { " reviewed  a › b: a calls b, not changed", "ReviewMuted" } })
  local keys = require("better-review.keys")
  add(nil, { { (" …  more steps: %s opens them, %s opens or closes all  %s: reviewed"):format(keys.show("open"), keys.show("fold"), keys.show("reviewed_change")), "ReviewMuted" } })
  for _, item in ipairs(items) do
    if item.title then
      add(nil, { { "" } })
      add(item, { { " " }, { closed[item.title] and "▶" or "▼", "ReviewPath" }, { (" %s (%d)"):format(item.title, item.count), "ReviewPath" } })
    elseif closed[item.section] then -- not shown
    elseif item.way and #item.way > 1 and opened[item.id] then
      for i, step in ipairs(item.way) do
        add({ fn = step, file = step.file, id = item.id }, { { " " .. (i == 1 and item.guide or item.below_guide), "ReviewBorder" }, { (i == 1 and "" or "› ") .. full_name(step), "ReviewMuted" } })
      end
    elseif item.fn then
      local fn, change = item.fn, item.fn.change
      local parts = { { " " .. item.guide, "ReviewBorder" } }
      if item.way then
        local text, cut = way_text(item.way, room - 1 - vim.api.nvim_strwidth(item.guide))
        item.cut = cut
        table.insert(parts, { text, "ReviewMuted" })
      else
        local done = change and is_reviewed(item)
        local of, name = qualified(fn)
        if change then
          table.insert(parts, done and { "✓ ", "ReviewGreen" } or fn.deleted and { "- ", "ReviewRed" } or change.new and { "+ ", "ReviewGreen" } or { "~ ", "ReviewYellow" })
        end
        table.insert(parts, { (fn.kind and fn.kind .. " " or "") .. of, (done or not change) and "ReviewMuted" or "ReviewBlue" })
        table.insert(parts, { name, (done or not change) and "ReviewMuted" or "ReviewHeader" })
      end
      if item.program then
        table.insert(parts, { " of " .. item.program, "ReviewPath" })
      end
      if change and change.added > 0 then
        table.insert(parts, { " +" .. change.added, "ReviewGreen" })
      end
      if change and change.removed > 0 then
        table.insert(parts, { " -" .. change.removed, "ReviewRed" })
      end
      if (item.more_callers or 0) > 0 then
        table.insert(parts, { (" (+%d caller%s)"):format(item.more_callers, item.more_callers == 1 and "" or "s"), "ReviewMuted" })
      end
      if fn.now_in then
        table.insert(parts, { " now in " .. fn.now_in, "ReviewMuted" })
      end
      add(item, parts)
    else
      local done = is_reviewed(item)
      local folder, name = item.file.path:match("^(.*/)([^/]+)$")
      add(item, {
        { " " }, done and { "✓ ", "ReviewGreen" } or item.file.status == "A" and { "+ ", "ReviewGreen" } or item.file.status == "D" and { "- ", "ReviewRed" } or { "~ ", "ReviewYellow" },
        { name or item.file.path, done and "ReviewMuted" or nil }, { "  " .. (folder or ""), "ReviewMuted" },
      })
    end
  end
end

local function rust_parser()
  return vim.api.nvim_get_runtime_file("parser/rust.so", false)[1]
end

---Why there can be no map of these files
---@param files table[]
---@return string? nil if there can
function M.problem(files)
  if not vim.iter(files):any(function(file) return vim.endswith(file.path, ".rs") end) then
    return "The code map only knows Rust, and no Rust file has changed here"
  elseif not rust_parser() then
    return "The code map needs the treesitter parser for Rust, which is not installed"
  end
end

---Reads all Rust files of a commit, in an nvim of its own: seconds of work that would block this one.
---@param cb fun(err: string?, found: { functions: table[], others: table[] }?)
function M.fetch(repo, sha, cb)
  local lua = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
  require("better-review.run")({
    vim.v.progpath, "--clean", "--headless", "-l", vim.fs.joinpath(lua, "better-review", "calls_main.lua"), rust_parser(), repo, sha,
  }, { env = require("better-review.git").objects_env() }, function(err, out)
    if err then
      return cb(err)
    end
    local ok, all = pcall(vim.json.decode, out, { luanil = { object = true } })
    cb(not ok and "The code map: " .. tostring(all) or nil, ok and all or nil)
  end)
end

return M
