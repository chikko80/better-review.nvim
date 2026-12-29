-- The menus of which-key.nvim in a review, for those who have it: short names, and only keys of the review.
local M = {}

local keymap = require("better-review.keys")

---@type table<string, string> action -> what the menu says; the help says more
M.names = {
  next_file = "file", prev_file = "file",
  next_unreviewed = "unreviewed file", prev_unreviewed = "unreviewed file",
  next_change = "change", prev_change = "change",
  next_comment = "comment", prev_comment = "comment",
  next_commit = "commit", prev_commit = "commit",
  next_in_stack = "merge request in the stack", prev_in_stack = "merge request in the stack",
  next_warning = "warning", prev_warning = "warning",
  open = "open / unfold", fold = "close this file", reviewed = "mark file", reviewed_change = "mark change", reviewed_same = "mark all changes like this", undo_mark = "undo mark",
  comment = "comment", comment_all = "comment on everything", answer = "answer / ask Claude", delete_comment = "delete comment", resolve = "resolve comment", list_comments = "all comments",
  ask = "ask Claude",
  start_review = "start / end a review", send = "send, agent, approve",
  definition = "definition", back = "go back",
  session = "Claude session",
  description = "description", commits = "commits box", switch_window = "next window", close = "close the review", help = "help with all keys",
  toggle_one_column = "side by side / one column", toggle_one_file = "one file only", toggle_reviewed_files = "reviewed files",
  toggle_spaces = "changes of spaces", toggle_grey = "unfolded code in grey", toggle_commits = "commits box",
  toggle_comments = "code comments", toggle_tests = "tests", toggle_moved_files = "files that only moved", toggle_map = "code map",
  toggle_chapters = "chapters", toggle_real_code = "only real code",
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

local closed = 0

---The menu with all keys of the review. Its own key, pressed in there, is for the help.
---@return boolean false if there is no menu to show
function M.show()
  local config = package.loaded["which-key.config"]
  if not (config and config.loaded) or vim.uv.now() - closed < 50 then -- which-key closes first and then types the key
    return false
  end
  require("which-key").show({ global = false, expand = false })
  vim.uv.update_time()
  closed = vim.uv.now()
  return true
end

return M
