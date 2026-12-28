-- Asks Claude about some lines or the whole change, and shows the answer in a floating window.
local claude = require("better-review.claude")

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

local START = "I am reviewing a change: %s. My question is about %s%s. The code of the change is in the current folder; look there for what you need."
local START_WHOLE = "I am reading code, not a change of it. My question is about %s. The code is in the current folder; look there for what you need."

---What Claude has to know for a question about some lines
local function lines_prompt(where, about, title)
  if about.file.whole then
    return { START_WHOLE:format(where), "```\n" .. code(about) .. "\n```" }
  end
  local diff = claude.changes(about.file)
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
  return vim.list_extend(out, claude.about(about.files, about.description))
end

---@param folder string with the code of the review; Claude can read only what is in there
---@param where string path and lines, or that it is about everything
---@param about table see View:commented; or { files, description } for the whole change, with `file` if it is only about that one
return function(folder, where, about, title, question)
  local win, set = require("better-review.description").float("Claude is reading…", where, "close")
  local parts = about.files and all_prompt(about, title) or lines_prompt(where, about, title)
  table.insert(parts, "Answer briefly, in markdown without tables. My question:\n\n" .. question)
  local prompt = table.concat(parts, "\n\n")
  local process = claude.run(folder, prompt, nil, function(err, answer)
    if vim.api.nvim_win_is_valid(win) then
      set("**" .. question:gsub("%s+", " ") .. "**\n\n" .. (err and "No answer: " .. err or answer))
    end
  end)
  if process then
    vim.api.nvim_create_autocmd("WinClosed", { pattern = tostring(win), once = true, callback = function()
      process:kill("sigterm")
    end })
  end
end
