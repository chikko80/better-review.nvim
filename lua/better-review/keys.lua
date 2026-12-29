-- Which key does what in a review: the defaults, and what `vim.g.review_keys` says instead.
local M = {}

---@type table<string, string|string[]>
local defaults = {
  next_file = "]f", prev_file = "[f",
  next_unreviewed = "]u", prev_unreviewed = "[u",
  next_change = "]c", prev_change = "[c",
  next_comment = "]t", prev_comment = "[t",
  next_commit = "]g", prev_commit = "[g",
  next_in_stack = "]s", prev_in_stack = "[s",
  next_warning = "]w", prev_warning = "[w",
  open = "<CR>", fold = "za", reviewed = "r", reviewed_change = "m", reviewed_same = "M", undo_mark = "u",
  comment = "c", comment_all = "C", answer = "a", delete_comment = "dd", resolve = "x", list_comments = "A",
  ask = "a", -- with lines selected; `answer` asks about the file or everything where no comment is
  start_review = "R", send = "S",
  definition = "gd", back = "<C-o>",
  session = "gs", -- also in the list of merge requests
  description = "D", commits = "gc", switch_window = "<Tab>", close = "q", help = "g?",
  toggle_one_column = "<localleader>s", toggle_one_file = "<localleader>o", toggle_reviewed_files = "<localleader>r",
  toggle_spaces = "<localleader>w", toggle_grey = "<localleader>g", toggle_commits = "<localleader>c",
  toggle_comments = "<localleader>/", toggle_tests = "<localleader>t", toggle_moved_files = "<localleader>f", toggle_map = "<localleader>m", toggle_chat = "<localleader>i",
  toggle_chapters = "<localleader>p", toggle_real_code = "<localleader>x",
  add_file = "<localleader>a", remove_file = "<localleader>d", -- only for whole files, see `:Review file`
  -- In the box with the commits
  commit_toggle = "<Space>", commit_only = "<CR>", commit_all = "a", commit_leave = { "<Esc>", "<C-o>" },
  -- In the list of merge requests
  list_open = "<CR>", list_open_behind = "<S-CR>", list_browser = "o", list_menu = "S", list_filter = "/", list_paste = "p", list_show_all = "<Esc>", list_hide_drafts = "<C-d>", list_closed = "<C-t>", list_draft = "<C-S-d>", list_merge = "<C-S-m>",
}

local function list(value)
  return type(value) == "table" and value or { value }
end

---@param action string
---@return string[] none if it is turned off
function M.of(action)
  local own = (vim.g.review_keys or {})[action]
  if own == nil then
    own = assert(defaults[action], action)
  end
  return own and list(own) or {}
end

---@return string[] names in `vim.g.review_keys` that do not exist
function M.unknown()
  return vim.tbl_filter(function(name)
    return defaults[name] == nil
  end, vim.tbl_keys(vim.g.review_keys or {}))
end

---@param name string what is in the < >
---@return string? the key, if it is a leader
local function leader(name)
  local key = ({ leader = vim.g.mapleader or "", localleader = vim.g.maplocalleader or "" })[name:lower()]
  return key == "" and "\\" or key
end

---@param lhs string
---@return string what Neovim gets when it is pressed
function M.raw(lhs)
  return vim.keycode((lhs:gsub("<(.-)>", leader)))
end

---@param lhs string
---@return string as people write it: "Ctrl-o"
function M.pretty(lhs)
  return (lhs:gsub("<(.-)>", function(name)
    local key = leader(name)
    if key then
      return key == " " and "Space " or key
    end
    return ({ cr = "Enter", space = "Space", tab = "Tab", esc = "Esc" })[name:lower()] or (name:gsub("[Cc]%-", "Ctrl-"):gsub("[Ss]%-", "Shift-"):gsub("[MmAa]%-", "Alt-"):gsub("%-[Cc][Rr]$", "-Enter"))
  end))
end

---For a hint
---@param action string
function M.show(action)
  local first = M.of(action)[1]
  return first and M.pretty(first) or "(no key)"
end

---@param entries { [1]: string|string[], [2]: string, [3]: function, [4]: string }[] modes, action, what it does, description
---@return { [1]: string[], [2]: string, [3]: function, [4]: string, [5]: string }[] the same with keys, and the action last. A default gives way to a key of the user's.
function M.resolve(entries)
  local own, taken, out = vim.g.review_keys or {}, {}, {}
  local function id(mode, lhs)
    return mode .. M.raw(lhs)
  end
  for _, entry in ipairs(entries) do
    if own[entry[2]] ~= nil then
      for _, lhs in ipairs(M.of(entry[2])) do
        for _, mode in ipairs(list(entry[1])) do
          taken[id(mode, lhs)] = true
        end
      end
    end
  end
  for _, entry in ipairs(entries) do
    for _, lhs in ipairs(M.of(entry[2])) do
      local modes = vim.tbl_filter(function(mode)
        return own[entry[2]] ~= nil or not taken[id(mode, lhs)]
      end, list(entry[1]))
      if #modes > 0 then
        out[#out + 1] = { modes, lhs, entry[3], entry[4], entry[2] }
      end
    end
  end
  return out
end

---@param keys table[] from M.resolve
---@return string[] for the help: each action once, with all its keys
function M.help(keys)
  local lines, by_action, wide = {}, {}, 0
  for _, key in ipairs(keys) do
    local line = by_action[key[3]]
    if line then
      line[1] = line[1] .. " " .. M.pretty(key[2])
    else
      line = { M.pretty(key[2]), key[4] }
      by_action[key[3]] = line
      lines[#lines + 1] = line
    end
    wide = math.max(wide, vim.api.nvim_strwidth(line[1]))
  end
  return vim.tbl_map(function(line)
    return "  " .. line[1] .. (" "):rep(wide + 2 - vim.api.nvim_strwidth(line[1])) .. line[2]
  end, lines)
end

---Closes a floating window with Esc and the keys of these actions
---@param buf integer
---@param actions string[]
function M.closes(buf, actions)
  local all = { "<Esc>" }
  for _, action in ipairs(actions) do
    vim.list_extend(all, M.of(action))
  end
  for _, lhs in ipairs(all) do
    vim.keymap.set("n", lhs, "<cmd>close<cr>", { buffer = buf, nowait = true })
  end
end

return M
