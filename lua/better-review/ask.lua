-- Asks Claude about some lines, and shows the answer in a floating window.

---The lines, removed ones too if the selection starts in them
local function code(about)
  local out = {}
  local function add(side, from, to)
    vim.list_extend(out, vim.list_slice(about.file[side .. "_lines"], from, to))
  end
  local first = about.first
  if first then
    add(first.side, first.line, first.line)
    table.insert(out, "…")
  end
  add(about.side, about.from or about.line, about.line)
  return table.concat(out, "\n")
end

---@param folder string with the code of the review; Claude can read only what is in there
---@param where string path and lines
---@param about table see View:commented
return function(folder, where, about, title, question)
  local win, set = require("better-review.description").float("Claude is reading…", where, "close")
  local file = about.file
  local diff = vim.text.diff(table.concat(file.old_lines, "\n") .. "\n", table.concat(file.new_lines, "\n") .. "\n") --[[@as string]]
  local prompt = table.concat({
    ("I am reviewing a change: %s. My question is about %s%s. The code of the change is in the current folder; look there for what you need."):format(
      title, where, about.side == "old" and not about.first and " of the old version, lines that may be removed now" or ""),
    "```\n" .. code(about) .. "\n```",
    #diff < 50000 and "All changes of that file:\n\n```diff\n" .. diff .. "```" or "The changes of that file are too long to show here.",
    "Answer briefly, in markdown without tables. My question:\n\n" .. question,
  }, "\n\n")
  -- The folder may be somebody else's code: none of its settings and hooks are used (--safe-mode), and nothing outside is read (--restricted)
  local cmd = { "claude", "-p", "--safe-mode", "--restricted", "--tools", "Read,Grep,Glob", "--strict-mcp-config", "--permission-mode", "dontAsk", "--no-session-persistence" }
  local config = vim.g.review_claude_config
  local process
  local function show(text)
    if vim.api.nvim_win_is_valid(win) then
      set("**" .. question:gsub("%s+", " ") .. "**\n\n" .. text)
    end
  end
  local ok = pcall(function()
    process = vim.system(cmd, { cwd = folder, stdin = prompt, env = config and { CLAUDE_CONFIG_DIR = vim.fs.normalize(config) } or nil }, vim.schedule_wrap(function(result)
      local answer, problem = vim.trim(result.stdout or ""), vim.trim(result.stderr or "")
      if result.code ~= 0 or answer == "" then
        answer = "No answer: " .. (problem ~= "" and problem or answer ~= "" and answer or ("claude failed (%d)"):format(result.code))
      end
      show(answer)
    end))
  end)
  if not ok then
    return show("No answer: `claude` could not be started. Is it installed?")
  end
  vim.api.nvim_create_autocmd("WinClosed", { pattern = tostring(win), once = true, callback = function()
    process:kill("sigterm")
  end })
end
