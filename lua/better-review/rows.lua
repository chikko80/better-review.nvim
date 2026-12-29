-- Pure functions: files -> the rows of the long scroll.
-- Both halves get one buffer line per row, which keeps them aligned. In one column a changed line is two rows.
local diff = require("better-review.diff")
local M = {}

---@param files table[]
---@param unfolded table<string, true|table<integer, true>> per path: everything, or some lines of the new side
---@param folded table<string, boolean|"auto">? paths of which only the header is shown
---@param comments? fun(path: string, side: string?, line: integer?): table[] the rows of the comments at a place
---@param one_column boolean? the removed lines of a block above the added ones, not next to them
---@param ignore_space boolean? lines with other spaces only are not changed
---What is one row, unless there is an open thread in it. `changes`: those of a file, `marked`: whether one is reviewed and
---closed, `tests`: a name for the closed tests that one is in, if it is
---`open`: whether one is still to be reviewed
---`hidden`: the lines of a change that get one row for each kind, like comments (see View:hidden_lines)
---`same`: how many such changes there are in the review, if there are others
---@param rules { changes: (fun(file: table): table[]), marked: (fun(file: table, change: table): boolean?), tests: (fun(file: table, change: table): string?), open: (fun(file: table, change: table): boolean), hidden: (fun(file: table, change: table): table[]?), same: (fun(file: table, change: table): integer?) }?
function M.build(files, unfolded, folded, comments, one_column, ignore_space, rules)
  comments = comments or function()
    return {}
  end
  local rows = {}
  vim.list_extend(rows, comments(""))
  if #rows > 0 then
    rows[1 + #rows] = { kind = "blank" }
  end
  for _, file in ipairs(files) do
    local shown = unfolded[file.path] or {}
    local changed = ignore_space and diff.without_space(file) or file
    local function push(row)
      row.file = file
      rows[#rows + 1] = row
      for _, side in ipairs(row.kind == "line" and { "old", "new" } or {}) do
        -- A line that did not change can be commented in both halves
        for _, comment in ipairs(row[side] and comments(file.path, side, row[side]) or {}) do
          comment.file, comment.key = file, row.key
          rows[#rows + 1] = comment
        end
      end
    end

    ---@return table<string, true>? threads by id; nil if one is open
    local function threads_in(place)
      local found = {}
      for _, side in ipairs({ "old", "new" }) do
        for line = place[side], place[side] + place[side .. "_n"] - 1 do
          for _, comment in ipairs(comments(file.path, side, line)) do
            if not comment.thread.resolved then
              return
            end
            found[comment.thread.id] = true
          end
        end
      end
      return found
    end

    ---A row in place of some lines
    ---@param fields table `at`: the lines, `opens`: what View.opened calls it
    local function push_closed(threads, fields)
      local count = vim.tbl_count(threads)
      push(vim.tbl_extend("error", { kind = "closed", threads = threads, comments = count > 0 and count or nil }, fields))
    end

    ---Unchanged lines outside of the hunks; returns whether the last ones are hidden
    local function push_context(old, new, count)
      local hidden
      for i = 0, count - 1 do
        local unfolded_line = shown == true or shown[new + i]
        local commented = #comments(file.path, "new", new + i) > 0 or #comments(file.path, "old", old + i) > 0
        if unfolded_line or commented or count == 1 then -- a "1 line hidden" row would save nothing
          hidden = nil
          push({ kind = "line", old = old + i, new = new + i, unfolded = unfolded_line })
        elseif hidden then
          hidden.to = new + i
        else
          hidden = { kind = "gap", from = new + i, to = new + i, old_from = old + i }
          push(hidden)
        end
      end
      return hidden ~= nil
    end

    local hunks, is_folded = changed.hunks, folded and folded[file.path]
    local only_space = #hunks == 0 and #file.hunks > 0
    push({ kind = "header", closed = is_folded, changed = changed.added + changed.removed })
    if not is_folded then
      for _, comment in ipairs(comments(file.path)) do
        push(comment)
      end
    end
    if is_folded then
      hunks = {}
    elseif file.whole and #file.new_lines > 0 then
      for line = 1, #file.new_lines do
        push({ kind = "line", new = line })
      end
    elseif file.whole then
      push({ kind = "note", text = file.gone and "  This file is gone" or file.binary and "  No text to show" or "  This file is empty" })
    elseif only_space then
      push({ kind = "note", text = ("  Only spaces changed (%s shows it)"):format(require("better-review.keys").show("toggle_spaces")) })
    elseif file.binary or #hunks == 0 then
      push({ kind = "note", text = file.binary and "  No text to show (binary or submodule)" or "  No changed lines" })
    end
    local changes = rules and rules.changes(file) or diff.name(file, changed.changes)
    local old, new, next_change = 1, 1, 1
    local jumped -- over closed tests, maybe into or behind the next hunks

    ---A row for the lines of a change that are only a comment, or only an import. One with an open thread is not hidden.
    ---@param part { what: string, opens: string, old: table<integer, true>, new: table<integer, true> }
    ---@param all boolean? there is nothing else in the change
    ---@return table? lines that are not shown
    local function push_hidden(change, part, all)
      local lines, at, threads, count = { old = {}, new = {} }, { old = change.old, old_n = 0, new = change.new, new_n = 0 }, {}, 0
      for _, side in ipairs({ "old", "new" }) do
        for line = change[side], change[side] + change[side .. "_n"] - 1 do
          local inside = part[side][line] and threads_in({ old = line, old_n = side == "old" and 1 or 0, new = line, new_n = side == "new" and 1 or 0 })
          if inside then
            lines[side][line], threads = true, vim.tbl_extend("force", threads, inside)
            if at[side .. "_n"] == 0 then
              at[side], at[side .. "_n"] = line, 1
            end
            count = count + (file[side .. "_lines"][line]:find("%S") and 1 or 0)
          end
        end
      end
      if count > 0 then
        push_closed(threads, { what = part.what, at = at, hidden = lines, count = count, key = not all and change.key or nil, opens = part.opens })
        return lines
      end
    end

    ---One row for all changes of a test module, from the next change on
    ---@return boolean? done
    local function push_tests()
      local first = changes[next_change]
      local name, last = rules and rules.tests(file, first), next_change
      if not name then
        return
      end
      while changes[last + 1] and rules.tests(file, changes[last + 1]) == name do
        last = last + 1
      end
      local at = { old = first.old, new = first.new }
      at.old_n = changes[last].old + changes[last].old_n - at.old
      at.new_n = changes[last].new + changes[last].new_n - at.new
      local threads = threads_in(at)
      if threads then
        local all, open, lines, only_hidden = vim.list_slice(changes, next_change, last), nil, 0, true
        for _, change in ipairs(all) do
          lines = lines + change.old_n + change.new_n
          only_hidden = only_hidden and (rules.hidden(file, change) or {}).all
          open = open or rules.open(file, change) and change.key or nil
        end
        if only_hidden then
          return -- those are hidden anyway
        end
        push_closed(threads, { what = "tests", at = at, changes = all, lines = lines, change = open ~= nil, key = open or first.key, opens = name })
        old, new, next_change = at.old + at.old_n, at.new + at.new_n, last + 1
        jumped = true
        return true
      end
    end

    for _, hunk in ipairs(hunks) do
      local inside = jumped and (hunk.old < old or hunk.new < new)
      if not inside and push_context(old, new, hunk.new - new) then
        push({
          kind = "hunk",
          text = ("@@ -%d,%d +%d,%d @@"):format(hunk.old, hunk.old_n, hunk.new, hunk.new_n),
          title = hunk.title,
        })
      end
      if not inside then
        old, new = hunk.old, hunk.new
      end
      while new < hunk.new + hunk.new_n or old < hunk.old + hunk.old_n do
        local change = changes[next_change]
        local is_next = change and change.old == old and change.new == new
        if is_next and push_tests() then
          -- goes on behind them
        elseif is_next then
          local top = #rows + 1
          local found = rules and rules.hidden(file, change)
          local threads = rules and not (found and found.all) and rules.marked(file, change) and threads_in(change)
          if threads then
            push_closed(threads, { what = "reviewed", at = change, key = change.key, opens = change.key })
          end
          local pairs_ = threads and {} or diff.pair(file, change)
          for _, part in ipairs(not threads and found or {}) do
            local hidden = push_hidden(change, part, found.all)
            pairs_ = hidden and vim.iter(pairs_):map(function(pair)
              local left = { not hidden.old[pair[1]] and pair[1] or nil, not hidden.new[pair[2]] and pair[2] or nil }
              return next(left) and left or nil
            end):totable() or pairs_
          end
          for _, side in ipairs(one_column and { "old", "new" } or {}) do
            for _, pair in ipairs(pairs_) do
              local line = pair[side == "old" and 1 or 2]
              if line then
                push({ kind = "line", [side] = line, change = true, pair = pair, key = change.key })
              end
            end
          end
          for _, pair in ipairs(one_column and {} or pairs_) do
            push({ kind = "line", old = pair[1], new = pair[2], change = true, pair = pair, key = change.key })
          end
          if rows[top] then
            rows[top].same = rules and not (found and found.all) and rules.same(file, change) or nil
          end
          old, new, next_change = old + change.old_n, new + change.new_n, next_change + 1
        else
          push({ kind = "line", old = old, new = new })
          old, new = old + 1, new + 1
        end
      end
    end
    if #hunks > 0 or only_space and not is_folded then
      push_context(old, new, #file.new_lines - new + 1)
    end
    push({ kind = "blank" })
  end
  return rows
end

---Which half a row belongs to in one column; "both" if to none
---@return "old"|"new"|"both"
function M.side(row)
  if row.kind == "line" then
    return row.new and "new" or "old"
  end
  return row.side or "both"
end

local function counted(number, what)
  return (" · %d %s%s"):format(number, what, number == 1 and "" or "s")
end

---What a row says in one half, or in one column (then `side` is that of M.side).
---@param side "old"|"new"|"both"
function M.text(row, side)
  if row.kind == "line" then
    return row[side] and row.file[side .. "_lines"][row[side]] or ""
  elseif row.kind == "header" then
    local file = row.file
    if file.whole then
      return (row.closed and "▶ " or "") .. file.path .. (file.reviewed and " ✓" or "")
        .. (row.closed and counted(#file.new_lines, "line") .. (row.comments and counted(row.comments, "comment") or "") or "")
    end
    local moved = vim.g.review_skip_moved_files == true and file.status == "R"
    local text = ("%s [%s]%s%s"):format(file.path, file.status, moved and " from " .. file.old_path or "",
      file.reviewed and " ✓" .. (file.skipped and " " .. file.skipped or "") or "") -- the new half draws over it, but search finds it
    if not row.closed then
      return text
    end
    return "▶ " .. text .. (file.skipped == "only moved" and "" or counted(row.changed, "changed line"))
      .. (row.comments and counted(row.comments, "comment") or "")
  elseif row.kind == "closed" then
    local text = "  ✓ reviewed" .. counted(row.at.old_n + row.at.new_n, "changed line")
    if row.what == "tests" then
      text = (row.change and "  ▶ tests" or "  ✓ tests reviewed") .. counted(#row.changes, "change") .. counted(row.lines, "changed line")
    end
    if row.hidden then
      text = ("  ⋯ %d %s line%s hidden"):format(row.count, row.what:sub(1, -2), row.count == 1 and "" or "s")
    end
    return text .. (row.comments and counted(row.comments, "comment") or "")
  elseif row.kind == "hunk" then
    return side == "both" and row.text .. " " .. row.title or side == "old" and row.text or row.title
  elseif row.kind == "comment" then
    return side == row.side and row.text or ""
  elseif row.kind == "chapter" then
    return side ~= "old" and row.text or ""
  elseif row.kind == "gap" then
    return ("  ⋯ %d lines hidden"):format(row.to - row.from + 1)
  end
  return row.text or ""
end

---Whether a closed row stands for this line
function M.hides(row, side, line)
  if row.kind ~= "closed" or line == nil then
    return false
  elseif row.hidden then
    return row.hidden[side][line] == true
  end
  return row.at[side] <= line and line < row.at[side] + row.at[side .. "_n"]
end

---The row that shows the same as `wanted` (a row of an earlier build), or the closest one in its file.
---@return integer?
function M.find(rows, wanted)
  local best, best_distance
  for i, row in ipairs(rows) do
    local same_thread = row.thread and wanted.thread and row.thread.id == wanted.thread.id
    if same_thread or row.file and wanted.file and row.file.path == wanted.file.path then
      local distance
      if same_thread then
        distance = row.text == wanted.text and 0 or 1
      elseif wanted.key and row.key == wanted.key and (row.kind == "closed" or wanted.kind == "closed") then
        distance = 0 -- it was closed or opened
      elseif row.kind == "closed" and (wanted.kind == "line" or wanted.kind == "closed") then
        local at = wanted.at or wanted
        distance = (M.hides(row, "old", at.old) or M.hides(row, "new", at.new)) and 0 or nil
      elseif wanted.kind == "closed" and row.kind == "line" then
        distance = (M.hides(wanted, "old", row.old) or M.hides(wanted, "new", row.new)) and 0 or nil
      elseif wanted.thread and row.kind == "line" and row[wanted.side] == wanted.thread.line then
        distance = 2 -- the comment is gone
      elseif wanted.or_gap and row.kind == "gap" then
        local line = wanted.new and wanted.new - row.from or wanted.old - row.old_from
        distance = line >= 0 and line <= row.to - row.from and 0 or nil
      elseif wanted.kind == "line" and row.kind == "line" then
        for _, side in ipairs({ "old", "new" }) do
          if wanted[side] and row[side] then
            distance = math.min(distance or math.huge, math.abs(row[side] - wanted[side]))
          end
        end
      elseif wanted.kind == "gap" and row.kind == "gap" and row.from == wanted.from then
        distance = 0
      elseif wanted.kind == "gap" and row.kind == "line" and row.new then
        distance = math.abs(row.new - wanted.from)
      elseif row.kind == wanted.kind and wanted.kind ~= "gap" and row.text == wanted.text then
        distance = 0
      end
      distance = distance or 1e9 -- at least the same file
      if not best or distance < best_distance then
        best, best_distance = i, distance
      end
    end
  end
  return best
end

return M
