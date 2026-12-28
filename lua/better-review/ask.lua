-- Asks Claude about some lines or the whole change, and shows the answer in a floating window.
local MAX = 200000 -- characters of changes in one question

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

local function changes(file)
  return vim.text.diff(table.concat(file.old_lines, "\n") .. "\n", table.concat(file.new_lines, "\n") .. "\n") --[[@as string]]
end

local START = "I am reviewing a change: %s. My question is about %s%s. The code of the change is in the current folder; look there for what you need."
local START_WHOLE = "I am reading code, not a change of it. My question is about %s. The code is in the current folder; look there for what you need."

---What Claude has to know for a question about some lines
local function lines_prompt(where, about, title)
  if about.file.whole then
    return { START_WHOLE:format(where), "```\n" .. code(about) .. "\n```" }
  end
  local diff = changes(about.file)
  return {
    START:format(title, where, about.side == "old" and not about.first and " of the old version, lines that may be removed now" or ""),
    "```\n" .. code(about) .. "\n```",
    #diff < 50000 and "All changes of that file:\n\n```diff\n" .. diff .. "```" or "The changes of that file are too long to show here.",
  }
end

---The same for the whole change, or one file of it
local function all_prompt(about, title)
  if about.files[1] and about.files[1].whole then -- it can read them itself
    return { START_WHOLE:format("these files:\n\n" .. table.concat(vim.tbl_map(function(file)
      return "- " .. file.path
    end, about.files), "\n") .. "\n\nRead them first") }
  end
  local out = { START:format(title, about.file and "the file " .. about.file.path or "all of it", "") }
  if (about.description or "") ~= "" then
    table.insert(out, "Its description:\n\n" .. about.description)
  end
  local size, left_out = 0, {}
  for _, file in ipairs(about.files) do
    local name = file.path .. (file.old_path and file.old_path ~= file.path and " (before: " .. file.old_path .. ")" or "")
    local diff = not file.binary and not require("better-review.diff").is_generated(file) and changes(file)
    if diff and size + #diff <= MAX then
      size = size + #diff
      table.insert(out, ("Changes of %s:\n\n```diff\n%s```"):format(name, diff))
    else
      table.insert(left_out, "- " .. name)
    end
  end
  if #left_out > 0 then
    table.insert(out, "Also changed, but too long, generated or no text, so not shown here:\n\n" .. table.concat(left_out, "\n"))
  end
  return out
end

---@param folder string with the code of the review; Claude can read only what is in there
---@param where string path and lines, or that it is about everything
---@param about table see View:commented; or { files, description } for the whole change, with `file` if it is only about that one
return function(folder, where, about, title, question)
  local win, set = require("better-review.description").float("Claude is reading…", where, "close")
  local parts = about.files and all_prompt(about, title) or lines_prompt(where, about, title)
  table.insert(parts, "Answer briefly, in markdown without tables. My question:\n\n" .. question)
  local prompt = table.concat(parts, "\n\n")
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
