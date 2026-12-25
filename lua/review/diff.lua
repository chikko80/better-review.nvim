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
