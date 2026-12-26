-- Pure functions: comments -> rows that go below the line of code they are about.
--
-- A thread: { id, path?, side?, line?, from?, resolved?, outdated?, notes = { { author, at, body, private? } } }
-- `from` is its first line if it is about several. `first` = { side, line, text? } is the first one if only the
-- other half has it: a comment on removed and added lines. Without a path it is about the whole merge request, without
-- a line about the whole file. `at` is a time in UTC, as GitLab writes it.
-- A private note is one that only the user sees. `optional`: it can be resolved, but does not count as open.
local M = {}

---The lines something is about, for a title: "12", "12-14", "old 12 to new 14"
---@param about { side: string, line: integer, from: integer?, first: table? }
function M.lines(about)
  if about.first then
    return ("%s %d to %s %d"):format(about.first.side, about.first.line, about.side, about.line)
  end
  return about.from and about.from ~= about.line and ("%d-%d"):format(about.from, about.line) or tostring(about.line)
end

---"3h ago"
function M.age(at)
  local year, month, day, hour, min, sec = at:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not year then
    return at
  end
  local now = os.date("!*t")
  now.isdst = false
  local seconds = os.time(now --[[@as osdateparam]])
    - os.time({ year = year, month = month, day = day, hour = hour, min = min, sec = sec, isdst = false })
  for _, unit in ipairs({ { 86400, "d" }, { 3600, "h" }, { 60, "min" } }) do
    if seconds >= unit[1] then
      return ("%d%s ago"):format(math.floor(seconds / unit[1]), unit[2])
    end
  end
  return "just now"
end

---Breaks a line at spaces, or inside of a word that is longer than a whole line
function M.wrap(text, width)
  local out, line = {}, text:match("^%s*")
  local empty = true
  for word in text:gmatch("%S+") do
    if not empty and vim.fn.strdisplaywidth(line .. " " .. word) > width then
      table.insert(out, line)
      line, empty = "", true
    end
    line = line .. (empty and "" or " ") .. word
    empty = false
    while vim.fn.strdisplaywidth(line) > width do
      local count = vim.fn.strcharlen(line) - 1
      while count > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(line, 0, count)) > width do
        count = count - 1
      end
      table.insert(out, vim.fn.strcharpart(line, 0, count))
      line = vim.fn.strcharpart(line, count)
    end
  end
  table.insert(out, line)
  return out
end

---The rows of one thread
---@param width integer room for the text
---@param closed boolean? only one row
---@param style "tuicr"|"box"|nil open to the right and hanging on its line of code, or closed all around
function M.rows(thread, width, closed, style)
  local rows = {}
  local note
  ---@param border string group of the box
  ---@param head integer length of the box's part at the start
  ---@param from integer? where the box goes on, after the author or the text
  ---@param author boolean? there is an author in between, not text
  local function push(text, border, head, from, author)
    rows[#rows + 1] = {
      kind = "comment", text = text, border = border, head = head, from = from, author = author,
      filled = style == "box" and not closed, thread = thread, note = note,
      side = thread.side or "new",
    }
  end
  local first = thread.notes[1]
  if closed then
    local text = ("%s %s: %s"):format(thread.resolved and "✓" or "▶", first.author, (first.body:gsub("%s+", " ")))
    if vim.fn.strdisplaywidth(text) > width then
      text = vim.fn.strcharpart(text, 0, width - 1) .. "…"
    end
    note = first -- the one that is shown: c and d are about it
    push(text, "ReviewMuted", 0, 0)
    return rows
  end
  local boxed = style == "box"
  local on_line = thread.path and thread.line and not thread.outdated
  local lines, inner = {}, 0 -- inner: the longest text, a closed box is as wide as that
  for i, this in ipairs(thread.notes) do
    local about = { (i > 1 and "↳ " or "") .. this.author, this.at ~= "" and M.age(this.at) or nil }
    if i == 1 then
      if thread.first or thread.from and thread.from ~= thread.line then
        table.insert(about, "lines " .. M.lines(thread))
      end
      table.insert(about, thread.outdated and "on an older version" or nil)
      table.insert(about, thread.resolved and "resolved" or nil)
    end
    local heading = table.concat(about, " · ")
    table.insert(lines, { note = this, first = i == 1, heading = heading })
    inner = math.max(inner, vim.fn.strdisplaywidth(heading) + 2)
    for _, line in ipairs(vim.split(vim.trim(this.body):gsub("\r", ""):gsub("\t", "  "), "\n", { plain = true })) do
      for _, part in ipairs(M.wrap(line, width - (boxed and 4 or 3))) do
        table.insert(lines, { note = this, text = part })
        inner = math.max(inner, vim.fn.strdisplaywidth(part))
      end
    end
  end
  local border
  for _, line in ipairs(lines) do
    note = line.note
    border = note.private and "ReviewYellow" or "ReviewCommentBorder"
    local size = vim.fn.strdisplaywidth(line.heading or line.text)
    if boxed and line.heading then
      local text = (line.first and "╭─ " or "├─ ") .. line.heading .. " " .. ("─"):rep(inner - size - 1) .. (line.first and "╮" or "┤")
      push(text, border, #"╭─ ", #"╭─ " + #line.heading, true)
    elseif boxed then
      local text = "│ " .. line.text .. (" "):rep(inner - size) .. " │"
      push(text, border, #"│", #text - #"│")
    elseif line.heading then
      local corner = (not line.first or on_line) and "├── " or "╭── "
      push(corner .. line.heading .. " " .. ("─"):rep(width - size - 5), border, #corner, #corner + #line.heading, true)
    else
      push("│  " .. line.text, border, #"│")
    end
  end
  push(boxed and "╰" .. ("─"):rep(inner + 2) .. "╯" or "╰" .. ("─"):rep(width - 1), border, 0, 0)
  return rows
end

---Where the threads go
---@param files table[]
---@return fun(path: string, side: string?, line: integer?): table[] threads at a place; "" for the top of the review
function M.index(threads, files)
  local places, known = {}, {}
  for _, file in ipairs(files) do
    known[file.path] = true
  end
  local function key(path, side, line)
    return line and ("%s\n%s\n%d"):format(path, side, line) or path
  end
  for _, thread in ipairs(threads) do
    local place = not known[thread.path] and "" or thread.outdated and thread.path
      or key(thread.path, thread.side, thread.line)
    places[place] = places[place] or {}
    table.insert(places[place], thread)
  end
  return function(path, side, line)
    return places[key(path, side, line)] or {}
  end
end

---Brackets next to the line numbers, from the first line of a comment on several lines down to its box
---@param rows table[] all rows of the review
---@param is_closed fun(thread: table): boolean
---@param one_column boolean? there is one place for them, "both", not one per half
---@return table<integer, table<string, { [1]: string, [2]: string }>> spans row -> half -> characters, highlight group
function M.spans(rows, is_closed, one_column)
  local spans, seen = {}, {}
  for i, row in ipairs(rows) do
    local thread = row.thread
    if thread and not seen[thread.id] then
      seen[thread.id] = true
      local side, first = row.side, nil
      local start = thread.first
      if (start or thread.from and thread.from < (thread.line or 0)) and not thread.outdated and not is_closed(thread) then
        for j = i - 1, 1, -1 do
          local line = rows[j].kind == "line" and rows[j][side]
          if rows[j].kind == "header" or line and thread.from and line < thread.from and not start then
            break
          elseif start and rows[j].kind == "line" and rows[j][start.side] == start.line then
            first = j
            break
          end
          first = not start and line and j or first
        end
      end
      local place = one_column and "both" or side
      for j = first or i + 1, i do
        spans[j] = spans[j] or {}
        local under = spans[j][place] -- of another comment
        local text = j == first and (under and "├" or "╭") or j == i and "╰─"
          or under and (under[1] == "│" and "│" or under[1] == "╰─" and "├─" or "├") or "│"
        spans[j][place] = { text, row.border }
      end
    end
  end
  return spans
end

return M
