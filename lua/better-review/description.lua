-- Pure functions: the description of a merge request -> the rows above the first file.
-- Only the markdown that people use there is understood; tables and the rest are shown as written.
local keys = require("better-review.keys")
local wrap = require("better-review.threads").wrap
local M = {}
local SHORT = 12 -- rows that a long one starts with

---Bold, code and links of one paragraph
---@return string text without the markdown
---@return { from: integer, to: integer, group: string, url: string? }[] marks
local function inline(source)
  local out, size, marks = {}, 0, {}
  local function put(text)
    out[#out + 1], size = text, size + #text
  end
  local parse
  local function styled(text, group, url, plain)
    local from = size
    if plain then
      put(text)
    else
      parse(text)
    end
    table.insert(marks, { from = from, to = size, group = group, url = url })
  end
  local kinds = {
    { "()(`+)(.-)%2()", function(_, code) styled(vim.trim(code), "ReviewCode", nil, true) end },
    { "()%*%*(%S.-)%*%*()", function(text) styled(text, "ReviewHeader") end },
    { "()!%[([^%]]*)%]%((%S-)%)()", function(alt, url) styled("picture" .. (alt ~= "" and ": " .. alt or ""), "ReviewLink", url, true) end },
    { "()%[([^%]]+)%]%((%S-)%)()", function(text, url) styled(text, "ReviewLink", url) end },
    { "()(https?://[^%s<>%)%]]*[^%s<>%)%].,;:!?])()", function(url) styled(url, "ReviewLink", url, true) end },
  }
  function parse(text)
    local at = 1
    while at <= #text do
      local first, use
      for _, kind in ipairs(kinds) do
        local found = { text:match(kind[1], at) }
        if found[1] and (not first or found[1] < first[1]) then
          first, use = found, kind[2]
        end
      end
      if not first then
        break
      end
      put(text:sub(at, first[1] - 1))
      at = table.remove(first)
      use(unpack(first, 2))
    end
    put(text:sub(at))
  end
  parse(source)
  return table.concat(out), marks
end

---What a line starts: { first, rest, text, group }, `first` and `rest` are what comes before its rows
local function start_of(line)
  local heading = line:match("^#+%s+(.-)%s*#*$")
  if heading then
    return { "", "", heading, "ReviewPath" }
  end
  local quote = line:match("^>%s?(.*)")
  if quote then
    return { "▏ ", "▏ ", quote, "ReviewMuted" }
  end
  local indent, item = line:match("^(%s*)[-*+]%s+(.*)")
  local sign = "• "
  if not item then
    indent, sign, item = line:match("^(%s*)(%d+[.)]%s)%s*(.*)")
  end
  if item then
    local box, task = item:match("^%[([ xX])%]%s+(.*)")
    if box then
      sign, item = box == " " and "☐ " or "☑ ", task
    end
    return { indent .. sign, indent .. (" "):rep(vim.fn.strdisplaywidth(sign)), item }
  end
end

---@param text string? markdown
---@param width integer room for the text
---@param open (boolean|"all")? all of a long one; "all": and no row to close it again
---@return table[] rows none if it is empty; a mark without `to` goes on to the edge of the window
function M.rows(text, width, open)
  text = vim.trim((text or ""):gsub("\r", ""):gsub("\t", "    "):gsub("<!%-%-.-%-%->", ""))
  if text == "" then
    return {}
  end
  local rows = {}
  local function push(line, marks)
    rows[#rows + 1] = { kind = "about", side = "new", text = " " .. line, marks = marks or {} }
  end
  local function whole(line, group)
    push(line, { { from = 1, to = #line + 1, group = group } })
  end

  local block ---@type table? of start_of, more lines are added to its text
  local function finish()
    if not block then
      return
    end
    local first, rest, source, group = unpack(block, 1, 4)
    block = nil
    local plain, marks = inline(vim.trim((source:gsub("%s+", " "))))
    local at = 0 -- where the row starts in `plain`
    for i, part in ipairs(wrap(plain, math.max(10, width - vim.fn.strdisplaywidth(first)))) do
      if i > 1 and plain:sub(at + 1, at + 1) == " " then
        at = at + 1
      end
      local head = i == 1 and first or rest
      local shift, own = 1 + #head - at, {}
      if group then
        table.insert(own, { from = 1, to = 1 + #head + #part, group = group })
      end
      for _, mark in ipairs(marks) do
        local from, to = math.max(mark.from, at), math.min(mark.to, at + #part)
        if from < to then
          table.insert(own, { from = from + shift, to = to + shift, group = mark.group, url = mark.url })
        end
      end
      push(head .. part, own)
      at = at + #part
    end
  end

  whole("Description", "ReviewMuted")
  local fence
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local mark = line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
    if fence then
      if mark and vim.startswith(mark, fence) then
        fence = nil
      else
        push("  " .. line, { { from = 1, group = "ReviewCode" } }) -- not wrapped, like the code below
      end
    elseif mark then
      finish()
      fence = mark
    elseif line:find("^%s*$") then
      finish()
      if rows[#rows].text ~= " " then
        push("")
      end
    elseif line:find("^%s*|") then
      finish()
      push(line)
    elseif line:find("^%s*%-%-%-+%s*$") or line:find("^%s*%*%*%*+%s*$") then
      finish()
      whole(("─"):rep(math.min(width - 1, 20)), "ReviewMuted")
    else
      local start = start_of(line)
      if start or not block or block[4] == "ReviewPath" then
        finish()
        block = start or { "", "", line }
      else
        block[3] = block[3] .. " " .. line
      end
      if line:find("  $") or line:find("\\$") then -- a line break
        block[3] = block[3]:gsub("\\$", "")
        finish()
      end
    end
  end
  finish()

  if #rows > SHORT + 2 and open ~= "all" then -- fewer are not worth hiding
    if open then
      whole("▲ show less", "ReviewMuted")
    else
      local more = #rows - SHORT
      rows = vim.list_slice(rows, 1, SHORT)
      whole(("⋯ %d more lines"):format(more), "ReviewMuted")
    end
  end
  return rows
end

---Puts the colors of a row, or of a part of it, into a buffer
function M.color(buf, ns, lnum, marks)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, ns, lnum, mark.from, {
      end_row = mark.to and lnum or lnum + 1, end_col = mark.to or 0, hl_eol = not mark.to, hl_group = mark.group, url = mark.url, strict = false,
    })
  end
end

---Shows all of a markdown text in a floating window, as one text to search and copy
---@param action string whose key closes it, for the footer
---@param what string? "merge request", for when there is no text
---@return integer? win
---@return fun(text: string)? set shows another text in it
function M.float(text, title, action, what)
  local width = math.min(100, vim.o.columns - 4)
  local buf, win = vim.api.nvim_create_buf(false, true), nil
  local function set(new)
    local rows = vim.list_slice(M.rows(new, width - 1, "all"), 2) -- the title says what it is
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function(row)
      return row.text
    end, rows))
    for i, row in ipairs(rows) do
      M.color(buf, vim.api.nvim_create_namespace("better-review"), i - 1, row.marks)
    end
    vim.bo[buf].modifiable = false
    local height = math.min(math.max(1, #rows), math.max(1, math.floor(vim.o.lines * 0.8)))
    local place = {
      relative = "editor", width = width, height = height,
      row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1), col = math.floor((vim.o.columns - width) / 2),
    }
    if win then
      return vim.api.nvim_win_set_config(win, place)
    end
    win = vim.api.nvim_open_win(buf, true, vim.tbl_extend("error", place, {
      style = "minimal", border = "rounded", title = " " .. title .. " ", footer = (" %s close "):format(keys.show(action)), footer_pos = "right",
    }))
  end
  if #M.rows(text, width - 1, "all") == 0 then
    return vim.notify(("This %s has no description"):format(what), vim.log.levels.WARN)
  end
  set(text)
  vim.bo[buf].bufhidden = "wipe"
  vim.wo[win][0].wrap, vim.wo[win][0].cursorline = false, true
  keys.closes(buf, { "close", "description" })
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end) })
  return win, set
end

---Cuts the rows where the halves meet, so that they look like one line over both. A row gets `parts`: "old" and "new"
---go into the buffers, "divider" and "numbers" are drawn between them.
---@param widths { [1]: string, [2]: integer }[] each part but the last one, "new"
function M.split(rows, widths)
  for _, row in ipairs(rows) do
    row.parts = {}
    local at = 0
    local function cut(name, width)
      local size, used = 0, 0
      for _, char in ipairs(vim.fn.split(row.text:sub(at + 1), "\\zs")) do
        local cells = vim.fn.strdisplaywidth(char)
        if width and used + cells > width then
          break
        end
        size, used = size + #char, used + cells
      end
      local part = { text = row.text:sub(at + 1, at + size) .. (" "):rep((width or 0) - used), marks = {} }
      for _, mark in ipairs(row.marks) do
        local from, to = math.max(mark.from - at, 0), mark.to and math.min(mark.to - at, size)
        if from < (to or #part.text + 1) then
          table.insert(part.marks, { from = math.min(from, #part.text), to = to, group = mark.group, url = mark.url })
        end
      end
      row.parts[name], at = part, at + size
    end
    for _, part in ipairs(widths) do
      cut(part[1], part[2])
    end
    cut("new")
  end
end

---A part as pieces of text with their highlight groups
---@return { [1]: string, [2]: string[] }[]
function M.chunks(part, background)
  local out, at = {}, 0
  for _, char in ipairs(vim.fn.split(part.text, "\\zs")) do
    local groups = { background }
    for _, mark in ipairs(part.marks) do
      if mark.from <= at and at < (mark.to or math.huge) then
        table.insert(groups, mark.group)
      end
    end
    table.insert(out, { char, groups })
    at = at + #char
  end
  return out
end

return M
