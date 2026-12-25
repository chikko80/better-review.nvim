-- Pure functions: files -> the rows of the long scroll.
-- Both halves get one buffer line per row, which keeps them aligned.
local diff = require("review.diff")
local M = {}

---@param files table[]
---@param unfolded table<string, true|table<integer, true>> per path: everything, or some lines of the new side
---@param folded table<string, true>? paths of which only the header is shown
function M.build(files, unfolded, folded)
  local rows = {}
  for _, file in ipairs(files) do
    local shown = unfolded[file.path] or {}
    local function push(row)
      row.file = file
      rows[#rows + 1] = row
    end

    ---Unchanged lines outside of the hunks; returns whether the last ones are hidden
    local function push_context(old, new, count)
      local hidden
      for i = 0, count - 1 do
        local unfolded_line = shown == true or shown[new + i]
        if unfolded_line or count == 1 then -- a "1 line hidden" row would save nothing
          hidden = nil
          push({ kind = "line", old = old + i, new = new + i, unfolded = unfolded_line })
        elseif hidden then
          hidden.to = new + i
        else
          hidden = { kind = "gap", from = new + i, to = new + i }
          push(hidden)
        end
      end
      return hidden ~= nil
    end

    push({ kind = "header" })
    local hunks = file.hunks
    if folded and folded[file.path] then
      hunks = {}
    elseif file.binary or #file.hunks == 0 then
      push({ kind = "note", text = file.binary and "  No text to show (binary or submodule)" or "  No changed lines" })
    end
    local old, new, next_change = 1, 1, 1
    for _, hunk in ipairs(hunks) do
      if push_context(old, new, hunk.new - new) then
        push({
          kind = "hunk",
          text = ("@@ -%d,%d +%d,%d @@"):format(hunk.old, hunk.old_n, hunk.new, hunk.new_n),
          title = hunk.title,
        })
      end
      old, new = hunk.old, hunk.new
      while new < hunk.new + hunk.new_n or old < hunk.old + hunk.old_n do
        local change = file.changes[next_change]
        if change and change.old == old and change.new == new then
          for _, pair in ipairs(diff.pair(file, change)) do
            push({ kind = "line", old = pair[1], new = pair[2], change = true })
          end
          old, new, next_change = old + change.old_n, new + change.new_n, next_change + 1
        else
          push({ kind = "line", old = old, new = new })
          old, new = old + 1, new + 1
        end
      end
    end
    if #hunks > 0 then
      push_context(old, new, #file.new_lines - new + 1)
    end
    push({ kind = "blank" })
  end
  return rows
end

---What a row says in one half.
---@param side "old"|"new"
function M.text(row, side)
  if row.kind == "line" then
    return row[side] and row.file[side .. "_lines"][row[side]] or ""
  elseif row.kind == "header" then
    return ("%s [%s]%s"):format(row.file.path, row.file.status, row.file.reviewed and " ✓" or "") -- the new half draws over it, but search finds it
  elseif row.kind == "hunk" then
    return side == "old" and row.text or row.title
  elseif row.kind == "gap" then
    return ("  ⋯ %d lines hidden"):format(row.to - row.from + 1)
  end
  return row.text or ""
end

---The row that shows the same as `wanted` (a row of an earlier build), or the closest one in its file.
---@return integer?
function M.find(rows, wanted)
  local best, best_distance
  for i, row in ipairs(rows) do
    if row.file and row.file.path == wanted.file.path then
      local distance
      if wanted.kind == "line" and row.kind == "line" then
        for _, side in ipairs({ "old", "new" }) do
          if wanted[side] and row[side] then
            distance = math.min(distance or math.huge, math.abs(row[side] - wanted[side]))
          end
        end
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
