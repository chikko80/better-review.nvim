-- The menu with all keys of a review, and the ones of which-key.nvim for those who have it: short names, and only keys of the review.
local M = {}

local keymap = require("better-review.keys")

---@type table<string, string> action -> what the menu says; the help says more
M.names = {
  next_file = "file", prev_file = "file",
  next_unreviewed = "unreviewed file", prev_unreviewed = "unreviewed file", first_unreviewed = "first unreviewed file",
  next_change = "change", prev_change = "change",
  next_comment = "comment", prev_comment = "comment",
  next_commit = "commit", prev_commit = "commit",
  next_in_stack = "merge request in the stack", prev_in_stack = "merge request in the stack",
  next_warning = "warning", prev_warning = "warning",
  open = "open / unfold", fold = "close this file", reviewed = "mark file", reviewed_change = "mark change", reviewed_same = "mark all changes like this", undo_mark = "undo mark",
  comment = "comment", comment_all = "comment on everything", delete_comment = "delete comment", resolve = "resolve comment", list_comments = "all comments",
  ask = "ask Claude",
  start_review = "start / end a review", send = "send, agent, approve",
  definition = "definition", back = "go back",
  session = "Claude session",
  description = "description", commits = "commits box", switch_window = "next window", close = "close the review", help = "help with all keys",
  toggle_one_column = "side by side / one column", toggle_one_file = "one file only", toggle_reviewed_files = "reviewed files",
  toggle_spaces = "changes of spaces", toggle_grey = "unfolded code in grey", toggle_commits = "commits box",
  toggle_comments = "code comments", toggle_tests = "tests", toggle_moved_files = "files that only moved", toggle_map = "code map", toggle_chat = "chat with Claude",
  toggle_chapters = "chapterize", toggle_real_code = "only real code",
  add_file = "add files", remove_file = "take this file out",
  commit_toggle = "add / remove commit", commit_only = "only this commit", commit_all = "all commits", commit_leave = "back to the code",
}

local TITLES = { ["]"] = "next", ["["] = "previous", g = "go to" }
local NO_ICON = { icon = "" } -- else which-key guesses one from the words

---Gives the keys of a review's buffer their names, and leaves out the others that start the same. Those still work.
---@param buf integer
---@param keys table[] from `keys.resolve`
---@return boolean whether which-key is there
function M.name(buf, keys)
  local config = package.loaded["which-key.config"]
  if not (config and config.loaded) then
    return false
  end
  local ours, count, spec = {}, {}, {}
  for _, key in ipairs(keys) do
    if vim.tbl_contains(key[1], "n") then
      local raw = keymap.raw(key[2])
      ours[raw] = true
      if #raw > 1 and raw:byte() ~= 0x80 then -- else a special key, like an arrow
        count[raw:sub(1, 1)] = (count[raw:sub(1, 1)] or 0) + 1
      end
    end
  end
  count[keymap.raw("<leader>"):sub(1, 1)] = nil -- the user's own menu
  local function has_menu(raw)
    return (count[raw:sub(1, 1)] or 0) > 1
  end
  for _, key in ipairs(keys) do
    if vim.tbl_contains(key[1], "n") then
      local way = not has_menu(keymap.raw(key[2])) and ({ next = "next ", prev = "previous " })[key[5]:match("^(%a+)_")] or ""
      spec[#spec + 1] = { key[2], desc = way .. M.names[key[5]], icon = NO_ICON, buffer = buf }
    end
  end
  for first in pairs(count) do
    if has_menu(first) then
      spec[#spec + 1] = { first, group = TITLES[first] or "show / hide", icon = NO_ICON, buffer = buf }
    end
  end
  -- which-key never forgets a name
  config.mappings = vim.tbl_filter(function(mapping)
    return not mapping.buffer or vim.api.nvim_buf_is_valid(mapping.buffer)
  end, config.mappings)
  for _, mapping in ipairs(vim.list_extend(vim.api.nvim_get_keymap("n"), config.mappings)) do
    local raw = keymap.raw(mapping.lhs)
    if (mapping.buffer or 0) == 0 and mapping.mode:find("[n ]") and #raw > 1 and has_menu(raw) and not ours[raw] then
      ours[raw] = true
      spec[#spec + 1] = { mapping.lhs, hidden = true, buffer = buf }
    end
  end
  require("which-key").add(spec)
  return true
end

---@type { [1]: string, [2]: string[] }[] title, actions; the ones of a pair come next first
local GROUPS = {
  { "Mark as reviewed", { "reviewed_change", "reviewed", "reviewed_same", "undo_mark" } },
  { "Comments", { "comment", "comment_all", "ask", "delete_comment", "resolve", "list_comments", "start_review", "send" } },
  { "Next / previous", { "next_file", "prev_file", "next_change", "prev_change", "next_unreviewed", "prev_unreviewed", "first_unreviewed", "next_comment", "prev_comment", "next_warning", "prev_warning", "next_commit", "prev_commit", "next_in_stack", "prev_in_stack" } },
  { "Go to", { "definition", "back", "session", "commits", "commit_leave", "description", "switch_window" } },
  { "Commits", { "commit_toggle", "commit_only", "commit_all" } },
  { "Show / hide", { "open", "fold", "toggle_real_code", "toggle_tests", "toggle_comments", "toggle_spaces", "toggle_moved_files", "toggle_reviewed_files", "toggle_one_file", "toggle_one_column", "toggle_grey", "toggle_commits", "toggle_map", "toggle_chat", "toggle_chapters" } },
  { "Review", { "add_file", "remove_file", "help", "close" } },
}

---@param keys table[] from `keys.resolve`
---@return { title: string, keys: table[] }[] without empty ones
function M.groups(keys)
  local out = {}
  for _, group in ipairs(GROUPS) do
    local found = {}
    for _, action in ipairs(group[2]) do
      vim.list_extend(found, vim.tbl_filter(function(key)
        return key[5] == action
      end, keys))
    end
    out[#out + 1] = #found > 0 and { title = group[1], keys = found } or nil
  end
  return out
end

---@return { [1]: string, [2]: string }[][] for each group: its title, then a key and its name; the two of a pair are one
local function blocks_of(keys)
  return vim.tbl_map(function(group)
    local block, by_name, done = { { group.title } }, {}, {}
    for _, key in ipairs(group.keys) do
      local name = M.names[key[5]]
      if vim.tbl_contains(key[1], "n") and not done[key[5]] then -- its other keys are in the help
        done[key[5]] = true
        if by_name[name] then
          by_name[name][1] = by_name[name][1] .. " " .. keymap.pretty(key[2])
        else
          by_name[name] = { keymap.pretty(key[2]), name }
          table.insert(block, by_name[name])
        end
      end
    end
    return block
  end, M.groups(keys))
end

---@param blocks table[] see blocks_of
---@param height integer
---@return table[][] columns the blocks from top to bottom, a new column where the next one does not fit
local function columns_of(blocks, height)
  local columns, used = { {} }, 0
  for _, block in ipairs(blocks) do
    if used > 0 and used + 1 + #block > height then
      table.insert(columns, {})
      used = 0
    end
    if used > 0 then
      table.insert(columns[#columns], { "" })
    end
    vim.list_extend(columns[#columns], block)
    used = #columns[#columns]
  end
  return columns
end

local width_of = vim.api.nvim_strwidth

---@return string[] lines
---@return table[] marks row, from, to, highlight
---@return integer width
local function draw(columns)
  local lines, marks, width = {}, {}, 0
  for i, column in ipairs(columns) do
    local key_width, column_width = 0, 0
    for _, item in ipairs(column) do
      key_width = math.max(key_width, item[2] and width_of(item[1]) or 0)
    end
    for row, item in ipairs(column) do
      local line = (lines[row] or "")
      line = line .. (" "):rep(width + (i == 1 and 1 or 3) - width_of(line))
      local from = #line
      line = line .. item[1]
      table.insert(marks, { row - 1, from, #line, item[2] and "Special" or "Title" })
      if item[2] then
        line = line .. (" "):rep(key_width - width_of(item[1]) + 2) .. item[2]
      end
      lines[row], column_width = line, math.max(column_width, width_of(line))
    end
    for row = #column + 1, #lines do
      column_width = math.max(column_width, width_of(lines[row]))
    end
    width = column_width
  end
  return lines, marks, width + 1
end

---All keys of the review in groups, in a floating window. The next key runs, its own key is for the help.
---@param view table
---@param keys table[] from `keys.resolve`
---@param help fun() shows the help
function M.open(view, keys, help)
  local blocks = blocks_of(keys)
  local lines, marks, width
  for height = 12, 200 do -- the lowest one that is not too wide
    lines, marks, width = draw(columns_of(blocks, height))
    if width <= vim.o.columns - 4 then
      break
    end
  end
  local before = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ns = vim.api.nvim_create_namespace("better-review.menu")
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
  local height = math.min(#lines, vim.o.lines - 4)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded", title = " Review ",
    footer = (" the next key runs · %s more about them · Esc closes "):format(keymap.show("help")), footer_pos = "right",
    width = math.max(width, math.min(60, vim.o.columns - 4)), height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1), col = math.max(0, math.floor((vim.o.columns - width) / 2)),
  })
  for _, key in ipairs(keys) do
    if vim.tbl_contains(key[1], "n") then
      vim.keymap.set("n", key[2], function()
        vim.api.nvim_win_close(win, true)
        vim.api.nvim_set_current_win(before)
        if key[5] == "help" then
          help()
        else
          key[3](view)
        end
      end, { buffer = buf, nowait = true, desc = M.names[key[5]] })
    end
  end
  keymap.closes(buf, { "close" })
  M.name(buf, keys)
end

return M
