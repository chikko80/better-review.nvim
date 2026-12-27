-- The list of all comments of a review.
local lines_of = require("better-review.threads").lines
local M = {}

---@param threads table[] see threads.lua
---@param files table[]
---@param all string what a comment without a file is about
---@return { thread: table, state: string, group: string, author: string, where: string, text: string }[] open ones first, then in the order of the review
function M.items(threads, files, all)
  local position, out = {}, {}
  for i, file in ipairs(files) do
    position[file.path] = i
  end
  for i, thread in ipairs(threads) do
    local first, count = thread.notes[1], #thread.notes - 1
    local open = thread.resolvable and not thread.optional
    local state = thread.resolved and "✓ resolved" or open and "● open" or "  note" -- nobody has to resolve a note
    out[i] = {
      thread = thread, state = state, author = first.author,
      group = thread.resolved and "ReviewGreen" or open and "ReviewYellow" or "ReviewMuted",
      where = not thread.path and all or thread.path .. (thread.line and ":" .. lines_of(thread) or "") .. (thread.outdated and " (older)" or ""),
      text = vim.trim((first.body:gsub("%s+", " "))) .. (count > 0 and (" (+%d)"):format(count) or ""),
      order = { thread.resolved and 3 or open and 1 or 2, thread.path and (position[thread.path] or #files + 1) or 0,
        thread.line or 0, i },
    }
  end
  table.sort(out, function(a, b)
    for i, value in ipairs(a.order) do
      if value ~= b.order[i] then
        return value < b.order[i]
      end
    end
    return false
  end)
  return out
end

---@param items table[] see M.items
---@param go fun(thread: table)
function M.show(items, go)
  local wide = {}
  for _, item in ipairs(items) do
    for _, column in ipairs({ "state", "author", "where" }) do
      wide[column] = math.max(wide[column] or 0, vim.fn.strdisplaywidth(item[column]))
    end
  end
  vim.ui.select(items, {
    prompt = "Comments",
    snacks = { -- like in list.lua: typing "open" is a filter
      matcher = { fuzzy = false },
      layout = { layout = { width = 0.8, max_width = 160 } },
    },
    format_item = function(item, with_colors) -- snacks.nvim takes parts too
      local function pad(column)
        return item[column] .. (" "):rep(wide[column] - vim.fn.strdisplaywidth(item[column]) + 2)
      end
      local out = { { pad("state"), item.group }, { pad("author") }, { pad("where"), "ReviewPath" }, { item.text } }
      return with_colors and out or table.concat(vim.tbl_map(function(part) return part[1] end, out))
    end,
  }, function(item)
    if item then
      go(item.thread)
    end
  end)
end

return M
