-- Pure functions: git's diff output -> files, paired lines, changed words.
local M = {}

---Lines of a text; a final newline does not start another line.
function M.lines(text)
  if text == "" then
    return {}
  end
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then
    lines[#lines] = nil
  end
  return lines
end

---Header records of `git diff --raw -z`, and where the patch starts.
local function parse_raw(out)
  local files, pos = {}, 1
  local function field()
    local stop = assert(out:find("\0", pos, true), "unexpected git diff output")
    local value = out:sub(pos, stop - 1)
    pos = stop + 1
    return value
  end
  while out:sub(pos, pos) == ":" do
    local old_sha, new_sha, status = field():match("^:%d+ %d+ (%x+) (%x+) (%a)")
    local old_path = field()
    local path = (status == "R" or status == "C") and field() or old_path
    files[#files + 1] = {
      path = path,
      old_path = old_path,
      status = status,
      old_sha = old_sha,
      new_sha = new_sha,
      added = 0,
      removed = 0,
      hunks = {},
      changes = {}, -- { old, old_n, new, new_n }: `old`/`new` are the first line of the block on each side
    }
  end
  return files, pos
end

---@param out string output of `git diff --raw -z --patch --full-index`
function M.parse(out)
  local files, pos = parse_raw(out)
  local index, sections, file, hunk, change = 0, 0, nil, nil, nil
  local old, new, old_end, new_end = 0, 0, 0, 0
  for line in vim.gsplit(out:sub(pos), "\n", { plain = true }) do
    local sign = line:sub(1, 1)
    if hunk and (old < old_end or new < new_end) and sign ~= "\\" then
      if sign == "-" or sign == "+" then
        if not change then
          change = { old = old, old_n = 0, new = new, new_n = 0 }
          table.insert(file.changes, change)
        end
        if sign == "-" then
          change.old_n, old, file.removed = change.old_n + 1, old + 1, file.removed + 1
        else
          change.new_n, new, file.added = change.new_n + 1, new + 1, file.added + 1
        end
      else
        change, old, new = nil, old + 1, new + 1
      end
    elseif line:find("^%z?diff %-%-git ") then
      -- A changed file type (file -> symlink) is one record but two sections: delete, then create
      if not (file and file.status == "T" and sections == 1) then
        index, sections = index + 1, 0
        file = files[index]
      end
      sections, hunk, change = sections + 1, nil, nil
    elseif sign == "@" and file then
      local o, on, n, nn, title = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@ ?(.*)$")
      on, nn = on == "" and 1 or tonumber(on), nn == "" and 1 or tonumber(nn)
      -- For an empty side git names the line before; make it the next line, like everywhere else
      old, new = tonumber(o) + (on == 0 and 1 or 0), tonumber(n) + (nn == 0 and 1 or 0)
      old_end, new_end, change = old + on, new + nn, nil
      hunk = { old = old, old_n = on, new = new, new_n = nn, title = title }
      table.insert(file.hunks, hunk)
    elseif line:find("^Binary files ") then
      file.binary = true
    end
  end
  return files
end

local CONTEXT = 3 -- unchanged lines around a change, like git

---The same file with only the changes that are more than spaces and tabs, like `git diff -w`. Only for showing it:
---GitLab knows the lines of the real one.
---@return { hunks: table[], changes: table[], added: integer, removed: integer }
function M.without_space(file)
  if file.binary or file.status == "T" then
    return file
  elseif file.no_space then
    return file.no_space
  end
  local function text(lines)
    return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
  end
  local out = { hunks = {}, changes = {}, added = 0, removed = 0 }
  local found = vim.text.diff(text(file.old_lines), text(file.new_lines), { result_type = "indices", ignore_whitespace = true, indent_heuristic = true })
  local hunk
  for _, h in ipairs(found) do
    -- For an empty side it names the line before, like git
    local change = { old = h[2] == 0 and h[1] + 1 or h[1], old_n = h[2], new = h[4] == 0 and h[3] + 1 or h[3], new_n = h[4] }
    table.insert(out.changes, change)
    out.removed, out.added = out.removed + change.old_n, out.added + change.new_n
    if not hunk or change.new - CONTEXT > hunk.new + hunk.new_n then
      local before = math.min(CONTEXT, change.old - 1)
      hunk = { old = change.old - before, new = change.new - before, title = "" }
      for i = hunk.old - 1, 1, -1 do -- git's rule for the title
        if file.old_lines[i]:find("^[%a_$]") then
          hunk.title = file.old_lines[i]:sub(1, 80)
          break
        end
      end
      table.insert(out.hunks, hunk)
    end
    local after = math.min(CONTEXT, #file.new_lines - change.new - change.new_n + 1)
    hunk.old_n = change.old + change.old_n + after - hunk.old
    hunk.new_n = change.new + change.new_n + after - hunk.new
  end
  file.no_space = out
  return out
end

---The files that change the same as before, with the same lines around it. Where in the file does not matter.
---@param before table[]
---@param after table[]
---@return table[] files of `after`
function M.same(before, after)
  local function change(file)
    local out = { file.old_path, file.status, file.binary and file.old_sha .. ":" .. file.new_sha or "" }
    for _, hunk in ipairs(file.hunks) do
      for _, side in ipairs({ "old", "new" }) do
        table.insert(out, hunk[side .. "_n"])
        vim.list_extend(out, file[side .. "_lines"], hunk[side], hunk[side] + hunk[side .. "_n"] - 1)
      end
    end
    return out
  end
  local changes = {}
  for _, file in ipairs(before) do
    changes[file.path] = change(file)
  end
  return vim.tbl_filter(function(file)
    return vim.deep_equal(changes[file.path], change(file))
  end, after)
end

---Gives each change a `key` that says what it does and not where: it stays the same when the change moves.
---@param changes table[] of the file, or of without_space()
---@return table[] changes
function M.name(file, changes)
  if not changes[1] or changes[1].key then
    return changes
  end
  local count = {}
  ---The next line that is not empty
  local function near(from, step)
    while file.new_lines[from] and not file.new_lines[from]:find("%S") do
      from = from + step
    end
    return " " .. (file.new_lines[from] or "")
  end
  for _, change in ipairs(changes) do
    -- With the line above and below, the same change somewhere else is another one; if those are the same too, their order counts
    local text = { near(change.new - 1, -1) }
    for _, side in ipairs({ "old", "new" }) do
      for i = change[side], change[side] + change[side .. "_n"] - 1 do
        table.insert(text, (side == "old" and "-" or "+") .. file[side .. "_lines"][i])
      end
    end
    table.insert(text, near(change.new + change.new_n, 1))
    local hash = vim.fn.sha256(table.concat(text, "\n")):sub(1, 16)
    count[hash] = (count[hash] or 0) + 1
    change.key = hash .. ":" .. count[hash]
  end
  return changes
end

---Whether a program wrote the file: nobody reads those line by line
function M.is_generated(file)
  local name = vim.fs.basename(file.path)
  if name:find("%.lock$") or name:find("%-lock%.%a+$") or name == "go.sum" then
    return true
  end
  local lines = #file.new_lines > 0 and file.new_lines or file.old_lines
  local top = table.concat(vim.list_slice(lines, 1, 10), "\n")
  return top:find("@generated", 1, true) ~= nil or top:find("DO NOT EDIT", 1, true) ~= nil
    or top:lower():find("automatically generated by", 1, true) ~= nil
end

---Pairs the removed and added lines of one block for side by side.
---@return { [1]: integer?, [2]: integer? }[] old and new line numbers
function M.pair(file, change)
  local pairs_ = {}
  local function add(old, old_n, new, new_n)
    for i = 0, math.max(old_n, new_n) - 1 do
      table.insert(pairs_, { i < old_n and old + i or nil, i < new_n and new + i or nil })
    end
  end
  if change.old_n == 0 or change.new_n == 0 then
    add(change.old, change.old_n, change.new, change.new_n)
    return pairs_
  end
  local function block(lines, start, count)
    return table.concat(lines, "\n", start, start + count - 1) .. "\n"
  end
  local hunks = vim.text.diff(
    block(file.old_lines, change.old, change.old_n),
    block(file.new_lines, change.new, change.new_n),
    { result_type = "indices", linematch = 60 }
  )
  local old, new = 0, 0 -- lines of the block already paired
  for _, h in ipairs(hunks) do
    local old_start = h[2] == 0 and h[1] or h[1] - 1
    local new_start = h[4] == 0 and h[3] or h[3] - 1
    add(change.old + old, old_start - old, change.new + new, new_start - new)
    add(change.old + old_start, h[2], change.new + new_start, h[4])
    old, new = old_start + h[2], new_start + h[4]
  end
  add(change.old + old, change.old_n - old, change.new + new, change.new_n - new)
  return pairs_
end

local function tokens(line)
  local list, pos = {}, 1
  while pos <= #line do
    local _, stop = line:find("^[%w_\128-\255]+", pos)
    stop = stop or pos
    list[#list + 1] = line:sub(pos, stop)
    pos = stop + 1
  end
  return list
end

---Byte ranges {from, to} (0-based, end-exclusive) that differ between two lines.
---Empty when the lines have little in common: marking everything says nothing.
function M.words(old, new)
  if old == "" or new == "" then -- the diff would count a line that has no token
    return {}, {}
  end
  local a, b = tokens(old), tokens(new)
  local hunks = vim.text.diff(table.concat(a, "\n") .. "\n", table.concat(b, "\n") .. "\n", { result_type = "indices" })
  local function ranges(list, start, count)
    local offsets, pos = {}, 0
    for i, token in ipairs(list) do
      offsets[i], pos = pos, pos + #token
    end
    offsets[#list + 1] = pos
    local out, changed = {}, 0
    for _, h in ipairs(hunks) do
      if h[count] > 0 then
        local from, to = offsets[h[start]], offsets[h[start] + h[count]]
        local last = out[#out]
        if last and from - last[2] <= 2 then -- one block reads better than many specks
          changed, last[2] = changed + to - last[2], to
        else
          changed, out[#out + 1] = changed + to - from, { from, to }
        end
      end
    end
    return out, changed
  end
  local old_ranges, old_changed = ranges(a, 1, 2)
  local new_ranges, new_changed = ranges(b, 3, 4)
  if old_changed + new_changed > 0.6 * (#old + #new) then
    return {}, {}
  end
  return old_ranges, new_ranges
end

---A line in both halves. Of a removed or added line, the other number is where that half goes on.
---@param side "old"|"new"
---@return { old: integer, new: integer, type: "old"|"new"|nil } type: of a line that only one half has
function M.position(file, side, line)
  local ahead = 0 -- how much the new half is ahead of the old one
  for _, change in ipairs(file.changes) do
    if line < change[side] then
      break
    elseif line < change[side] + change[side .. "_n"] then
      return side == "old" and { old = line, new = change.new, type = "old" }
        or { old = change.old + change.old_n, new = line, type = "new" }
    end
    ahead = change.new + change.new_n - change.old - change.old_n
  end
  return side == "old" and { old = line, new = line + ahead } or { old = line - ahead, new = line }
end

return M
