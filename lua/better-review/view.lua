-- The review: file list, two code windows, colors, and moving around. Knows nothing of GitLab.
--
-- The buffer with the new half can be shown in any window and moved to others, like a file. The file list
-- and the old half follow it: they are opened next to that window, and closed when it shows something else.
local colors = require("better-review.colors")
local diff = require("better-review.diff")
local map = require("better-review.map")
local menu = require("better-review.menu")
local rows = require("better-review.rows")
local risks = require("better-review.risks")
local only_comments = require("better-review.only_comments")
local real_code = require("better-review.real_code")
local syntax = require("better-review.syntax")
local tests = require("better-review.tests")
local threads = require("better-review.threads")

local api = vim.api
local ns = api.nvim_create_namespace("better-review")
local FILES_WIDTH, MAP_WIDTH, CHAT_WIDTH, CHAPTERS_WIDTH = 34, 60, 80, 50
local SEAMS = { "seam1", "seam2", "seam3" }
local FILLCHARS = "wbr:%s,eob: ,vert:│"
local BOX_ROWS = 6 -- commits to see at once
local ASK_ROWS = 6 -- for typing a question, with its title
local TITLE = "%!v:lua.require'better-review.view'.title()"
local NUMBERS_WIDTH, BOTH_NUMBERS_WIDTH = 7, 13 -- of the number column, see M.numbers

local REAL = "real " -- before the names in `opened` while only real code is shown

local View = {}
View.__index = View

local M = {}
local by_buf = {} ---@type table<integer, table> buffer -> view

local function side_of(view, buf, row)
  if view.one_column then
    return row and rows.side(row) or "both"
  end
  return buf == view.buf.old and "old" or "new"
end

---The windows with a part of the review: from left to right, and the box above them
function View:parts()
  local names = self.one_column and { "files", "new" } or { "files", "old", "new" }
  table.insert(names, (select(2, self:right())))
  if self.win.ask then
    table.insert(names, "ask")
  end
  if self.win.commits then
    table.insert(names, "commits")
  end
  return names
end

---The window on the right of the code: there is room for one
---@return integer? win
---@return "map"|"chat"|nil name
function View:right()
  return self.win.map or self.win.chat, self.win.map and "map" or self.win.chat and "chat" or nil
end

function View:numbers_width()
  return self.one_column and not self.whole and BOTH_NUMBERS_WIDTH or NUMBERS_WIDTH
end

---False while it is shown nowhere, and for a moment after some of its windows were closed or moved
function View:complete()
  return vim.iter(self:parts()):all(function(name)
    return self.win[name] ~= nil and api.nvim_win_is_valid(self.win[name])
  end)
end

---The windows that follow the review's own one
function View:companions()
  return vim.tbl_filter(function(name)
    return name ~= "new"
  end, self:parts())
end

-- Drawing ------------------------------------------------------------------

---Colors a whole row, also right of the text (`line_hl_group` does nothing in ephemeral marks).
local function mark_row(win, buf, lnum, group)
  if api.nvim_win_get_cursor(win)[1] == lnum + 1 and (group == "ReviewAdd" or group == "ReviewDelete" or group == "ReviewComment") then
    group = group .. "Cursor" -- the mark hides 'cursorline'
  end
  api.nvim_buf_set_extmark(buf, ns, lnum, 0, {
    ephemeral = true, end_row = lnum + 1, end_col = 0, hl_group = group, hl_eol = true, priority = 10, strict = false,
  })
end

local function draw_code(win, buf, lnum, row, side)
  local file = row.file
  local text = file[side .. "_lines"][row[side]] or ""
  local function mark(from, to, group, priority)
    to = math.min(to, #text)
    if from < to then
      api.nvim_buf_set_extmark(buf, ns, lnum, from, { ephemeral = true, end_col = to, hl_group = group, priority = priority })
    end
  end
  if row.change then
    local group = side == "old" and "ReviewDelete" or "ReviewAdd"
    mark_row(win, buf, lnum, group)
    local old, new = unpack(row.pair, 1, 2)
    if old and new then
      row.words = row.words or { diff.words(file.old_lines[old], file.new_lines[new]) }
      for _, range in ipairs(row.words[side == "old" and 1 or 2]) do
        mark(range[1], range[2], group .. "Word", 90)
      end
    end
  end
  if row.unfolded and vim.g.review_grey_unfolded ~= false then
    return mark(0, #text, "ReviewUnfolded", 10)
  end
  local colored = syntax.line(file, side, row[side], function()
    if api.nvim_buf_is_valid(buf) then
      api.nvim__redraw({ buf = buf, valid = false })
    end
  end)
  for _, hl in ipairs(colored or {}) do
    mark(unpack(hl))
  end
end

---The line above a file is one line over both halves. The old half's text is in its buffer; this is what
---comes after it, and the end of a path too long for the old half. In one column that is the only half.
---@return string divider the character between the halves
---@return string right the new half
---@return integer from first column after the text in the old half
local function header_rule(view, row)
  local text = rows.text(row, "old") .. " "
  local win = view.win.old or view.win.new
  local info = vim.fn.getwininfo(win)[1]
  local left = api.nvim_win_call(win, vim.fn.winsaveview).leftcol
  local after = vim.fn.strcharpart(text, left + info.width - info.textoff) .. ("═"):rep(vim.o.columns)
  return vim.fn.strcharpart(after, 0, 1), vim.fn.strcharpart(after, 1), math.max(0, vim.fn.strdisplaywidth(text) - left)
end

---The end of a long path looks like its start, not like the line
local function header_group(text)
  return vim.startswith(text, "═") and "ReviewHeaderLine" or "ReviewHeader"
end

local function draw_header(view, buf, lnum, row, side)
  local _, right, from = header_rule(view, row)
  if side == "new" then
    right = vim.fn.strcharpart(right, NUMBERS_WIDTH) -- the first part is in the number column
  end
  api.nvim_buf_set_extmark(buf, ns, lnum, 0, {
    ephemeral = true, virt_text_win_col = side == "new" and 0 or from, hl_mode = "combine",
    virt_text = side ~= "new" and { { ("═"):rep(vim.o.columns), "ReviewHeaderLine" } }
      or { { right:sub(1, right:find("═", 1, true) - 1), "ReviewHeader" }, { ("═"):rep(vim.o.columns), "ReviewHeaderLine" } },
  })
end

---"58× the same" behind the first row of a change, or a warning, in the half where the line has room for it; else over its end
local function draw_hint(view, win, buf, lnum, row, side)
  local chunks = { row.risk and { "  ! " .. row.risk, "ReviewWarning" } }
  table.insert(chunks, row.same and { (" %d× the same"):format(row.same), "ReviewMuted" } or nil)
  local text, half, pos = "", "new", "right_align"
  for _, chunk in ipairs(chunks) do
    text = text .. chunk[1]
  end
  for _, name in ipairs(view.one_column and { side } or row.risk_side == "old" and { "new", "old" } or { "old", "new" }) do
    local other = view.one_column and win or view.win[name]
    local info = vim.fn.getwininfo(other)[1]
    local room = info.width - info.textoff + api.nvim_win_call(other, vim.fn.winsaveview).leftcol
    if vim.fn.strdisplaywidth(rows.text(row, name) .. text) <= room then
      half, pos = name, "eol"
    end
  end
  if view.one_column or side == half then
    api.nvim_buf_set_extmark(buf, ns, lnum, 0, { ephemeral = true, virt_text = chunks, virt_text_pos = pos, hl_mode = "combine" })
  end
end

local function draw_row(view, win, buf, lnum)
  local row = view.rows[lnum + 1]
  if not row then
    return
  end
  local side = side_of(view, buf, row)
  if row.same or row.risk then
    draw_hint(view, win, buf, lnum, row, side)
  end
  if row.kind == "line" then
    return row[side] and draw_code(win, buf, lnum, row, side)
  end
  if row.kind == "comment" then
    if row.side == side then
      local function mark(from, to, group)
        api.nvim_buf_set_extmark(buf, ns, lnum, from, {
          ephemeral = true, end_col = to, hl_group = group, priority = 20, strict = false,
        })
      end
      if row.filled then
        local cursor = api.nvim_win_get_cursor(win)[1] == lnum + 1 -- the mark hides 'cursorline'
        mark(0, #row.text, cursor and "ReviewCommentCursor" or "ReviewComment")
      end
      mark(0, row.head, row.border)
      if row.from then
        if row.author then
          mark(row.head, row.from, "ReviewCommentAuthor")
        end
        mark(row.from, #row.text, row.border)
      end
    end
    return
  end
  if row.kind == "header" then
    draw_header(view, buf, lnum, row, side)
  end
  if row.kind ~= "blank" then
    mark_row(win, buf, lnum, row.kind == "header" and "ReviewHeader" or row.title_of_chapter and "ReviewPath" or row.what == "tests" and row.change and "ReviewBlue" or "ReviewMuted")
  end
end

local function draw_divider_row(view, buf, lnum)
  local row = view.rows[vim.fn.getwininfo(view.win.old)[1].topline + lnum]
  local text = row and row.kind == "header" and header_rule(view, row)
  api.nvim_buf_set_extmark(buf, ns, lnum, 0, {
    ephemeral = true, virt_text_win_col = 0,
    virt_text = { { text or "│", text and header_group(text) or view:frame_group() } },
  })
end

api.nvim_set_decoration_provider(ns, {
  -- Not on WinScrolled: that comes too late while scrolling is animated
  on_start = function()
    for buf, view in pairs(by_buf) do
      if buf == view.buf.divider and api.nvim_win_is_valid(view.win.new or -1) and api.nvim_win_is_valid(view.win.divider or -1) and api.nvim_win_is_valid(view.win.old or -1) then
        local old = api.nvim_win_call(view.win.old, vim.fn.winsaveview)
        local shown = { old.topline, old.leftcol, view.rows }
        if not view.shown or shown[1] ~= view.shown[1] or shown[2] ~= view.shown[2] or shown[3] ~= view.shown[3] then
          view.shown = shown -- only then: every redraw asked for here causes another one
          api.nvim__redraw({ win = view.win.divider, valid = false })
        end
      end
    end
  end,
  on_win = function(_, _, buf)
    local view = by_buf[buf]
    return view ~= nil and view:complete() and buf ~= view.buf.files and buf ~= view.buf.map and buf ~= view.buf.chat and buf ~= view.buf.ask and buf ~= view.buf.commits
  end,
  on_range = function(_, win, buf, first, _, last, last_col)
    local view = by_buf[buf]
    for lnum = first, last_col > 0 and last or last - 1 do
      if buf == view.buf.divider then
        draw_divider_row(view, buf, lnum)
      else
        draw_row(view, win, buf, lnum)
      end
    end
  end,
})

---'statuscolumn': line numbers of the file (in one column: the old and the new one), and a bar along each change.
---It has no holes, so one with hidden comments does not look like several. Grey where this half has no changed line.
function M.numbers()
  local buf = api.nvim_win_get_buf(vim.g.statusline_winid)
  local view = by_buf[buf]
  if view and not view:complete() then
    return "" -- just moved here, the other windows come next
  end
  local row = view and view.rows[vim.v.lnum]
  local side = view and side_of(view, buf, row)
  if row and row.kind == "header" then
    local _, right = header_rule(view, row)
    local text = side == "new" and vim.fn.strcharpart(right, 0, NUMBERS_WIDTH)
      or "  " .. ("═"):rep(view:numbers_width() - 3) .. " "
    return "%#" .. (side == "new" and header_group(text) or "ReviewHeaderLine") .. "#" .. text:gsub("%%", "%%%%")
  end
  local number = row and row[side]
  local bar = " "
  if number and row.change then
    bar = side == "old" and "%#ReviewRed#▌" or "%#ReviewGreen#▌"
  elseif row and row.key and (row.kind ~= "closed" or row.hidden) then
    bar = "%#ReviewMuted#▌"
  end
  local span = view and view.spans[vim.v.lnum]
  span = span and span[view.one_column and "both" or side]
  local link = span and ("%%#%s#%s"):format(span[2], span[1]) or " "
  local numbers = ("%5s"):format(number or "")
  if view and view.one_column and not view.whole then
    local line = row and row.kind == "line" and row or {}
    numbers = ("%5s %5s"):format(line.old or "", line.new or "")
  end
  return ("%%#%s#%s%s%s"):format(vim.v.relnum == 0 and "ReviewCursorNumber" or "ReviewNumber", numbers, link,
    span and vim.endswith(span[1], "─") and "" or bar)
end

---Splits a 'winbar' string into its characters
---@return { [1]: string, [2]: string, [3]: string }[] character, highlight group, click function
local function winbar_cells(text)
  local cells, group, click = {}, "", ""
  while text ~= "" do
    local hl, on_click = text:match("^%%#(.-)#"), text:match("^%%@(.-)@")
    if hl then
      group, text = hl, text:sub(#hl + 4)
    elseif on_click then
      click, text = on_click, text:sub(#on_click + 4)
    elseif vim.startswith(text, "%X") then
      click, text = "", text:sub(3)
    else
      local char = vim.startswith(text, "%%") and "%" or vim.fn.strcharpart(text, 0, 1, true)
      table.insert(cells, { char, group, click })
      for _ = 2, vim.fn.strdisplaywidth(char) do
        table.insert(cells, { "", group, click }) -- a wide character
      end
      text = text:sub(char == "%" and 3 or #char + 1)
    end
  end
  return cells
end

---One row over all three windows, like over a file: winbuf.nvim's files, and the current file at the end
---@param below boolean? the current file is in a line below
---@param only_files boolean? the settings that are on too: many open files would leave no room for them
local function row_cells(view, width, below, only_files)
  local cells = winbar_cells(table.concat(package.loaded["winbuf.render"].tabs(view.win.new)))
  local file, counts = view.current, ""
  if file and not file.whole and not below and not view.one_file then -- it is in the line below then
    local changed = view:changed(file)
    counts = ("  %%#ReviewGreen#+%d %%#ReviewRed#-%d "):format(changed.added, changed.removed)
  end
  local mode = only_files and "" or view:badges(width - #cells - 2 - (counts ~= "" and #winbar_cells(counts) + 2 + vim.fn.strdisplaywidth(file.path) or 0))
  mode = mode ~= "" and mode .. "%#ReviewPath#  " or ""
  local right = winbar_cells(mode)
  if counts ~= "" then
    local room = width - #cells - #right - #winbar_cells(counts) - 2
    local path = file.path
    if vim.fn.strdisplaywidth(path) > room then
      path = room > 10 and "…" .. vim.fn.strcharpart(path, vim.fn.strcharlen(path) - room + 1) or ""
    end
    right = winbar_cells(mode .. "%#ReviewPath#" .. path:gsub("%%", "%%%%") .. counts)
  end
  while #cells + #right < width do
    table.insert(cells, { " ", "WinBufFill", "" })
  end
  return vim.list_slice(vim.list_extend(cells, right), 1, width)
end

local function cells_text(cells, from, to)
  local out, group, click = {}, nil, ""
  for i = from, to do
    local cell = cells[i]
    if not cell then
      break
    end
    if cell[3] ~= click then
      click = cell[3]
      table.insert(out, click == "" and "%X" or "%@" .. click .. "@")
    end
    if cell[2] ~= group then
      group = cell[2]
      table.insert(out, "%#" .. group .. "#")
    end
    table.insert(out, cell[1] == "%" and "%%" or cell[1])
  end
  return table.concat(out)
end

---The row of files of winbuf.nvim, if the review is in it; only our fork has it
local function row_of_files(view)
  return package.loaded["winbuf.render"] and package.loaded["winbuf.render"].tabs
end

---The part of that row over one of the windows
local function row_part(view, win)
  local first = vim.fn.getwininfo(view.win.commits or view.win.files)[1].wincol
  local last = vim.fn.getwininfo(view:right() or view.win.new)[1]
  local info = vim.fn.getwininfo(win)[1]
  local cells = row_cells(view, last.wincol + last.width - first, view.win.commits)
  if not view.win.commits then -- that one is as wide as the row
    view:fill_seams(cells, first)
  end
  return cells_text(cells, info.wincol - first + 1, info.wincol - first + info.width)
end

---With winbuf.nvim's `gap` the row is in nvim's top line, and the windows have their own lines
local function row_on_top(view)
  local put = row_of_files(view) and package.loaded["winbuf.render"].put_on_top
  if not put then
    return false
  end
  local win = view.win.commits or view.win.files
  local first, last = vim.fn.getwininfo(win)[1], vim.fn.getwininfo(view:right() or view.win.new)[1]
  local cells = row_cells(view, last.wincol + last.width - first.wincol, true, true)
  return put(win, cells_text(cells, 1, #cells))
end

---With the numbers of added and removed lines that are shown
function View:changed(file)
  return self.ignore_space and diff.without_space(file) or file
end

---The changes that are shown, with their keys
function View:changes(file)
  local changed = self:changed(file)
  return diff.name(file, (self.real_code or vim.g.review_fold_tests == true) and tests.split(file, changed) or changed.changes)
end

---Whether somebody has to read it, if not only real code is asked for
function View:is_to_read(file, change)
  return vim.g.review_hide_comments ~= true or not (only_comments.lines(file, change) or {}).all
end

---The changes that somebody has to read
---@param only_code boolean? nil: as it is set
---@return table[]
---@return integer how many there are in all
---@return table[] rest those that are left out as they are no real code; none if there is nothing else
function View:to_review(file, only_code)
  local all, code, rest = self:changes(file), {}, {}
  local to_read = vim.tbl_filter(function(change)
    return self:is_to_read(file, change)
  end, all)
  if only_code == false or only_code == nil and not self.real_code then
    return to_read, #all, {}
  end
  for _, change in ipairs(to_read) do
    table.insert(real_code.is_code(file, change) and code or rest, change)
  end
  if #code == 0 then
    return to_read, #all, {}
  end
  return code, #all, rest
end

---Finds the changes that are in the review more than once. Other spaces, and comments that are hidden, do not count.
function View:find_same()
  self.same = {} ---@type table<string, { file: table, key: string }[]> all of them, by path and key of each
  local by_text = {}
  for _, file in ipairs(self.files) do
    for _, change in ipairs(diff.is_generated(file) and {} or self:to_review(file, false)) do
      local hidden, text = vim.g.review_hide_comments == true and (only_comments.lines(file, change) or {})[1], {}
      for _, side in ipairs({ "old", "new" }) do
        for line = change[side], change[side] + change[side .. "_n"] - 1 do
          if not (hidden and hidden[side][line]) then
            table.insert(text, side .. vim.trim((file[side .. "_lines"][line]:gsub("%s+", " "))))
          end
        end
      end
      text = table.concat(text, "\n")
      by_text[text] = by_text[text] or {}
      table.insert(by_text[text], { file = file, key = change.key })
      self.same[file.path .. "\n" .. change.key] = by_text[text]
    end
  end
end

function View:find_risks()
  if self.whole then
    self.risks, self.risks_of = {}, nil
  elseif self.risks_of ~= self.files then -- else only a setting was switched
    self.found_risks, self.risks_of = risks.find(self.files), self.files
  end
  if not self.whole then
    self.risks = vim.list_extend(vim.list_slice(self.chapters and self.chapters.spots or {}), self.found_risks)
  end
end

---Puts the warnings on their rows: `risk` says why, `risks` is how many are behind a closed row
function View:place_risks()
  local by_file = {}
  for _, risk in ipairs(self.risks) do
    by_file[risk.file] = by_file[risk.file] or {}
    table.insert(by_file[risk.file], risk)
  end
  for _, row in ipairs(next(by_file) and self.all or {}) do
    for _, risk in ipairs(row.file and by_file[row.file] or {}) do
      if row.closed or row.kind == "closed" and rows.hides(row, risk.side, risk.line) then
        row.risks = (row.risks or 0) + 1
      elseif row.kind == "line" and row[risk.side] == risk.line and (not self.one_column or rows.side(row) == risk.side) then
        row.risk = row.risk and row.risk ~= risk.text and row.risk .. ", " .. risk.text or risk.text
        row.risk_side = risk.side
        row.spot = risk.why and risk or row.spot
      end
    end
  end
end

---@return { file: table, key: string }[]? nil if it is there only once; files that are left out do not count
function View:same_as(file, key)
  local list = self.same[file.path .. "\n" .. key]
  if list and self.real_code then
    list = vim.tbl_filter(function(one)
      return not self:is_left_out(one.file)
    end, list)
  end
  return list and #list > 1 and list or nil
end

local RULES = { -- setting, and its word in the top line while it is on; the last ones are cut first
  { "real_code", "real code" },
  { "ignore_space", "spaces" },
  { "hide_comments", "comments" },
  { "fold_tests", "tests" },
  { "skip_moved_files", "moved files" },
}

---What the top line says about the whole review
---@param room integer? columns; the settings that are on are cut to it, the rest is not
function View:badges(room)
  local _, i = self:only_file()
  local before = i and ("%%#ReviewMuted# file %d of %d "):format(i, #self.visible) or ""
  local after = (self.part and "%#ReviewPart# " .. self.part .. " " or "") .. (self.mode and "%#ReviewBadge# " .. self.mode .. " " or "")
  local words = {}
  for _, rule in ipairs(self.whole and {} or RULES) do -- they are about changes
    local on = vim.g["review_" .. rule[1]] == true
    if rule[1] == "ignore_space" or rule[1] == "real_code" then
      on = self[rule[1]]
    end
    table.insert(words, on and rule[2] or nil)
  end
  room = (room or math.huge) - #winbar_cells(before .. after)
  local text = #words > 0 and " " .. table.concat(words, " · ") .. " " or ""
  while #words > 0 and vim.fn.strdisplaywidth(text) > room do
    table.remove(words)
    text = #words > 0 and " " .. table.concat(words, " · ") .. " · … " or ""
  end
  return before .. (text ~= "" and "%#ReviewBlue#" .. text or "") .. after
end

function View:frame_group()
  return self.mode and "ReviewYellow" or "ReviewBorder"
end

function View:color_frame()
  for _, name in ipairs(self:parts()) do
    local win = self.win[name]
    if win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == self.buf[name] then
      vim.wo[win][0].winhighlight = ("CursorLine:ReviewCursorLine,WinBar:@,WinBarNC:@,WinSeparator:@"):gsub("@", self:frame_group())
      vim.wo[win][0].fillchars = FILLCHARS:format((name == "ask" or self.win.commits and name ~= "commits") and " " or "─")
    end
  end
end

---What is going on, as a badge at the top right, and the frame gets its color; nil for nothing
---@param text string?
function View:set_mode(text)
  self.mode = text
  self:color_frame()
  if self.win.divider and api.nvim_win_is_valid(self.win.divider) then
    api.nvim__redraw({ win = self.win.divider, valid = false })
  end
  api.nvim__redraw({ winbar = true })
end

---The frame's top line; below the box with the commits it has no line, there is one right above it
local function title_of(view, win)
  local function escape(text)
    return (text:gsub("%%", "%%%%"))
  end
  local line = view.win.commits and " " or "─"
  if win == view.win.files then
    local warnings = #view.risks > 0 and ("%%#ReviewYellow#! %d "):format(#view.risks) or ""
    return ("%%*%s %%#ReviewMuted#%s · %d %s%%*"):format(line, view.chapters and "Chapters · files" or "Files", #view.files, warnings)
  end
  if win == view.win.map then
    return "%*" .. line .. " %#ReviewMuted#Map %*"
  elseif win == view.win.chat then
    return "%*" .. line .. " %#ReviewMuted#Chat with Claude %*"
  end
  ---@param used integer columns of the other things in the line
  local function badges(used)
    local text = win == view.win.new and not view.win.commits and view:badges(vim.fn.winwidth(win) - used) or ""
    return text ~= "" and " " .. text .. "%*" or ""
  end
  local file = view.current
  if not file then
    local mode = badges(vim.fn.strdisplaywidth(view.title) + 5)
    local title, room = view.title, vim.fn.winwidth(win) - #winbar_cells(mode) - 4
    if vim.fn.strdisplaywidth(title) > room then -- nvim would cut its start
      title = room > 10 and vim.fn.strcharpart(title, 0, room - 1) .. "…" or ""
    end
    return "%*" .. line .. " %#ReviewPath#" .. escape(title) .. mode .. " %*"
  end
  if view.one_file then -- the line above the file says it already
    return "%*" .. line .. badges(3)
  end
  local path = "%*" .. line .. " %#ReviewPath#%<" .. escape(file.path) .. " %*"
  if file.whole then
    return path .. badges(vim.fn.strdisplaywidth(file.path) + 4)
  end
  local changed = view:changed(file)
  local counts = ("%%= %%#ReviewGreen#+%d %%#ReviewRed#-%d %%*%s"):format(changed.added, changed.removed, line)
  local used = vim.fn.strdisplaywidth(("+%d -%d"):format(changed.added, changed.removed)) + 4
  if view.one_column then
    return path .. badges(used + vim.fn.strdisplaywidth(file.path) + 3) .. counts
  end
  return win == view.win.old and path or "%*" .. badges(used) .. counts
end

---'winbar': the frame's top line with the current file, and the row of files if winbuf.nvim is there
function M.title()
  local win = vim.g.statusline_winid
  local view = by_buf[api.nvim_win_get_buf(win)]
  if not view or not view:complete() then
    return ""
  end
  local on_top = row_on_top(view)
  if on_top and view.seams then
    view:close_seams()
  end
  if win == view.win.ask then -- there is a line right above it
    return "%#ReviewMuted#  Ask" .. (view.asks_about and " · %#ReviewPath#" .. view.asks_about:gsub("%%", "%%%%") or "") .. " "
  end
  if not on_top and row_of_files(view) and (win == view.win.commits or not view.win.commits) then
    return row_part(view, win)
  elseif win == view.win.commits then
    return "%*─ %#ReviewMuted#Commits %*%=" .. view:badges(vim.fn.winwidth(win) - 12) .. "%*─"
  end
  return title_of(view, win)
end

-- File list ------------------------------------------------------------------

---Files and folders in the order of the diff; a folder with nothing but one folder shares its line.
local function tree_items(files, closed)
  local root = { dirs = {}, order = {} }
  for _, file in ipairs(files) do
    local node = root
    local parts = vim.split(file.path, "/", { plain = true })
    for i = 1, #parts - 1 do
      if not node.dirs[parts[i]] then
        node.dirs[parts[i]] = { dirs = {}, order = {}, path = table.concat(parts, "/", 1, i) }
        table.insert(node.order, { name = parts[i], node = node.dirs[parts[i]] })
      end
      node = node.dirs[parts[i]]
    end
    table.insert(node.order, { name = parts[#parts], file = file })
  end
  local items = {}
  local function walk(node, depth)
    for _, entry in ipairs(node.order) do
      if entry.node then
        while #entry.node.order == 1 and entry.node.order[1].node do
          local only = entry.node.order[1]
          entry = { name = entry.name .. "/" .. only.name, node = only.node }
        end
        local dir = entry.node.path
        table.insert(items, { depth = depth, name = entry.name .. "/", dir = dir, closed = closed[dir] })
        if not closed[dir] then
          walk(entry.node, depth + 1)
        end
      else
        table.insert(items, { depth = depth, name = entry.name, file = entry.file })
      end
    end
  end
  walk(root, 0)
  return items
end

M.tree_items = tree_items

---The files by chapter, see chapters.lua. The files in it are a tree, or have only their name, with the folder where two are the same.
local function chapter_items(view, width, open)
  local items, count = {}, {}
  local function say(text, depth, chapter)
    for _, part in ipairs(threads.wrap(text, math.max(10, width - 2 - 2 * depth))) do
      table.insert(items, { depth = depth, text = part, chapter = chapter })
    end
  end
  if view.chapters.old then
    say(view.chapters.old, 0)
    for _, item in ipairs(items) do
      item.group = "ReviewYellow"
    end
    table.insert(items, { depth = 0, text = "" })
  end
  say(view.chapters.story, 0)
  table.insert(items, { depth = 0, text = "" })
  for _, file in ipairs(view.files) do
    local name = vim.fs.basename(file.path)
    count[name] = (count[name] or 0) + 1
  end
  for i, chapter in ipairs(view.chapters.list) do
    local closed = view.closed_chapters[chapter.title]
    if closed == nil then
      closed = chapter.skim
    end
    local reviewed, total, left_out = view:count_reviewed(chapter.files, open)
    local done = total > 0 and reviewed == total
    local state = done and "✓" or total > 0 and ("%d/%d%s"):format(reviewed, total, chapter.skim and " skim" or "") or ""
    state = state .. (left_out > 0 and ("%s%d hidden"):format(state ~= "" and ", " or "", left_out) or "")
    table.insert(items, { depth = 0, name = ("%d %s"):format(i, chapter.title), chapter = chapter, closed = closed, state = state, done = done })
    if not closed then
      say(chapter.why, 1, chapter)
      local shown = vim.tbl_filter(function(file)
        return vim.tbl_contains(view.visible, file)
      end, chapter.files)
      if vim.g.review_chapters_tree == true then
        view.chapter_dirs[chapter.title] = view.chapter_dirs[chapter.title] or {}
        for _, item in ipairs(tree_items(shown, view.chapter_dirs[chapter.title])) do
          item.depth, item.within = item.depth + 1, chapter
          table.insert(items, item)
        end
        shown = {}
      end
      for _, file in ipairs(shown) do
        local name = vim.fs.basename(file.path)
        name = count[name] > 1 and vim.fs.joinpath(vim.fs.basename(vim.fs.dirname(file.path)), name) or name
        table.insert(items, { depth = 1, name = name, file = file })
      end
    end
  end
  return items
end

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable, vim.bo[buf].modified = false, false
end

---@param marks table[] row, from, to, highlight
local function set_list(buf, lines, marks)
  set_lines(buf, lines)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
end

---The open threads of each file, unsent comments too
---@return table<string, integer> by path
function View:open_threads()
  local open = {}
  for _, thread in ipairs(self.threads) do
    if thread.path and not thread.resolved then
      open[thread.path] = (open[thread.path] or 0) + 1
    end
  end
  return open
end

---Reviewed files, and those without real code, are not shown if the user wants that, unless there is still an open thread or the user went to it
function View:is_hidden(file, open)
  return (self.hide_reviewed and file.reviewed or self.real_code and not real_code.has_code(file, self:changed(file)))
    and not self.revealed[file.path] and not (open or self:open_threads())[file.path]
end

---Whether it is hidden though the user has not reviewed it: no key may mark it then
function View:is_left_out(file, open)
  return self.real_code and not file.reviewed and self:is_hidden(file, open)
end

---How many of the files are reviewed. Those that are left out do not count, or the user could never get done.
---@return integer reviewed
---@return integer total
---@return integer left_out
function View:count_reviewed(files, open)
  local reviewed, left_out = 0, 0
  for _, file in ipairs(files) do
    if file.reviewed then
      reviewed = reviewed + 1
    elseif self:is_left_out(file, open) then
      left_out = left_out + 1
    end
  end
  return reviewed, #files - left_out, left_out
end

---The file itself if it is shown, else the next one that is, or the last
function View:closest(file)
  local passed, last
  for _, other in ipairs(self.files) do
    passed = passed or other.path == file.path
    if vim.tbl_contains(self.visible, other) then
      if passed then
        return other
      end
      last = other
    end
  end
  return last
end

---Shows a hidden file from the next render() on
function View:reveal(file)
  if self:is_hidden(file) then
    self.revealed[file.path] = true
    self:render_files()
  end
end

---Opens a file that is hidden or closed to one line
function View:open_file(file)
  self:reveal(file)
  self.folded[file.path], self.opened[file.path] = false, file.reviewed or self.opened[file.path]
  self:render()
end

function View:toggle_hide_reviewed()
  self:save_position()
  local before = self.rows[self.saved.lnum]
  self.hide_reviewed, self.revealed = not self.hide_reviewed, {}
  self:render_files()
  self:render(before)
end

---Hides all that is no real code, or shows it again. It has its own names in `opened`, so what the user had open before stays.
---@param load_marks fun() a file may be reviewed now, or not anymore
function View:toggle_real_code(load_marks)
  self:save_position()
  local before = self.rows[self.saved.lnum]
  self.real_code, self.map_items = not self.real_code, nil
  for _, file in ipairs(self.files) do
    self.revealed[file.path] = file.reviewed and self.revealed[file.path] or nil
    local opened = self.opened[file.path]
    for what in pairs(type(opened) == "table" and opened or {}) do
      opened[what] = not vim.startswith(what, REAL) and opened[what] or nil
    end
  end
  local reviewed, open = {}, self:open_threads()
  for _, file in ipairs(self.files) do
    reviewed[file] = file.reviewed
  end
  load_marks()
  for _, file in ipairs(self.files) do
    local path = file.path
    if file.reviewed and not reviewed[file] then
      self.opened[path], self.folded[path] = self.opened[path] or true, not open[path] and "auto" or self.folded[path]
    elseif reviewed[file] and not file.reviewed then
      self.opened[path] = self.opened[path] ~= true and self.opened[path] or nil
      self.folded[path] = tests.starts_closed(file) and "auto" or nil
    end
  end
  self:find_same()
  self:render_files()
  self:render(before)
  api.nvim__redraw({ winbar = true })
end

---How many of its changes are reviewed: "3/7"; nil if none, or the whole file
function View:progress(file)
  if file.reviewed or not next(file.marked or {}) then
    return
  end
  local changes = self:to_review(file)
  local count = #vim.tbl_filter(function(change)
    return file.marked[change.key]
  end, changes)
  return count > 0 and ("%d/%d"):format(count, #changes) or nil
end

function View:render_files()
  vim.b[self.buf.new].winbuf_name = self.title
  local buf, lines, marks = self.buf.files, {}, {}
  self.items = {}
  local open = self:open_threads()
  self.visible = vim.tbl_filter(function(file)
    return not self:is_hidden(file, open)
  end, self.files)
  local hidden = #self.files - #self.visible
  local before = #self.map_files
  self.map_files = vim.tbl_filter(function(file)
    return not self:is_left_out(file, open)
  end, self.files)
  if #self.map_files ~= before then
    self.map_items = nil
  end
  for _, info in ipairs(self.info) do
    local texts, bar = { info[1] }, ""
    if info.counts and #self.files > 0 then
      local reviewed, total, left_out = self:count_reviewed(self.files, open)
      bar = total > 0 and reviewed == total and (" ✓ ALL %d REVIEWED "):format(total) or ""
      texts[1] = (bar ~= "" and bar or ("reviewed: %d of %d"):format(reviewed, total)) .. (hidden > left_out and ("%s %d hidden"):format(bar ~= "" and "" or ",", hidden - left_out) or "")
      texts[2] = left_out > 0 and ("%d without real code (%s)"):format(left_out, require("better-review.keys").show("toggle_real_code")) or nil
    end
    for _, text in ipairs(texts) do
      table.insert(lines, " " .. text)
      table.insert(marks, { #lines - 1, info.bar and 1 or 0, #lines[#lines], info[2] })
    end
    if bar ~= "" then
      marks[#marks - #texts + 1][2] = 1 + #bar -- the grey starts behind it
      table.insert(marks, { #lines - #texts, 1, 1 + #bar, "ReviewDone" })
    end
  end
  local with_risk = {}
  for _, risk in ipairs(self.risks) do
    with_risk[risk.file] = true
  end
  local spots = vim.tbl_map(function(spot) -- each has its own line, or they would get lost among the others
    return { text = "! " .. spot.text, risk = spot }
  end, self.chapters and self.chapters.spots or {})
  for _, line in ipairs(vim.list_extend(spots, risks.lines(self.risks))) do
    table.insert(lines, " " .. line.text)
    table.insert(marks, { #lines - 1, 0, #lines[#lines], "ReviewYellow" })
    self.items[#lines] = { risk = line.risk }
  end
  table.insert(lines, #self.risks > 0 and "" or nil)
  local win = self.win.files
  local width = win and api.nvim_win_is_valid(win) and api.nvim_win_get_width(win) or CHAPTERS_WIDTH
  for _, item in ipairs(self.chapters and chapter_items(self, width, open) or tree_items(self.visible, self.closed_dirs)) do
    local indent = " " .. ("  "):rep(item.depth)
    local lnum = #lines
    self.items[lnum + 1] = item
    if item.file then
      local status, box = item.file.status, item.file.reviewed and "✓" or "▢"
      local group = ({ A = "ReviewGreen", D = "ReviewRed" })[status] or "ReviewYellow"
      lines[lnum + 1] = ("%s%s %s%s"):format(indent, box, status ~= "" and status .. " " or "", item.name)
      local from = #indent + #box
      local progress = self:progress(item.file)
      if progress then
        lines[lnum + 1] = lines[lnum + 1] .. " " .. progress
        table.insert(marks, { lnum, #lines[lnum + 1] - #progress, #lines[lnum + 1], "ReviewGreen" })
      end
      if open[item.file.path] then
        local text = lines[lnum + 1]
        lines[lnum + 1] = ("%s (%d)"):format(text, open[item.file.path])
        table.insert(marks, { lnum, #text, #lines[lnum + 1], "ReviewYellow" })
      end
      if with_risk[item.file] then
        lines[lnum + 1] = lines[lnum + 1] .. " !"
        table.insert(marks, { lnum, #lines[lnum + 1] - 1, #lines[lnum + 1], "ReviewYellow" })
      end
      table.insert(marks, { lnum, #indent, from, item.file.reviewed and "ReviewGreen" or "ReviewMuted" })
      if item.file.reviewed then
        table.insert(marks, { lnum, from, #lines[lnum + 1], "ReviewMuted" })
      elseif status ~= "" then
        table.insert(marks, { lnum, from + 1, from + 2, group })
      end
    elseif item.text then
      lines[lnum + 1] = item.text ~= "" and indent .. item.text or ""
      local group = item.group or item.chapter and "ReviewMuted"
      table.insert(marks, group and { lnum, 0, #lines[lnum + 1], group } or nil)
    else
      local arrow = item.closed and "▶" or "▼"
      lines[lnum + 1] = ("%s%s %s"):format(indent, arrow, item.name)
      table.insert(marks, { lnum, #indent, #indent + #arrow, "ReviewPath" })
      if item.chapter then
        local text = lines[lnum + 1]
        local risky = vim.iter(item.chapter.files):any(function(file)
          return with_risk[file]
        end)
        lines[lnum + 1] = text .. "  " .. item.state .. (item.closed and risky and " !" or "")
        table.insert(marks, { lnum, #indent, #text, "ReviewPath" })
        table.insert(marks, { lnum, #text, #text + 2 + #item.state, item.done and "ReviewGreen" or "ReviewMuted" })
        table.insert(marks, { lnum, #text + 2 + #item.state, #lines[lnum + 1], "ReviewYellow" })
      end
    end
  end
  set_list(buf, lines, marks)
  self:show_current()
  if self.map then
    self:render_map()
  end
end

---The code map on the right, see map.lua
function View:render_map()
  local lines, marks = {}, {}
  self.map_rows = {}
  if not self.functions then
    local text = " Reading the code…"
    return set_list(self.buf.map, { text }, { { 0, 0, #text, "ReviewMuted" } })
  end
  self.map_items = self.map_items or map.build(self.functions.functions, self.functions.others, self.map_files, function(file)
    return (self:changes(file))
  end)
  local win = self.win.map
  local room = win and api.nvim_win_is_valid(win) and api.nvim_win_get_width(win) or MAP_WIDTH
  map.draw(self.map_items, self.closed_titles, self.opened_ways, room, function(item, parts)
    local text = ""
    for _, part in ipairs(parts) do
      if part[2] then
        table.insert(marks, { #lines, #text, #text + #part[1], part[2] })
      end
      text = text .. part[1]
    end
    table.insert(lines, text)
    self.map_rows[#lines] = item
  end)
  set_list(self.buf.map, lines, marks)
  self:show_map_line()
end

---The chat with Claude on the right, see chat.lua
---The last lines are right above the box to type in, with empty ones above if there is little to show.
---@param live boolean? only what Claude does right now is new
function View:render_chat(live)
  local win = self.win.chat
  local info = win and api.nvim_win_is_valid(win) and vim.fn.getwininfo(win)[1]
  local rows = self.chat_lines(info and info.width or MAP_WIDTH, live)
  local empty = math.max(0, (info and info.height or 0) - #rows)
  local moved = empty - self.chat_empty
  local old = self.chat_rows
  self.chat_at_end = info and info.botline >= #old and (api.nvim_get_current_win() ~= win or api.nvim_win_get_cursor(win)[1] >= #old)
  self.chat_rows, self.chat_empty = {}, empty
  for _ = 1, empty do
    table.insert(self.chat_rows, { text = "", marks = {} })
  end
  vim.list_extend(self.chat_rows, rows)
  local shown = info and api.nvim_win_call(win, vim.fn.winsaveview)
  local same = 0 -- so many lines from the top stay as they are: a selection in them stays too
  while live and old[same + 1] and self.chat_rows[same + 1] and old[same + 1].text == self.chat_rows[same + 1].text do
    same = same + 1
  end
  local buf = self.buf.chat
  api.nvim_buf_clear_namespace(buf, ns, same, -1)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, #old > 0 and same or 0, -1, false, vim.tbl_map(function(row)
    return row.text
  end, vim.list_slice(self.chat_rows, same + 1)))
  vim.bo[buf].modifiable = false
  for i = same + 1, #self.chat_rows do
    require("better-review.description").color(buf, ns, i - 1, self.chat_rows[i].marks)
  end
  if shown then -- the same text stays where it was
    shown.lnum, shown.topline = math.max(1, shown.lnum + moved), math.max(1, shown.topline + moved)
    api.nvim_win_call(win, function()
      vim.fn.winrestview(shown)
    end)
  end
end

---Shows the end of the chat, but not while the user is in there and looks at something further up
---@param force boolean? then too
function View:end_of_chat(force)
  local win, current = self.win.chat, api.nvim_get_current_win()
  if win and api.nvim_win_is_valid(win) and (force or self.chat_at_end or current ~= win and current ~= self.win.ask) then
    api.nvim_win_call(win, function()
      vim.cmd("normal! Gzb")
    end)
  end
end

---Goes to the box below the chat, to type a question in it. What was typed before is still there.
function View:write_question()
  local current = api.nvim_get_current_win()
  self.asked_from = current == self.win.files and "files" or current == self.win.old and "old" or current == self.win.chat and "chat" or "new"
  api.nvim_set_current_win(self.win.ask)
  api.nvim_win_set_cursor(0, { api.nvim_buf_line_count(self.buf.ask), 0 })
  vim.cmd("startinsert!")
end

---@return string
function View:typed()
  return vim.trim(table.concat(api.nvim_buf_get_lines(self.buf.ask, 0, -1, false), "\n"))
end

---Back to where the user was before typing
function View:leave_question()
  api.nvim_set_current_win(self.win[self.asked_from or "new"] or self.win.new)
end

---The box to type in is a normal buffer, with all of Vim's keys
local function set_up_ask(self)
  local buf = self.buf.ask
  vim.bo[buf].modifiable, vim.bo[buf].undolevels = true, vim.go.undolevels
  vim.bo[buf].filetype = "markdown"
  vim.b[buf].completion = false -- blink.cmp
  vim.keymap.set({ "n", "i" }, "<CR>", function()
    local text = self:typed()
    if text ~= "" and self.on_question(text) then
      api.nvim_buf_set_lines(buf, 0, -1, false, {})
      self:leave_question()
    end
  end, { buffer = buf, desc = "send the question" })
  vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf, desc = "new line" })
  for _, key in ipairs({ "<Esc>", unpack(require("better-review.keys").of("close")) }) do
    vim.keymap.set("n", key, function()
      self:leave_question()
    end, { buffer = buf, nowait = true, desc = "back to the review" })
  end
  api.nvim_create_autocmd("BufLeave", { buffer = buf, callback = function()
    vim.cmd.stopinsert()
  end })
end

---Enter in the chat: goes to the place in the code under the cursor, else to the first one in the line, else to what the question is about
function View:open_from_chat()
  local lnum, col = unpack(api.nvim_win_get_cursor(self.win.chat))
  local row, place = self.chat_rows[lnum] or {}, nil
  for _, mark in ipairs(row.marks or {}) do
    if mark.place and (not place or mark.from <= col and col < mark.to) then
      place = mark.place
    end
  end
  place = place or row.place
  if place then
    self.go_from_chat(place)
  end
end

---@return review.Question? the one that the cursor is on in the chat, from anywhere else the last one; nil if the chat is closed
---@return boolean? in_chat
function View:question()
  local in_chat = api.nvim_get_current_win() == self.win.chat
  for lnum = in_chat and api.nvim_win_get_cursor(0)[1] or self.win.chat and #self.chat_rows or 0, 1, -1 do -- the empty line below an answer is about it too
    local row = self.chat_rows[lnum]
    if row and row.question then
      return row.question, in_chat
    end
  end
end

---@param all table? the functions and types of the code that is shown, see map.fetch
function View:set_functions(all)
  self.functions, self.map_items = all, nil
  self:render_files()
end

---The line of the map with the code under the cursor
---@return integer?
---@return boolean? in_function
function View:map_line()
  local lnum = self.win.new and api.nvim_win_is_valid(self.win.new) and api.nvim_win_get_cursor(self.win.new)[1]
  local row = lnum and self.rows[lnum]
  if not (row and row.file) then
    return
  end
  local line = row.new or row.pair and row.pair[2] or row.from or row.at and row.at.new
  local best, deleted, outside
  for at, item in pairs(self.map_rows) do
    local fn = item.fn
    if fn and fn.deleted then
      deleted = fn.file == row.file and row.change and row.old and fn.first <= row.old and row.old <= fn.last and at or deleted
    elseif fn and fn.file == row.file and line and fn.first <= line and line <= fn.last and not (best and self.map_rows[best].fn.first > fn.first) then
      best = at
    elseif item.outside and item.file == row.file then
      outside = at
    end
  end
  best = best or deleted
  return best or outside, best ~= nil
end

function View:show_map_line()
  local buf, lnum, in_function = self.buf.map, self:map_line()
  if self.map_mark then
    api.nvim_buf_del_extmark(buf, ns, self.map_mark)
    self.map_mark = nil
  end
  if lnum then
    self.map_mark = api.nvim_buf_set_extmark(buf, ns, lnum - 1, 0, { line_hl_group = "ReviewCurrent" })
    if in_function and self.win.map and api.nvim_get_current_win() ~= self.win.map then -- else it would leave the tree
      api.nvim_win_set_cursor(self.win.map, { lnum, 0 })
    end
  end
end

---How wide the file list is; a small split needs its room for code
function View:files_width(total)
  local width, part = FILES_WIDTH, 0.25
  if self.chapters then
    width, part = CHAPTERS_WIDTH, 0.3
  end
  return math.min(width, math.floor(total * part))
end

---Of the window on the right
function View:right_width(total)
  return self.chat and math.min(CHAT_WIDTH, math.floor(total * 0.3)) or math.min(MAP_WIDTH, math.floor(total * 0.25))
end

---Gives the file list and the map their width, and both halves the same of the rest
function View:size_files()
  local total = 0
  for _, name in ipairs(self:parts()) do
    total = total + ((name == "commits" or name == "ask") and 0 or api.nvim_win_get_width(self.win[name]))
  end
  self:keep_sizes(function()
    local width = self:files_width(total)
    api.nvim_win_set_width(self.win.files, width)
    local right = self:right()
    if right then
      api.nvim_win_set_width(right, self:right_width(total))
      width = width + self:right_width(total)
    end
    if self.win.old then
      api.nvim_win_set_width(self.win.old, math.floor((total - width) / 2))
    end
  end)
end

local function options(win, buf, extra)
  api.nvim_win_set_buf(win, buf)
  local defaults = {
    number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", foldenable = false, wrap = false,
    list = false, spell = false, cursorline = true, cursorlineopt = "line", colorcolumn = "", conceallevel = 0,
    winbar = TITLE,
    fillchars = FILLCHARS:format("─"), statuscolumn = "",
  }
  for name, value in pairs(vim.tbl_extend("force", defaults, extra)) do
    vim.wo[win][0][name] = value -- only while the review's buffer is in the window
  end
end

---@param total integer columns of the whole review
function View:open_right(total)
  local name = self.map and "map" or "chat"
  self.win[name] = api.nvim_open_win(self.buf[name], false, { split = "right", win = self.win.new, width = self:right_width(total) })
  options(self.win[name], self.buf[name], {
    winfixwidth = true, scrolloff = name == "chat" and 0 or vim.go.scrolloff, cursorline = name == "map",
  })
  vim.b[self.buf[name]].winbuf_host = self.win.new
  if name == "chat" then
    local height = math.min(ASK_ROWS, math.floor(api.nvim_win_get_height(self.win.chat) / 3))
    self.win.ask = api.nvim_open_win(self.buf.ask, false, { split = "below", win = self.win.chat, height = height })
    options(self.win.ask, self.buf.ask, { winfixwidth = true, winfixheight = true, wrap = true, linebreak = true, cursorline = false })
    api.nvim_win_set_height(self.win.ask, height)
    vim.b[self.buf.ask].winbuf_host = self.win.new
  end
end

---Closes some of the review's windows
---@param names string[]
function View:drop(names)
  for _, name in ipairs(names) do
    if self.win[name] and api.nvim_win_is_valid(self.win[name]) then
      api.nvim_win_close(self.win[name], true)
    end
    self.win[name] = nil
  end
end

---Opens or closes the code map on the right
---@param on boolean
function View:show_map(on)
  if self.map ~= on then
    self:show_right(on and "map" or nil)
  end
end

---@param name "map"|"chat"|nil what is on the right of the code; nil: nothing
function View:show_right(name)
  self.map, self.chat = name == "map", name == "chat"
  if self:complete() then
    local leftcol = api.nvim_win_call(self.win.new, vim.fn.winsaveview).leftcol
    self:keep_sizes(function()
      local win, before = self:right()
      local total = api.nvim_win_get_width(self.win.new) + (win and api.nvim_win_get_width(win) or 0)
      if before then
        local current = api.nvim_get_current_win()
        if current == win or current == self.win.ask then
          api.nvim_set_current_win(self.win.new)
        end
        self:drop({ "ask", before, unpack(SEAMS) })
      end
      if name then
        self:open_right(total)
      end
    end)
    self.seams = nil
    self:color_frame()
    self:size_files()
    for _, name in ipairs({ "old", "new" }) do -- they were narrow for a moment, and nvim scrolls the code sideways then
      if self.win[name] then
        api.nvim_win_call(self.win[name], function()
          vim.fn.winrestview({ leftcol = leftcol })
        end)
      end
    end
    self:place_divider()
    self:render_files()
    self:render()
    if self.chat then
      self:render_chat()
      self:end_of_chat(true)
    end
  end
end

---Sorts the list and the code by chapters, or not anymore. Takes effect with the next show()
---@param sorted table? see chapters.sort
function View:set_chapters(sorted)
  local switched = (self.chapters == nil) ~= (sorted == nil)
  self.chapters = sorted
  if switched and self:on_screen() then
    self:size_files()
    self:place_divider()
  end
end

---Puts the title of each chapter above its first file
function View:place_chapters()
  local above = {}
  for i, chapter in ipairs(self.chapters and self.chapters.list or {}) do
    local first = vim.iter(chapter.files):find(function(file)
      return vim.tbl_contains(self.visible, file)
    end)
    if first then
      above[first] = { { kind = "chapter", file = first, title_of_chapter = true, text = ("%d %s%s"):format(i, chapter.title, chapter.skim and " (skim)" or "") } }
      for _, part in ipairs(threads.wrap(chapter.why, self:comment_width())) do
        table.insert(above[first], { kind = "chapter", file = first, text = part })
      end
      table.insert(above[first], { kind = "blank", file = first })
    end
  end
  if next(above) then
    self.all = vim.iter(self.all):map(function(row)
      local with = row.kind == "header" and vim.list_slice(above[row.file] or {}) or {}
      return vim.list_extend(with, { row })
    end):flatten():totable()
  end
end

---Highlights the file under the cursor of the code in the list.
function View:show_current()
  if self.map then
    self:show_map_line()
  end
  local buf = self.buf.files
  if self.current_mark then
    api.nvim_buf_del_extmark(buf, ns, self.current_mark)
    self.current_mark = nil
  end
  if not self.current and self.win.files and api.nvim_get_current_win() ~= self.win.files then
    api.nvim_win_set_cursor(self.win.files, { 1, 0 }) -- its line looks marked too
  end
  for lnum, item in pairs(self.items) do
    local inside = item.closed and item.chapter and vim.tbl_contains(item.chapter.files, self.current)
    if self.current and (item.file == self.current or inside) then
      self.current_mark = api.nvim_buf_set_extmark(buf, ns, lnum - 1, 0, { line_hl_group = "ReviewCurrent" })
      if self.win.files and api.nvim_get_current_win() ~= self.win.files then
        api.nvim_win_set_cursor(self.win.files, { lnum, 0 })
      end
    end
  end
end

---Neovim draws the lines between the windows through the row of files too. This puts a window of one
---character on each of these places, with what the row has there.
function View:fill_seams(cells, first)
  local seams = {}
  for i, name in ipairs(self:parts()) do -- the box is not there, so the last one is the one on the right
    if name == (select(2, self:right()) or "new") then
      break
    end
    local info = vim.fn.getwininfo(self.win[name])[1]
    seams[i] = { info.winrow - 1, info.wincol - 1 + info.width, cells[info.wincol + info.width - first + 1] }
  end
  if vim.deep_equal(seams, self.seams) then
    return
  end
  self.seams = seams
  vim.schedule(function() -- not while drawing
    if not self:on_screen() or self.seams ~= seams then
      return
    end
    for i, seam in ipairs(seams) do
      local name, cell = "seam" .. i, seam[3] or { " ", "WinBufFill" }
      if not self.buf[name] then
        self.buf[name] = api.nvim_create_buf(false, true)
        vim.bo[self.buf[name]].bufhidden = "hide"
      end
      api.nvim_buf_set_lines(self.buf[name], 0, -1, false, { cell[1] })
      api.nvim_buf_set_extmark(self.buf[name], ns, 0, 0, { end_col = #cell[1], hl_group = cell[2] })
      local config = {
        relative = "editor", row = seam[1], col = seam[2], width = 1, height = 1, focusable = false, zindex = 2,
        style = "minimal", border = "none",
      }
      if self.win[name] and api.nvim_win_is_valid(self.win[name]) then
        api.nvim_win_set_config(self.win[name], config)
      else
        config.noautocmd = true
        self.win[name] = api.nvim_open_win(self.buf[name], false, config)
        vim.wo[self.win[name]][0].winhighlight = "NormalFloat:Normal"
      end
    end
  end)
end

function View:close_seams()
  self.seams = nil
  vim.schedule(function() -- not while drawing
    for _, name in ipairs(SEAMS) do
      if not self.seams and self.win[name] and api.nvim_win_is_valid(self.win[name]) then
        api.nvim_win_close(self.win[name], true)
        self.win[name] = nil
      end
    end
  end)
end

---Neovim draws the line between the halves in every row, so it would cut the line above a file in two.
---This puts a window of one column on top of it.
function View:place_divider()
  if self.one_column or not self:on_screen() then
    return
  end
  local info = vim.fn.getwininfo(self.win.old)[1]
  local config = {
    relative = "editor", row = info.winrow - 1 + info.winbar, col = info.wincol - 1 + info.width,
    width = 1, height = math.max(1, info.height), focusable = false, zindex = 1, style = "minimal", border = "none",
  }
  if self.win.divider and api.nvim_win_is_valid(self.win.divider) then
    api.nvim_win_set_config(self.win.divider, config)
  else
    config.noautocmd = true
    self.win.divider = api.nvim_open_win(self.buf.divider, false, config)
    vim.wo[self.win.divider][0].winhighlight = "NormalFloat:ReviewBorder"
  end
  if api.nvim_buf_line_count(self.buf.divider) < config.height then
    set_lines(self.buf.divider, vim.split(("\n"):rep(config.height), "\n"))
  end
end

-- Commits ------------------------------------------------------------------------

---@param list { short: string, title: string }[] newest first
---@param seen integer? the user has reviewed this one and those after it in the list
function View:set_commits(list, seen)
  self.commits = list
  self.seen = seen and seen > 1 and seen or nil -- a word on all of them would say nothing
  self:set_picked(nil)
  self:show_box(self.box)
end

---@param picked { [1]: integer, [2]: integer }? nil: all
function View:set_picked(picked)
  local buf, lines = self.buf.commits, {}
  local first, last = unpack(picked or { 1, #self.commits })
  for i, commit in ipairs(self.commits) do
    lines[i] = (" %s %s  %s"):format(i >= first and i <= last and "✓" or " ", commit.short, commit.title)
  end
  set_lines(buf, lines)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for i, commit in ipairs(self.commits) do
    local on = i >= first and i <= last
    local from = #(on and " ✓ " or "   ")
    if on then
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = from, hl_group = "ReviewGreen" })
    end
    api.nvim_buf_set_extmark(buf, ns, i - 1, from, { end_col = on and from + #commit.short or #lines[i], hl_group = "ReviewMuted" })
    if self.seen and i >= self.seen then
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { virt_text = { { "· seen", "ReviewMuted" } } })
    end
  end
  if self.win.commits and picked then
    api.nvim_win_set_cursor(self.win.commits, { math.max(first, math.min(last, api.nvim_win_get_cursor(self.win.commits)[1])), 0 })
  end
end

---@param on boolean
function View:show_box(on)
  self.box = on
  if not self:complete() or (self.win.commits ~= nil) == (on and #self.commits > 0) then
    return self.win.commits and self:size_box()
  end
  local host, current = self.win.new, nil
  for _, name in ipairs({ "files", "old", "map", "chat", "ask" }) do
    current = self.win[name] == api.nvim_get_current_win() and name or current
  end
  self:save_position()
  self.saved.force = true
  self:detach()
  self:attach(host)
  if current then
    api.nvim_set_current_win(self.win[current])
  end
end

function View:size_box()
  local win = self.win.commits
  local height = api.nvim_win_get_height(win) + api.nvim_win_get_height(self.win.new)
  -- With one row for the line at the top
  api.nvim_win_set_height(win, 1 + math.max(1, math.min(#self.commits, BOX_ROWS, math.floor(height / 4))))
end

function View:enter_code()
  api.nvim_set_current_win(self.win.new)
end

-- Rendering and moving ---------------------------------------------------------

---Whether the review is in a window of the current tab page
function View:on_screen()
  return self:complete() and api.nvim_win_get_tabpage(self.win.new) == api.nvim_get_current_tabpage()
end

---Remembers the position, for when the review is shown again
function View:save_position()
  if self.win.files and api.nvim_win_is_valid(self.win.new) and api.nvim_win_get_buf(self.win.new) == self.buf.new then
    self.saved = api.nvim_win_call(self.win.new, vim.fn.winsaveview)
  end
end

---Puts the code on a row. `top` is the first visible row, but 'scrolloff' keeps its distance.
function View:go(lnum, top, col)
  lnum = math.max(1, math.min(lnum, #self.rows))
  if not self.win.files then
    self.saved = { lnum = lnum, topline = top, col = col or 0, force = true }
    return
  end
  local before = vim.fn.getwininfo(self.win.new)[1]
  local current, other = self.win.new, self.win.old
  if other and api.nvim_get_current_win() == other then
    current, other = other, current
  end
  if other and vim.wo[current].virtualedit == "all" then -- a running animation has set 'scrolloff' to 0 in this half only
    vim.wo[current].scrolloff = vim.wo[other].scrolloff
  end
  local saved = api.nvim_win_call(self.win.new, function()
    vim.fn.winrestview({ lnum = lnum, col = col or 0, topline = top })
    vim.fn.line("w0") -- applies 'scrolloff' now; done later, 'scrollbind' would move the other half once more
    return vim.fn.winsaveview()
  end)
  if self.win.old then
    api.nvim_win_call(self.win.old, function()
      vim.fn.winrestview({ lnum = saved.lnum, col = saved.col, topline = saved.topline })
    end)
  end
  if math.abs(saved.topline - before.topline) >= before.height then
    self:animate(false) -- until WinScrolled: a long way takes too long to scroll
  end
  self:track(lnum)
  self.went = { lnum = lnum, at = vim.uv.now() }
  self:save_position()
end

---Turns LazyVim's animated scrolling (snacks.nvim) on or off in the code.
function View:animate(on)
  self.no_animation = not on
  for _, side in ipairs({ "old", "new" }) do
    vim.b[self.buf[side]].snacks_scroll = on
    if on then
      -- Off made it forget the position, and it would not animate the next jump. This makes it look again.
      pcall(api.nvim_exec_autocmds, "TextChanged", { group = "snacks_scroll", buffer = self.buf[side] })
    elseif self.win[side] and vim.wo[self.win[side]].virtualedit == "all" then
      vim.wo[self.win[side]].virtualedit = vim.go.virtualedit -- turned off on its way, it does not put this back
    end
  end
end

---Notes which file a row is in, for the title and the file list.
function View:track(lnum)
  local file = self.rows[lnum] and self.rows[lnum].file
  if file ~= self.current then
    self.current = file
    self:show_current()
    api.nvim__redraw({ winbar = true })
  elseif self.map then
    self:show_map_line()
  end
end

---Tracks the file under the cursor. Animated scrolling moves the cursor through everything on the way:
---then this waits for the end, or the title and the file list would flicker.
function View:follow_cursor()
  local win = api.nvim_get_current_win()
  if not self:on_screen() or (win ~= self.win.old and win ~= self.win.new) then
    return
  elseif vim.wo[win].virtualedit ~= "all" or vim.go.virtualedit == "all" then -- snacks.nvim sets it meanwhile
    return self:track(api.nvim_win_get_cursor(win)[1])
  elseif not self.waiting then
    self.waiting = true
    vim.defer_fn(function()
      self.waiting = false
      self:follow_cursor()
    end, 30)
  end
end

---Reads the files one by one in the background, or the first toggle_real_code() would have to wait for all of them
function View:read_ahead(files, i)
  vim.defer_fn(function()
    if files[i] and self.files == files and not self.closed then
      real_code.has_code(files[i], self:changed(files[i]))
      self:read_ahead(files, i + 1)
    elseif self.files == files and not self.closed and self.on_read then
      self.on_read()
    end
  end, 10)
end

---Shows other files, or a message while there are none; the cursor stays on the same line of code.
function View:show(files, message)
  if files ~= self.files and not self.whole then
    self:read_ahead(files, 1)
  end
  self.files, self.message, self.map_items = files, message, nil
  self:find_same()
  self:find_risks()
  self:render_files()
  self:render()
end

---@param list table[] see threads.lua
function View:set_threads(list)
  self.threads = list
  for path in pairs(self:open_threads()) do
    if self.folded[path] == "auto" then -- true: closed by the user, stays closed
      self.folded[path] = false
    end
  end
  self:render_files()
  if #self.files > 0 then
    self:render()
  end
end

---Resolved threads are one line, until Enter opens them.
function View:is_closed(thread)
  local closed = self.closed_threads[thread.id]
  if closed == nil then
    return thread.resolved == true
  end
  return closed
end

function View:comment_width()
  return math.max(20, (self.win.files and api.nvim_win_get_width(self.win.new) or 80) - self:numbers_width() - 2)
end

---The lines of a change that are closed to one row for each kind: comments, and imports if only real code is asked for
---@return { what: string, opens: string, old: table<integer, true>, new: table<integer, true> }[]? parts `all`: there is nothing else in the change
function View:hidden_lines(file, change)
  local parts = (self.real_code or vim.g.review_hide_comments == true) and only_comments.lines(file, change, self.real_code)
  if not parts then
    return
  end
  local out = {}
  for _, part in ipairs(parts) do
    local name = (self.real_code and REAL or "") .. part.what .. " " .. change.key
    if not self:is_opened(file, name) then
      table.insert(out, { what = part.what, opens = name, old = part.old, new = part.new })
    end
  end
  out.all = parts.all and #out == #parts
  return #out > 0 and out or nil
end

local closes = { fold_tests = "tests ", hide_comments = "comments " } -- setting -> how its names in `opened` start

---Forgets what the user has opened of the things that a setting closes
---@param name string the setting
function View:close_again(name)
  for _, file in ipairs(self.files) do
    if name == "fold_tests" and tests.is_file(file.path) and not file.reviewed then
      self.folded[file.path] = nil
    end
    local opened = self.opened[file.path]
    for what in pairs(type(opened) == "table" and opened or {}) do
      if closes[name] and vim.startswith(what, closes[name]) then
        opened[what] = nil
      end
    end
  end
end

---Whether the user has opened something that would be closed
---@param name string see `opens` in rows.build
function View:is_opened(file, name)
  local opened = self.opened[file.path]
  return opened == true or opened ~= nil and opened[name] == true
end

---@param before table? the row to stay on, if not the one under the cursor
function View:render(before)
  self:save_position()
  local view = self.saved or { lnum = 1, topline = 1, col = 0 }
  local at_top = not before and view.lnum == 1 and view.topline == 1 -- stays there, also if comments come above the first file
  before = before or self.rows[view.lnum]
  local file = before and before.file
  local closest = file and self:closest(file)
  if closest and closest.path ~= file.path and vim.iter(self.files):any(function(f)
    return f.path == file.path
  end) then -- it is hidden now
    before, at_top = { kind = "header", file = closest }, false
    self.only = closest.path
  end
  local at, width = threads.index(self.threads, self.files), self:comment_width()
  self.wrapped = width
  self.all = rows.build(self.visible, self.unfolded, self.folded, function(...)
    return vim.iter(at(...)):map(function(thread)
      return threads.rows(thread, width, self:is_closed(thread))
    end):flatten():totable()
  end, self.one_column, self.ignore_space, {
    changes = function(file)
      return self:changes(file)
    end,
    marked = function(file, change)
      return file.marked and file.marked[change.key] and not self:is_opened(file, change.key)
    end,
    same = function(file, change)
      local list = self:same_as(file, change.key)
      return list and #list
    end,
    open = function(file, change)
      return not (file.marked and file.marked[change.key]) and self:is_to_read(file, change)
    end,
    hidden = function(file, change)
      return self:hidden_lines(file, change)
    end,
    tests = function(file, change)
      local module = (self.real_code or vim.g.review_fold_tests == true) and tests.module(file, change)
      local name = module and (self.real_code and REAL or "") .. "tests " .. module
      return name and not self:is_opened(file, name) and name or nil
    end,
  })
  if self.message then
    self.all = { { kind = "note", text = "  " .. self.message:gsub("\n", " ") } }
  elseif #self.visible == 0 and #self.files > 0 then
    local left_out = vim.iter(self.files):any(function(file)
      return not (self.hide_reviewed and file.reviewed)
    end)
    local text = left_out and "  No real code left: only tests, docs, imports or comments (%s shows them)" or "  All files are reviewed and hidden (%s shows them)"
    table.insert(self.all, { kind = "note", text = text:format(require("better-review.keys").show(left_out and "toggle_real_code" or "toggle_reviewed_files")) })
  end
  local count = {}
  for _, thread in ipairs(self.threads) do
    count[thread.path or ""] = (count[thread.path or ""] or 0) + 1
  end
  for _, row in ipairs(self.all) do
    if row.closed then
      row.comments = count[row.file.path]
    end
  end
  self:place_chapters()
  self:place_risks()
  self:fill()
  local lnum = not at_top and before and (before.file or before.thread) and rows.find(self.rows, before) or 1
  self:go(lnum, math.max(1, lnum - (view.lnum - view.topline)), view.col)
end

---The one file that is shown, and which one it is; nothing in the long scroll
---@return table? file
---@return integer? index
function View:only_file()
  if not self.one_file or #self.visible == 0 then
    return
  end
  for i, file in ipairs(self.visible) do
    if file.path == self.only then
      return file, i
    end
  end
  return self.visible[1], 1 -- also if the picked commits do not have it
end

---Puts the rows into the buffers: all, or those of one file. What is above the first file belongs to that one.
function View:fill()
  local only = self:only_file()
  self.rows, self.offset = self.all, 0
  if only then
    self.rows = {}
    for i, row in ipairs(self.all) do
      if (row.file or self.visible[1]) == only then
        self.offset = #self.rows == 0 and i - 1 or self.offset
        table.insert(self.rows, row)
      end
    end
  end
  self.spans = threads.spans(self.rows, function(thread)
    return self:is_closed(thread)
  end, self.one_column)
  for _, side in ipairs({ "old", "new" }) do
    set_lines(self.buf[side], vim.tbl_map(function(row)
      return rows.text(row, side_of(self, self.buf[side], row))
    end, self.rows))
  end
  self.current = nil
end

---Goes to one of all rows, see go(). If only one file is shown and it is another one, that is shown now.
---@param i integer in self.all
---@param mark boolean? Ctrl-o comes back from there; from another file it always does
function View:reach(i, top, col, mark)
  local file, only = self.all[i].file or self.visible[1], self:only_file()
  if only and file ~= only then
    if api.nvim_get_mode().mode:find("^[vV\22]") then
      vim.cmd("normal! \27") -- its lines are gone
    end
    local view = api.nvim_win_call(self.win.new, vim.fn.winsaveview)
    table.insert(self.back, { row = self.rows[view.lnum], above = view.lnum - view.topline, col = view.col,
      win = api.nvim_get_current_win(), jumps = vim.fn.getjumplist()[2] })
    self.only = file.path
    self:fill()
  elseif mark then
    vim.cmd("normal! m'")
  end
  self:go(i - self.offset, math.max(1, top - self.offset), col)
end

---Ctrl-o. Vim's own jumps are line numbers, which do not know that another file was shown.
function View:go_back()
  local last = self.back[#self.back]
  local newer = last and last.win == api.nvim_get_current_win() and vim.fn.getjumplist()[2] > last.jumps
  if not last or newer or vim.v.count > 1 then
    return api.nvim_feedkeys(vim.v.count1 .. vim.keycode("<C-o>"), "n", false)
  end
  self.back[#self.back] = nil
  self:return_to(last)
end

---@param last { row: table, above: integer, col: integer } above: how many rows of the window are above it
function View:return_to(last)
  local file = last.row.file and vim.iter(self.files):find(function(f)
    return f.path == last.row.file.path
  end)
  if file and self:is_hidden(file) then
    self:reveal(file)
    self:render()
  end
  local i = rows.find(self.all, last.row) or 1
  self.only = (self.all[i].file or self.visible[1] or {}).path
  self:fill()
  self:go(i - self.offset, math.max(1, i - self.offset - last.above), last.col)
end

local FOLDS = { "folded", "opened", "revealed" }

---Where the user is and what is open of these files, for recall()
function View:remember(files)
  self:save_position()
  local at, paths = self.saved, {}
  for _, file in ipairs(files) do
    paths[file.path] = {}
    for _, name in ipairs(FOLDS) do
      paths[file.path][name] = vim.deepcopy(self[name][file.path])
    end
  end
  return { row = self.rows[at.lnum], above = at.lnum - at.topline, col = at.col, win = api.nvim_get_current_win(), cursor = api.nvim_win_get_cursor(0), paths = paths }
end

---Opens and closes the files as they were, and goes back there
function View:recall(step)
  for path, was in pairs(step.paths) do
    for _, name in ipairs(FOLDS) do
      self[name][path] = was[name]
    end
  end
  self:render_files()
  self:render()
  if api.nvim_win_is_valid(step.win) then
    api.nvim_set_current_win(step.win)
  end
  self:return_to(step)
  if self:in_list() and step.win == api.nvim_get_current_win() then
    api.nvim_win_set_cursor(0, { math.min(step.cursor[1], api.nvim_buf_line_count(0)), step.cursor[2] })
  end
end

---Switches between one file and all of them in one long scroll. The cursor stays on its line.
function View:toggle_one_file()
  self:save_position()
  local row = self.rows[self.saved.lnum]
  self.one_file, self.only, self.back = not self.one_file, row.file and row.file.path, {}
  self:show_titles()
  self:render(row)
end

---Whether the cursor is in the file list, the map or the chat
function View:in_list()
  local win = api.nvim_get_current_win()
  return win == self.win.files or win == self.win.map or win == self.win.chat or win == self.win.ask
end

---The row under the cursor and which half it is in, see rows.side for one column; nothing in the file list.
---@return table? row
---@return "old"|"new"|"both"|nil side
function View:row()
  local win = api.nvim_get_current_win()
  if not self:in_list() and win ~= self.win.commits then
    local row = self.rows[api.nvim_win_get_cursor(win)[1]]
    return row, side_of(self, api.nvim_win_get_buf(win), row)
  end
end

local function is_header(list, i)
  return list[i].kind == "header"
end

local function is_to_review(list, i)
  return list[i].kind == "header" and not list[i].file.reviewed
end

local function is_change(list, i)
  if vim.startswith(list[i].opens or "", REAL) then -- closed tests, and the user wants only real code
    return false
  end
  local before = i - 1
  while list[before] and list[before].kind == "comment" do
    before = before - 1
  end
  return list[i].change and not (list[before] and list[before].change and list[before].key == list[i].key)
end

local function is_comment(list, i)
  return list[i].thread and not (list[i - 1] and list[i - 1].thread == list[i].thread)
end

---One that is not reviewed yet
local function is_open_change(list, i)
  local file = list[i].file
  return is_change(list, i) and not file.reviewed and not (file.marked and file.marked[list[i].key])
end

local function is_warning(list, i)
  return list[i].risk
end

local jumps = { file = is_header, to_review = is_to_review, change = is_change, open_change = is_open_change, comment = is_comment, warning = is_warning }
local hidden = { comment = "comments", warning = "risks" } -- where a closed row says how many are in it

---Like reach(), and shows the change a third down the screen: with the code above it, and room for what is below
function View:reach_change(i, mark)
  self:reach(i, math.max(1, i - math.floor(api.nvim_win_get_height(self.win.new) / 3)), nil, mark)
end

---@param what "file"|"to_review"|"change"|"open_change"|"comment"|"warning"
---@param step 1|-1
function View:jump(what, step)
  local matches = jumps[what]
  local lnum = api.nvim_win_get_cursor(self.win.new)[1]
  -- shortcut: snacks.nvim's default of 200 ms; ask it once someone sets a longer animation
  if self.went and vim.uv.now() - self.went.at < 250 and vim.wo[self.win.new].virtualedit == "all" then
    lnum = self.went.lnum -- the animation (it sets 'virtualedit') is still on its way there
  end
  lnum = lnum + self.offset
  for _ = 1, vim.v.count1 do
    local i, again = lnum, what ~= "warning" -- those go on at the other end, once
    repeat
      if hidden[what] and self.all[i][hidden[what]] and (step == 1 or i ~= lnum) then -- in a closed file or change
        local count = #self.all
        if self.all[i].kind == "closed" then
          self:open_closed(self.all[i])
        else
          self.folded[self.all[i].file.path] = false
          self:render()
        end
        i = step == 1 and i - 1 or i + #self.all - count + 1 -- before and behind what is there now
      end
      i = i + step
      if not self.all[i] and not again then
        i, again = step == 1 and 1 or #self.all, true
      end
    until not self.all[i] or matches(self.all, i)
    lnum = self.all[i] and i or lnum
  end
  local mark = not self:in_list()
  if matches == is_change or matches == is_open_change then
    return self:reach_change(lnum, mark)
  end
  local top = hidden[what] and math.max(1, lnum - 5) or lnum -- it needs the code above it
  self:reach(lnum, top, nil, mark)
end

---From wherever the cursor is, also from another file while only one is shown
function View:go_to_first_unreviewed()
  for i in ipairs(self.all) do
    if is_to_review(self.all, i) then
      return self:reach(i, i, nil, not self:in_list())
    end
  end
end

---Shows the lines of a "lines hidden" row from the next render() on
function View:unfold(row)
  local shown = self.unfolded[row.file.path] or {}
  for line = row.from, row.to do
    shown[line] = true
  end
  self.unfolded[row.file.path] = shown
end

---The file under the cursor, in the code or in the file list
function View:file()
  local row = self:row()
  local item = api.nvim_get_current_win() == self.win.files and self.items[api.nvim_win_get_cursor(0)[1]] -- a line of the map is not a whole file
  return row and row.file or item and item.file or nil
end

---All files in the folder under the cursor in the file list, also in the folders in it, or in the chapter; those that are
---reviewed and hidden too, but not those without real code while they are hidden
---@return table[] files none if there is no folder
---@return string? which "in src/"
function View:folder()
  local item = api.nvim_get_current_win() == self.win.files and self.items[api.nvim_win_get_cursor(0)[1]]
  if item and item.chapter then
    return vim.tbl_filter(function(file)
      return not self:is_left_out(file)
    end, item.chapter.files), ('in "%s"'):format(item.chapter.title)
  end
  local dir = item and item.dir or nil
  return dir and vim.tbl_filter(function(file)
    return vim.startswith(file.path, dir .. "/") and not self:is_left_out(file)
  end, item.within and item.within.files or self.files) or {}, dir and ("in %s/"):format(dir)
end

---All files of the same type as the one whose name is under the cursor, in the code or in the file list, but not those that are left out
---@return table[]? files nil if there is no name of a file
---@return string? type its ending like ".md", or the whole name if it has none
function View:same_type()
  local row, file = self:row(), self:file()
  if not file or row and row.kind ~= "header" then
    return
  end
  local function type_of(one)
    local name = vim.fs.basename(one.path)
    return name:match("%.[^.]+$") or name
  end
  return vim.tbl_filter(function(other)
    return type_of(other) == type_of(file) and not self:is_left_out(other)
  end, self.files), type_of(file)
end

---Goes to the line above a file that is shown
---@param mark boolean? see reach()
function View:go_to_file(file, mark)
  for lnum, row in ipairs(self.all) do
    if row.kind == "header" and row.file == file then
      local top = lnum
      while self.all[top - 1] and self.all[top - 1].file == file do -- the title of its chapter
        top = top - 1
      end
      return self:reach(lnum, top, nil, mark)
    end
  end
end

---After the cursor has moved in the file list: the code shows the file under it. Ctrl-o in the code goes back to where
---it was before all that.
function View:preview()
  local lnum = api.nvim_win_get_cursor(0)[1]
  if api.nvim_get_current_win() ~= self.win.files or lnum == self.list_line then
    return
  end
  self.list_line = lnum
  local file = self.items[lnum] and self.items[lnum].file
  if not file or file == self.current then
    return
  end
  local steps = #self.back
  if not self.previewing and not self.one_file then
    for _, side in ipairs({ "old", "new" }) do
      if self.win[side] then
        api.nvim_win_call(self.win[side], function() vim.cmd("normal! m'") end)
      end
    end
  end
  self:go_to_file(file)
  if self.previewing then
    self.back[steps + 1] = nil
  end
  self.previewing = true
end

---After files were marked as reviewed, or not anymore: folds or unfolds them, and goes on to the next one to review.
---@param files table[] at least one, all marked or all not
---@param here table? the file to go on from, else the last of them
function View:marked(files, here)
  local open = self:open_threads()
  for _, file in ipairs(files) do
    self.opened[file.path] = file.reviewed or nil
    if not file.reviewed then
      self.folded[file.path] = false
    elseif not open[file.path] then -- else there is still something to do in it
      self.folded[file.path] = "auto"
    end
  end
  self:render()
  if not files[1].reviewed then
    return
  end
  local file = here or files[#files]
  local hidden = vim.iter(files):all(function(one)
    return self:is_hidden(one, open)
  end)
  local first, following, passed
  for _, other in ipairs(self.files) do
    passed = passed or other == file
    if not other.reviewed and not self:is_hidden(other, open) then
      first = first or other
      following = following or passed and other or nil
    end
  end
  local target = following or hidden and first or nil
  if api.nvim_get_current_win() ~= self.win.files then
    return target and self:go_to_file(target, true)
  end
  for lnum, item in pairs(hidden and self.items or {}) do -- the line under the cursor is gone
    if target and item.file == target then
      api.nvim_win_set_cursor(0, { lnum, 0 })
    end
  end
end

---Shows the lines that are closed to one row. A reviewed change stays reviewed.
---@param row table of the kind "closed"
function View:open_closed(row)
  local path = row.file.path
  self.opened[path] = self.opened[path] or {}
  self.opened[path][row.opens] = true
  self:render()
end

---The line of the map under the cursor
---@return table? nil if the cursor is somewhere else
function View:map_item()
  if api.nvim_get_current_win() == self.win.map then
    return self.map_rows[api.nvim_win_get_cursor(0)[1]] or {}
  end
end

---After single changes were marked as reviewed, or not anymore: folds or opens them, and goes on to the next one to review.
---@param list { file: table, keys: table<string, true> }[]
---@param here table the file under the cursor
---@param marked boolean
function View:marked_changes(list, here, marked)
  local open = self:open_threads()
  for _, one in ipairs(list) do
    local file, path = one.file, one.file.path
    self.opened[path] = type(self.opened[path]) == "table" and self.opened[path] or {} -- true: all were open
    for key in pairs(one.keys) do
      self.opened[path][key] = nil
    end
    if marked and file.reviewed and not open[path] then
      self.folded[path] = "auto"
    elseif not marked and (file == here or self.folded[path] == "auto" and not tests.starts_closed(file)) then
      self.folded[path] = false
    end
  end
  self:render()
  if not marked or self:in_list() then
    return
  end
  for i = api.nvim_win_get_cursor(self.win.new)[1] + self.offset, #self.all do
    if is_open_change(self.all, i) then
      return self:reach_change(i, true)
    end
  end
end

---The place of a comment on some rows in one column. It belongs to the half of the last line; the first
---line may only be in the other one.
function View:commented_rows(first, last)
  local lines = {}
  for lnum = first, last do
    local row = self.rows[lnum]
    if row.kind == "line" and (not lines[1] or lines[1].file == row.file) then
      table.insert(lines, row)
    end
  end
  if #lines == 0 then
    return
  end
  local file, side = lines[1].file, rows.side(lines[#lines])
  local place = { file = file, side = side, line = lines[#lines][side] }
  for _, row in ipairs(lines) do
    place.from = place.from or row[side]
  end
  if not lines[1][side] then
    local other = side == "old" and "new" or "old"
    local line = lines[1][other]
    place.first = { side = other, line = line, text = file[other .. "_lines"][line] }
  end
  return place
end

---Closes the file under the cursor to its first line, or opens it
function View:toggle_fold()
  if self:map_item() then
    return self:toggle_ways()
  end
  local file = self:file()
  if file then
    self.opened[file.path] = file.reviewed or self.opened[file.path]
    self.folded[file.path] = not self.folded[file.path]
    self:render()
  end
end

---What a new comment is about: the selected lines, or the one under the cursor. On the name of a file: only `file`, it is about all of it.
---@return { thread: table?, note: table?, file: table?, side: string?, line: integer?, from: integer?, first: table? }? first: see threads.lua
function View:commented()
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  if api.nvim_get_mode().mode:find("^[vV\22]") then
    vim.cmd("normal! \27")
  else
    first = last
  end
  first, last = math.min(first, last), math.max(first, last)
  local row, side = self:row()
  if first == last and row and row.thread then
    return { thread = row.thread, note = row.note }
  elseif not row or first == last and row.kind == "header" then
    local file = self:file()
    return file and { file = file }
  end
  if self.one_column then
    return self:commented_rows(first, last)
  end
  for _, half in ipairs({ side, side == "old" and "new" or "old" }) do -- the other one if this has nothing here
    local place
    for lnum = first, last do
      local r = self.rows[lnum]
      if r.kind == "line" and r[half] and (not place or place.file == r.file) then
        place = place or { file = r.file, side = half, from = r[half] }
        place.line = r[half]
      end
    end
    if place then
      return place
    end
  end
end

---Enter. In the code: shows all of the file or only its changes; on hidden lines, shows just those.
---On the name of a file that starts closed (reviewed, generated): opens and closes it.
---In the file list: goes to the file, or opens and closes the folder.
function View:toggle()
  if api.nvim_get_current_win() == self.win.chat then
    return self:open_from_chat()
  end
  local row = self:row()
  if row and row.thread then
    self.closed_threads[row.thread.id] = not self:is_closed(row.thread)
    return self:render()
  end
  if row and row.spot then
    return require("better-review.description").float(("**%s**\n\n%s\n\nClaude's guess, it can be wrong. Only you see it."):format(row.spot.text, row.spot.why),
      ("%s:%d"):format(row.file.path, row.spot.line), "close")
  elseif row and row.kind == "closed" then
    return self:open_closed(row)
  elseif row and row.file then
    local path = row.file.path
    if self.folded[path] then
      self.folded[path] = false
      self.opened[path] = row.file.reviewed or self.opened[path]
    elseif row.kind == "header" and (row.file.reviewed or tests.starts_closed(row.file)) then
      self.folded[path] = true -- as it was before Enter
    elseif row.kind == "gap" then
      self:unfold(row)
    else
      local hides = vim.iter(self.rows):any(function(r)
        return r.kind == "gap" and r.file == row.file
      end)
      self.unfolded[path] = hides or nil
    end
    return self:render()
  end
  local item = api.nvim_get_current_win() == self.win.files and self.items[api.nvim_win_get_cursor(0)[1]]
  if item and item.risk then
    return self:go_to_risk(item.risk)
  elseif next(self:map_item() or {}) then
    return self:open_map_item(self:map_item())
  elseif item and item.chapter then
    return self:toggle_chapter(item.chapter)
  elseif item and item.dir then
    local cursor = api.nvim_win_get_cursor(0)
    local closed = item.within and self.chapter_dirs[item.within.title] or self.closed_dirs
    closed[item.dir] = not item.closed or nil
    self:render_files()
    api.nvim_win_set_cursor(0, cursor)
  elseif item and item.file then
    api.nvim_set_current_win(self.win.new)
    self:go_to_file(item.file)
  end
end

---Opens or closes a chapter in the file list; the cursor goes to its title
function View:toggle_chapter(chapter)
  local function title()
    for lnum, item in pairs(self.items) do
      if item.chapter == chapter and not item.text then
        return lnum, item.closed
      end
    end
  end
  self.closed_chapters[chapter.title] = not select(2, title())
  self:render_files()
  api.nvim_win_set_cursor(self.win.files, { title(), 0 })
end

---Draws the map again; the cursor stays on its function, type or file
function View:redraw_map(item)
  self:render_map()
  for lnum = 1, api.nvim_buf_line_count(self.buf.map) do
    local now = self.map_rows[lnum]
    if now and (now == item or now.id and now.id == item.id) then
      return api.nvim_win_set_cursor(self.win.map, { lnum, 0 })
    end
  end
end

---Gives each step of all ways in the map its own line; if some have that already, puts all back into one
function View:toggle_ways()
  local item = self:map_item()
  local opened = {}
  for _, other in ipairs(next(self.opened_ways) and {} or self.map_items or {}) do
    if other.way and #other.way > 1 then
      opened[other.id] = true
    end
  end
  self.opened_ways = opened
  self:redraw_map(item)
end

---Goes to a function, or to the first change of a file that is in none
function View:open_map_item(item)
  if item.title then
    local cursor = api.nvim_win_get_cursor(0)
    self.closed_titles[item.title] = not self.closed_titles[item.title]
    self:render_map()
    return api.nvim_win_set_cursor(0, cursor)
  end
  local fn, line = item.fn, nil
  if item.cut and not self.opened_ways[item.id] then
    self.opened_ways[item.id] = true
    return self:redraw_map(item)
  elseif fn and not fn.change then
    return self.open_function(fn)
  elseif fn and fn.deleted then
    return self:go_to_line_of(item.file, "old", fn.named)
  elseif fn then
    line = fn.change.new and fn.first or fn.change.line
  elseif item.outside[1] then
    line = math.min(item.outside[1].new, #item.file.new_lines)
  end
  if not (line and self:go_to_line(item.file.path, line, 0, item.file.new_lines[line])) then
    api.nvim_set_current_win(self.win.new)
    self:go_to_file(item.file)
  end
end

-- Windows ------------------------------------------------------------------------

local code_options = {
  statuscolumn = "%!v:lua.require'better-review.view'.numbers()", scrollbind = true, cursorbind = true,
}

---What a tick of the mouse wheel does. Without this it scrolls only the half under the mouse: 'scrollbind'
---follows the window with the cursor.
---@param key string <ScrollWheelDown> or <ScrollWheelUp>
function View:wheel(key)
  local win, current = vim.fn.getmousepos().winid, api.nvim_get_current_win()
  if self.one_column or win ~= self.win.old and win ~= self.win.new then
    return key
  end
  if current == self.win.old or current == self.win.new then
    win = current
  end
  local lines = tonumber(vim.o.mousescroll:match("ver:(%d+)")) or 3
  if lines == 0 then
    return ""
  end
  return ("<Cmd>call win_execute(%d, 'normal! %d' .. \"\\%s\")<CR>"):format(win, lines,
    key == "<ScrollWheelDown>" and "<C-e>" or "<C-y>")
end

---A click in the file list or the map does the same as Enter. Runs on release: the press has moved the cursor there.
---@param name "files"|"map"
function View:click(name)
  if api.nvim_get_mode().mode ~= "n" then
    vim.cmd("normal! \27") -- a double click or a small drag selects text
  end
  local win, items = self.win[name], name == "map" and self.map_rows or self.items
  local pos, info = vim.fn.getmousepos(), vim.fn.getwininfo(win)[1]
  local lnum = info.topline + pos.winrow - info.winbar - 1
  -- Not on the title, the edge (dragged to resize), or below the last file
  if pos.winid == win and pos.winrow > info.winbar and pos.wincol <= info.width and items[lnum] then
    api.nvim_set_current_win(win)
    api.nvim_win_set_cursor(win, { lnum, 0 })
    self:toggle()
  end
end

---Puts both halves on the same line again. 'scrollbind' keeps the distance they have, and with 'splitkeep' nvim
---moves each one on its own when its height changes (the box with the commits, a smaller terminal).
function View:align()
  local old, new = self.win.old, self.win.new
  if self.one_column or not self:on_screen() or not api.nvim_win_is_valid(old or -1) then
    return
  end
  local from, to = new, old
  if api.nvim_get_current_win() == old then
    from, to = old, new
  end
  if vim.go.virtualedit ~= "all" and (vim.wo[from].virtualedit == "all" or vim.wo[to].virtualedit == "all") then -- on its way, see follow_cursor
    if not self.aligning then
      self.aligning = true
      vim.defer_fn(function()
        self.aligning = false
        self:align()
      end, 30)
    end
    return
  end
  local view = api.nvim_win_call(from, vim.fn.winsaveview)
  if view.topline == api.nvim_win_call(to, vim.fn.winsaveview).topline then
    return
  end
  api.nvim_win_call(to, function()
    vim.fn.winrestview({ topline = view.topline, lnum = view.lnum })
  end)
  for _, win in ipairs({ old, new }) do -- 'scrollbind' still has where they were before
    vim.wo[win][0].scrollbind = false
    vim.wo[win][0].scrollbind = true
  end
end

---Sideways: both halves show the same columns. Up and down is done by 'scrollbind', see also align().
---@param scrolled table<string, table> |v:event| of WinScrolled
function View:follow_sideways(scrolled)
  if self.one_column then
    return
  end
  local from, to = self.win.old, self.win.new
  local function moved(win)
    return scrolled[tostring(win)] and scrolled[tostring(win)].leftcol ~= 0
  end
  if not moved(from) or (moved(to) and api.nvim_get_current_win() == to) then
    from, to = to, from
  end
  if not moved(from) then
    return
  end
  local leftcol = api.nvim_win_call(from, vim.fn.winsaveview).leftcol
  api.nvim_win_call(to, function()
    local view = vim.fn.winsaveview()
    if view.leftcol == leftcol then
      return
    end
    -- The cursor has to be in the shown part too, or nvim scrolls back to it
    local function width(lnum)
      return vim.fn.strdisplaywidth(vim.fn.getline(lnum))
    end
    local lnum = view.lnum
    if width(lnum) <= leftcol then -- too short to be seen: take the longest line, like nvim does
      for l = vim.fn.line("w0"), vim.fn.line("w$") do
        lnum = width(l) > width(lnum) and l or lnum
      end
    end
    local last = leftcol + api.nvim_win_get_width(0) - vim.fn.getwininfo(to)[1].textoff
    local shown = math.min(math.max(vim.fn.virtcol({ lnum, view.col + 1 }), leftcol + 1), last)
    local col = math.max(0, vim.fn.virtcol2col(0, lnum, shown) - 1)
    vim.fn.winrestview({ topline = view.topline, leftcol = leftcol, lnum = lnum, col = col, curswant = col })
  end)
end

function View:switch_window()
  local order = self:parts()
  for i, name in ipairs(order) do
    if self.win[name] == api.nvim_get_current_win() then
      return api.nvim_set_current_win(self.win[order[i % #order + 1]])
    end
  end
end

---Goes to a line of the new code if the review has it, and shows it if it is hidden.
---@param text string what the line says: its number may differ in the review
---@return boolean found
function View:go_to_line(path, line, col, text)
  local file = vim.iter(self.files):find(function(f)
    return f.path == path
  end)
  line = file and file.new_lines and require("better-review.lsp").find_line(file.new_lines, line, text)
  if not line then
    return false
  elseif self.folded[path] or self:is_hidden(file) then
    self:reveal(file)
    self.folded[path] = false
    self:render()
  end
  local function find()
    for lnum, row in ipairs(self.all) do
      if row.file == file and (row.new == line or row.kind == "gap" and row.from <= line and line <= row.to or rows.hides(row, "new", line)) then
        return lnum, row
      end
    end
  end
  local lnum, row = find()
  if not row then
    return false
  end
  while row.kind == "gap" or row.kind == "closed" do -- in closed tests there may be another one
    if row.kind == "gap" then
      self:unfold(row)
      self:render()
    else
      self:open_closed(row)
    end
    lnum, row = find()
  end
  api.nvim_set_current_win(self.win.new)
  self:reach(lnum, math.max(1, lnum - math.floor(api.nvim_win_get_height(0) / 2)), col, true) -- after render(), which moves lines
  return true
end

---Goes to a comment, and opens it and its file if they are closed
---@return boolean false if it is not shown
function View:go_to_thread(id)
  local thread = vim.iter(self.threads):find(function(t)
    return t.id == id
  end)
  if not thread then
    return false
  end
  local file = vim.iter(self.files):find(function(f)
    return f.path == thread.path
  end)
  if file then
    self:reveal(file)
    self.folded[file.path] = false
  end
  self.closed_threads[id] = false
  self:render()
  local function closed()
    return vim.iter(self.all):find(function(row)
      return row.threads and row.threads[id]
    end)
  end
  local row = closed()
  while row do -- in closed tests there may be another one
    self:open_closed(row)
    row = closed()
  end
  for lnum, row in ipairs(self.all) do
    if row.thread and row.thread.id == id then
      api.nvim_set_current_win(row.side == "old" and self.win.old or self.win.new)
      self:reach(lnum, math.max(1, lnum - 5), nil, true) -- it needs the code above it
      return true
    end
  end
  return false
end

---Goes to the place of a warning, and opens what it is in
---@return true
function View:go_to_risk(risk)
  return self:go_to_line_of(risk.file, risk.side, risk.line)
end

---Goes to a line that has changed, and shows it if it is hidden
---@param side "old"|"new"
function View:go_to_line_of(file, side, line)
  self:reveal(file)
  self.folded[file.path] = false
  self:render()
  local function find()
    for lnum, row in ipairs(self.all) do
      if row.file == file and (row.kind == "line" and row[side] == line or row.kind == "closed" and rows.hides(row, side, line)) then
        return lnum, row
      end
    end
  end
  local lnum, row = find()
  while row and row.kind == "closed" do -- in closed tests there may be another one
    self:open_closed(row)
    lnum, row = find()
  end
  if lnum then
    api.nvim_set_current_win(side == "old" and self.win.old or self.win.new)
    self:reach(lnum, math.max(1, lnum - 5), nil, true)
  end
  return true
end

---Where the user is, for go_to_place() of a later nvim. The number of the row would not do: comments come and go.
---@return { path: string, side: string?, line: integer?, text: string?, left: boolean? }? nil at the top
---@param now boolean? for this nvim: also how far down in the window it is
function View:place(now)
  self:save_position()
  local lnum = self.saved and self.saved.lnum or 1
  local row = self.rows[lnum]
  if lnum + self.offset == 1 or not (row and row.file) then
    return
  end
  local above = now and lnum - self.saved.topline or nil
  local left = self.win.old ~= nil and api.nvim_get_current_win() == self.win.old
  local side, line = "new", nil
  if row.thread then
    side, line = row.side or "new", not row.thread.outdated and row.thread.line or nil
  elseif row.kind ~= "header" then
    local file = row.file
    while row and row.file == file and row.kind ~= "line" and row.kind ~= "closed" do -- what is below "lines hidden"
      lnum = lnum + 1
      row = self.rows[lnum]
    end
    if not row or row.file ~= file then
      return { path = file.path, side = side, line = #(file.new_lines or {}), left = left or nil, above = above }
    end
    if row.kind == "closed" then
      side = row.at.new_n > 0 and "new" or "old"
      line = row.at[side]
    else
      side = row.change and row.old and (left or not row.new) and "old" or "new"
      line = row[side]
    end
  end
  return { path = row.file.path, side = side, line = line, text = line and row.file[side .. "_lines"][line], left = left or nil, above = above }
end

---Puts the cursor there, or on the closest line that is left; without a file, at the top
function View:go_to_place(place)
  local file = vim.iter(self.files):find(function(f)
    return f.path == place.path
  end)
  local closest = file and self:closest(file)
  if closest ~= file then
    file, place = closest, { path = closest and closest.path, left = place.left }
  end
  if self.one_file then
    self.only = file and file.path
    self:fill()
  end
  if not file then
    return self:go(1, 1)
  end
  local wanted = { kind = "header", file = file }
  if place.line and not self.folded[file.path] then
    local line = place.text and require("better-review.lsp").find_line(file[place.side .. "_lines"], place.line, place.text) or place.line
    wanted = { kind = "line", file = file, [place.side] = line }
    for _, row in ipairs(place.side == "new" and place.text and self.rows or {}) do
      if row.file == file and row.kind == "gap" and row.from <= line and line <= row.to then
        self:unfold(row)
        self:render()
        break
      end
    end
  end
  local lnum = rows.find(self.rows, wanted)
  self:go(lnum, math.max(1, lnum - (place.above or math.floor(vim.o.lines / 3))))
  if place.left and self.win.old and api.nvim_get_current_win() == self.win.new then
    api.nvim_set_current_win(self.win.old)
  end
end

---Runs `show` in the review's window. The jump list has the review in it, so Ctrl-o leads back.
function View:open_code(show)
  api.nvim_set_current_win(self.win.new)
  local ok, err = pcall(show)
  if not ok then
    vim.notify(tostring(err), vim.log.levels.ERROR)
  end
end

---Windows that show a buffer, in all tab pages
local function windows_with(buf)
  return vim.tbl_filter(function(win)
    return api.nvim_win_get_config(win).relative == ""
  end, vim.fn.win_findbuf(buf))
end

---A file to show in a window instead of the review: the one that was there before, or any
---@param win integer?
---@param before integer? the buffer that was there before, if the window is closed already
---Whether a buffer has a place of its own: a file, or the overview
local function is_place(buf)
  return vim.bo[buf].buftype == "" or vim.bo[buf].filetype == "review-overview"
end

local function other_file(win, before)
  local bufs = api.nvim_list_bufs()
  table.insert(bufs, 1, before)
  if win and api.nvim_win_is_valid(win) then
    table.insert(bufs, 1, api.nvim_win_call(win, function()
      return vim.fn.bufnr("#")
    end))
  end
  for _, buf in ipairs(bufs) do
    if api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and is_place(buf) then
      return buf
    end
  end
  return api.nvim_create_buf(true, false)
end

---Opening and closing windows changes the size of the others: this puts it back
function View:keep_sizes(change)
  local sizes = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(self.win.new))) do
    if api.nvim_win_get_config(win).relative == "" and not vim.tbl_contains(vim.tbl_values(self.win), win) then
      sizes[win] = { api.nvim_win_get_width(win), api.nvim_win_get_height(win) }
    end
  end
  change()
  for _ = 1, 2 do -- the first round can move a window that was already right
    for win, size in pairs(sizes) do
      if api.nvim_win_is_valid(win) then
        api.nvim_win_set_width(win, size[1])
        api.nvim_win_set_height(win, size[2])
      end
    end
  end
end

---Opens the old half next to the new one, with half of the place.
function View:open_old()
  local win = self.win.new
  local width = api.nvim_win_get_width(win)
  self.win.old = api.nvim_open_win(self.buf.old, false, { split = "left", win = win })
  options(self.win.old, self.buf.old, code_options)
  api.nvim_win_set_width(self.win.old, math.floor((width - 1) / 2))
  vim.b[self.buf.old].winbuf_host = win
end

---Switches between one column and side by side. The cursor stays on its line.
function View:toggle_one_column()
  if not self:on_screen() then
    return
  end
  local row, side = self:row()
  self:save_position()
  local before = self.rows[self.saved.lnum]
  if row and row.kind == "line" and row.change then
    before = { kind = "line", file = row.file, [side] = row[side] } -- a changed line is two rows in one column
  end
  local right = self:right()
  local files_width, right_width = api.nvim_win_get_width(self.win.files), right and api.nvim_win_get_width(right)
  self.one_column = not self.one_column
  self:keep_sizes(function()
    if self.one_column then
      if api.nvim_get_current_win() == self.win.old then
        api.nvim_set_current_win(self.win.new)
      end
      self:drop({ "seam2", "seam3", "divider", "old" })
    else
      self:open_old()
    end
    api.nvim_win_set_width(self.win.files, files_width)
    if right_width then
      api.nvim_win_set_width(right, right_width)
    end
  end)
  self.seams = nil
  vim.wo[self.win.new][0].statuscolumn = code_options.statuscolumn -- forgets how wide the numbers were
  self:show_titles()
  self:color_frame()
  self:place_divider()
  self:render(before)
  for _, name in ipairs(self.one_column and {} or { "old", "new" }) do -- 'scrollbind' still has where they were before
    vim.wo[self.win[name]][0].scrollbind = false
    vim.wo[self.win[name]][0].scrollbind = true
  end
  if side == "old" and not self.one_column then
    api.nvim_set_current_win(self.win.old)
  end
end

---Shows lines that differ in spaces only as unchanged, or as they are. The cursor stays on its line.
function View:toggle_space()
  local row, side = self:row()
  self:save_position()
  local before = self.rows[self.saved.lnum]
  local hidden = self.hidden_line -- the cursor was on a line that this had hidden
  if row and row.kind == "gap" and hidden and hidden.file == row.file and hidden.from == row.from then
    before = hidden.line
  elseif row and row.kind == "line" and row[side] then
    before = { kind = "line", file = row.file, [side] = row[side], or_gap = true } -- the other half may be another row now
  end
  self.ignore_space, self.map_items = not self.ignore_space, nil
  self:find_same()
  self:render_files() -- the numbers of changes
  self:render(before)
  local now = self:row()
  self.hidden_line = now and now.kind == "gap" and before.kind == "line" and { file = now.file, from = now.from, line = before } or nil
  api.nvim__redraw({ winbar = true })
end

---The lines above the two halves say which file it is. With one file they would only repeat the line below, and the rest is above the commits.
function View:show_titles()
  local none = self.one_file and self.win.commits -- it would be empty
  for _, name in ipairs({ "old", "new" }) do
    if self.win[name] and api.nvim_win_is_valid(self.win[name]) then
      vim.wo[self.win[name]][0].winbar = none and "" or TITLE
    end
  end
end

---Opens the file list and the old half next to a window, which shows the new half.
function View:attach(win)
  self.win = { new = win }
  local width = api.nvim_win_get_width(win)
  local files_width = self:files_width(width)
  self:keep_sizes(function()
    options(win, self.buf.new, code_options)
    if self.box and #self.commits > 0 then
      self.win.commits = api.nvim_open_win(self.buf.commits, false, { split = "above", win = win })
      options(self.win.commits, self.buf.commits, { winfixheight = true })
    end
    self.win.files = api.nvim_open_win(self.buf.files, false, { split = "left", win = win, width = files_width })
    options(self.win.files, self.buf.files, { winfixwidth = true })
    api.nvim_win_set_width(self.win.files, files_width)
    if self.map or self.chat then
      self:open_right(width)
    end
    if not self.one_column then
      self:open_old()
    end
  end)
  api.nvim_win_set_width(self.win.files, files_width)
  if self.win.commits then
    self:size_box()
  end
  self:show_titles()
  for _, name in ipairs(self:companions()) do
    vim.b[self.buf[name]].winbuf_host = win
  end
  self:color_frame()
  self:place_divider()
  local shown, saved = api.nvim_win_call(win, vim.fn.winsaveview), self.saved
  if saved and (saved.force or saved.lnum == shown.lnum) then
    shown = saved
  end
  self:go(shown.lnum, shown.topline, shown.col)
  if self.map then
    self:render_map() -- there is more or less room than before
  elseif self.chat then
    self:render_chat()
    self:end_of_chat(true)
  end
  self:show_current()
end

---Closes the windows next to the review's window. That one stays.
function View:detach()
  local win = self.win
  if not win.files then
    return
  end
  local function close()
    for _, name in ipairs({ "seam1", "seam2", "seam3", "divider", "old", "files", "map", "ask", "chat", "commits" }) do
      if win[name] and api.nvim_win_is_valid(win[name]) and not pcall(api.nvim_win_close, win[name], true) then
        api.nvim_win_set_buf(win[name], other_file(nil, self.before and self.before.buf)) -- the last window of nvim
      end
    end
  end
  if api.nvim_win_is_valid(win.new) then
    local current = api.nvim_get_current_win()
    if current == win.old or self:in_list() or current == win.commits then
      api.nvim_set_current_win(win.new)
    end
    self:keep_sizes(close)
  else
    close()
  end
  self.win, self.seams = {}, nil
end

---The review's window was closed (ZZ, :q). If no other file is on the screen, the one from before comes back.
function View:replace_host()
  for _, win in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(self.win.files))) do
    if api.nvim_win_get_config(win).relative == "" and is_place(api.nvim_win_get_buf(win)) then
      return
    end
  end
  local before = self.before or {}
  local win = api.nvim_open_win(other_file(nil, before.buf), true, { split = "right", win = self.win.files })
  if before.files and package.loaded["winbuf.tracker"] then
    package.loaded["winbuf.tracker"].set_win_bufs(win, before.files)
  end
end

---First half of an update: leaves a window that shows something else now.
function View:leave()
  if not api.nvim_buf_is_loaded(self.buf.new) then
    return self:close()
  elseif not self.win.files then
    return
  end
  local host = self.win.new
  local host_open = api.nvim_win_is_valid(host)
  for _, name in ipairs(self:companions()) do
    local win = self.win[name]
    if not api.nvim_win_is_valid(win) then
      return self:close()
    end
    local buf = api.nvim_win_get_buf(win)
    if buf ~= self.buf[name] then
      if by_buf[buf] ~= self and host_open then -- a file was opened in here: it gets the whole place
        local shown = api.nvim_win_call(win, vim.fn.winsaveview)
        api.nvim_win_set_buf(host, buf)
        api.nvim_win_call(host, function()
          vim.fn.winrestview(shown)
        end)
        return self:detach()
      end
      api.nvim_win_set_buf(win, self.buf[name])
    end
    vim.bo[self.buf[name]].buflisted = false -- Ctrl-o turns it on
  end
  if host_open and api.nvim_win_get_buf(host) == self.buf.new then
    return
  end
  local moved_to = windows_with(self.buf.new)[1]
  if not moved_to and not host_open then
    self:replace_host()
    return self:close()
  end
  local newest = math.max(self.win.old or 0, self.win.files, self:right() or 0, self.win.ask or 0)
  self:detach()
  if moved_to then
    self.saved = self.saved and vim.tbl_extend("force", self.saved, { force = true })
    if moved_to > newest and vim.o.equalalways then -- a split made for it, while there were more windows
      vim.cmd("wincmd =")
    end
  end
end

---Second half: goes where its buffer is.
function View:arrive()
  if self.closed then
    return
  elseif not self.win.files then
    local win = windows_with(self.buf.new)[1]
    return win and self:attach(win)
  end
  -- A split of one of our windows shows the same again. Put it next to the whole review, with a file in it.
  for _, name in ipairs({ "new", unpack(self:companions()) }) do
    for _, win in ipairs(windows_with(self.buf[name])) do
      if win ~= self.win[name] then
        local same_row = api.nvim_win_get_position(win)[1] == api.nvim_win_get_position(self.win[name])[1]
        local host = self.win.new
        self:save_position()
        self.saved.force = true
        api.nvim_win_close(win, true)
        self:detach()
        local split = api.nvim_open_win(other_file(host), true, { split = same_row and "right" or "below", win = host })
        if package.loaded["winbuf.tracker"] then
          package.loaded["winbuf.tracker"].remove_buf_from_win(split, self.buf.new) -- it saw the review for a moment
        end
        return self:attach(host)
      end
    end
  end
  self:place_divider()
  if #self.files > 0 and self:comment_width() ~= self.wrapped then
    self:render() -- wraps the text again
  end
end

local function update()
  local views = {}
  for buf, view in pairs(by_buf) do
    if buf == view.buf.new then
      views[#views + 1] = view
    end
  end
  for _, step in ipairs({ "leave", "arrive" }) do -- one review may take the place of another
    for _, view in ipairs(views) do
      view[step](view)
    end
  end
end

local pending = false
local function update_soon()
  if not pending then
    pending = true
    vim.schedule(function()
      pending = false
      update()
    end)
  end
end

---A window for the review: this one, unless it is a sidebar or the like
function M.find_window()
  local wins = api.nvim_tabpage_list_wins(0)
  table.insert(wins, 1, api.nvim_get_current_win())
  for _, win in ipairs(wins) do
    local buf = api.nvim_win_get_buf(win)
    local view = by_buf[buf]
    if api.nvim_win_get_config(win).relative == "" and not vim.wo[win].winfixbuf then
      if view and view.win.files then
        return view.win.new
      elseif is_place(buf) or vim.bo[buf].filetype:find("dashboard", 1, true) then
        return win
      end
    end
  end
  return api.nvim_open_win(api.nvim_create_buf(true, false), true, { split = "right", win = -1 })
end

---Shows the review and puts the cursor in it.
function View:focus()
  update()
  if not self.win.files then
    local host
    for _, win in ipairs(api.nvim_list_wins()) do
      if vim.tbl_contains(vim.w[win].winbuf_bufs or {}, self.buf.new) then
        host = win -- the split that has it in its row of files
      end
    end
    host = host or M.find_window()
    api.nvim_win_set_buf(host, self.buf.new)
    update()
  end
  api.nvim_set_current_win(self.win.new)
end

function View:close()
  if self.closed then
    return
  end
  self.closed = true
  if self.on_close then
    self.on_close()
  end
  api.nvim_del_augroup_by_id(self.group)
  self:detach()
  local loaded = api.nvim_buf_is_loaded(self.buf.new)
  local from = loaded and vim.b[self.buf.new].review_from -- the overview it was opened from
  from = from and api.nvim_buf_is_loaded(from) and from
  for _, win in ipairs(loaded and windows_with(self.buf.new) or {}) do
    if from then
      api.nvim_win_set_buf(win, from)
    end
    if package.loaded["winbuf.actions"] then
      package.loaded["winbuf.actions"].close_buf(self.buf.new, true, win)
    else
      api.nvim_win_set_buf(win, from or other_file(win))
    end
  end
  for _, buf in pairs(self.buf) do
    by_buf[buf] = nil
    pcall(api.nvim_buf_delete, buf, { force = true })
  end
end

-- The others are about the code under the cursor, or mark it
local CHAT_KEYS = { open = true, ask = true, send = true, switch_window = true, close = true, help = true, toggle_chat = true, toggle_map = true, toggle_commits = true, toggle_one_column = true }

local ASK_KEYS = { switch_window = true, toggle_chat = true } -- all others are Vim's: it is for typing

---Opens a review with nothing in it yet, in the current window.
---@param title string
---@param keys { [1]: string[], [2]: string, [3]: fun(view: table), [4]: string, [5]: string }[] modes, key, what it does, description, action
---@param box_keys table[] the same, for the box with the commits
---@param whole boolean? whole files and no changes: there is only one half, so it is always one column
---@param behind boolean? only as a buffer: the windows and the cursor stay as they are
function M.open(title, keys, box_keys, whole, behind)
  colors.setup()
  local self = setmetatable({
    title = title, box_keys = box_keys, files = {}, visible = {}, map_files = {}, map_rows = {}, chat_rows = {}, chat_empty = 0, revealed = {}, all = {}, rows = {}, offset = 0, back = {}, spans = {}, items = {}, info = {}, unfolded = {}, folded = {}, opened = {}, same = {}, risks = {}, closed_dirs = {}, chapter_dirs = {}, closed_chapters = {}, closed_titles = { Tests = true }, opened_ways = {}, threads = {}, closed_threads = {}, commits = {}, win = {}, buf = {},
    whole = whole, one_column = whole or vim.g.review_one_column == true, one_file = vim.g.review_one_file == true,
    hide_reviewed = vim.g.review_hide_reviewed == true, map = not whole and vim.g.review_map == true,
    ignore_space = vim.g.review_ignore_space ~= false, real_code = not whole and vim.g.review_real_code == true,
  }, View)
  for _, name in ipairs({ "files", "old", "new", "map", "chat", "ask", "commits" }) do
    local buf = api.nvim_create_buf(name == "new", true)
    self.buf[name], by_buf[buf] = buf, self
    vim.bo[buf].buftype, vim.bo[buf].swapfile = "nofile", false
    vim.bo[buf].bufhidden, vim.bo[buf].undolevels = "hide", -1
    vim.bo[buf].filetype = (name == "old" or name == "new") and "review" or "review-" .. name
    vim.bo[buf].modifiable = false
    api.nvim_buf_set_name(buf, ("review://%s/%d"):format(name, buf))
    local own = name == "commits" and box_keys or (name == "chat" or name == "ask") and vim.tbl_filter(function(key)
      return (name == "chat" and CHAT_KEYS or ASK_KEYS)[key[5]]
    end, keys) or keys
    for _, key in ipairs(own) do
      vim.keymap.set(key[1], key[2], function()
        key[3](self)
      end, { buffer = buf, nowait = true, desc = key[4] })
    end
    api.nvim_create_autocmd({ "BufEnter", "CursorMoved" }, { buffer = buf, callback = function()
      return menu.name(buf, own) -- true ends it; which-key may load after the review
    end })
    for _, key in ipairs({ "<ScrollWheelDown>", "<ScrollWheelUp>" }) do
      vim.keymap.set({ "n", "x" }, key, function()
        return self:wheel(key)
      end, { buffer = buf, expr = true, desc = "which_key_ignore" })
    end
  end
  for _, clicks in ipairs({ "", "2-", "3-", "4-" }) do -- fast clicks have their own names
    for _, name in ipairs({ "files", "map" }) do
      vim.keymap.set({ "n", "x" }, "<" .. clicks .. "LeftRelease>", function()
        self:click(name)
      end, { buffer = self.buf[name], desc = "which_key_ignore" })
    end
  end
  set_up_ask(self)
  vim.b[self.buf.new].winbuf_include = true
  vim.b[self.buf.new].snacks_main = true -- pickers open files here, else in the window of the sidebar
  vim.b[self.buf.new].winbuf_name = title
  vim.b[self.buf.new].winbuf_own_row = true
  vim.b[self.buf.chat].snacks_scroll = false -- it scrolls with each new line
  vim.b[self.buf.commits].snacks_scroll = false -- a key pressed while it is still moving would take another commit
  self.buf.divider = api.nvim_create_buf(false, true)
  by_buf[self.buf.divider] = self
  vim.bo[self.buf.divider].bufhidden = "hide"

  self.group = api.nvim_create_augroup("better-review." .. self.buf.new, {})
  local function on(events, opts, fn)
    opts.group, opts.callback = self.group, fn
    api.nvim_create_autocmd(events, opts)
  end
  for _, name in ipairs({ "old", "new" }) do
    on("CursorMoved", { buffer = self.buf[name] }, function()
      self:follow_cursor()
    end)
  end
  on({ "BufEnter", "BufLeave" }, { buffer = self.buf.chat }, function(args) -- the line of the cursor says nothing while the user is elsewhere
    vim.wo[0][0].cursorline = args.event == "BufEnter"
  end)
  on("BufEnter", { buffer = self.buf.files }, function()
    self.previewing, self.list_line = false, api.nvim_win_get_cursor(0)[1] -- only coming here moves nothing
  end)
  on("CursorMoved", { buffer = self.buf.files }, function()
    self:preview()
  end)
  on({ "BufLeave", "BufWinLeave" }, { buffer = self.buf.new }, function()
    if api.nvim_get_current_win() == self.win.new then
      self:save_position()
    end
  end)
  on("WinClosed", {}, function(args)
    local win = tonumber(args.match)
    if win == self.win.new then -- the last moment to ask it
      self.before = {
        buf = api.nvim_win_call(win, function()
          return vim.fn.bufnr("#")
        end),
        files = vim.tbl_filter(function(buf)
          return buf ~= self.buf.new
        end, vim.w[win].winbuf_bufs or {}),
      }
    end
  end)
  on("WinScrolled", {}, function()
    if self:on_screen() then
      self:follow_sideways(vim.v.event)
      self:align()
      if self.no_animation then
        self:animate(true)
      end
    end
  end)
  on({ "BufWinEnter", "BufEnter", "WinNew", "WinClosed", "WinResized", "TabEnter", "BufDelete", "BufWipeout" }, {}, update_soon)
  on("VimResized", {}, function()
    if self.win.commits and self:complete() then
      self:size_box()
    end
    if (self.map or self.chat) and self:complete() then
      self:size_files()
      self:render_files()
      if self.chat then
        self:render_chat()
        self:end_of_chat()
      end
    end
  end)
  on("ColorScheme", {}, colors.setup)
  if not behind then
    self:focus()
  elseif package.loaded["winbuf.tracker"] then -- it only knows buffers that were on the screen
    package.loaded["winbuf.tracker"].add_buf_to_win(M.find_window(), self.buf.new)
    package.loaded["winbuf.tracker"].refresh()
  end
  return self
end

return M
