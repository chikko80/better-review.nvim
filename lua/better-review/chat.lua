-- The chat about a review: one Claude session per review, which is asked one question after the other. It goes on while
-- its window is closed, or the review. What it says is saved with the review.
local claude = require("better-review.claude")
local description = require("better-review.description")
local store = require("better-review.store")
local M = {}

---@class review.Question
---@field where string? path and lines, or that it is about everything; nil: goes on with what was said
---@field path string?
---@field side "old"|"new"|nil
---@field line integer?
---@field text string
---@field answer string?
---@field err string?
---@field head string? the commit it was asked about

---@class review.Chat
---@field id string of the review
---@field session string? of Claude Code
---@field head string? what the session knows is from this commit
---@field known table<string, true> files whose changes it has, and "description"
---@field questions review.Question[]
---@field queue table[] those without an answer; the first one is being asked
---@field on_change fun(question: review.Question)? set while the review is open
---@field process vim.SystemObj?
---@field busy boolean?
---@field gone boolean?

local chats = {} ---@type table<string, review.Chat> by review

---@return review.Chat
function M.of(id)
  if not chats[id] then
    -- shortcut: two nvims with the same review open overwrite each other's questions; read the file again before saving once that happens
    local saved = store.read(id, "chat")
    for _, question in ipairs(saved.questions or {}) do
      if not question.answer and not question.err then -- nvim was closed
        question.err = "it was stopped, ask again"
      end
    end
    chats[id] = { id = id, session = saved.session, head = saved.head, known = saved.known or {}, questions = saved.questions or {}, queue = {} }
  end
  return chats[id]
end

local function save(chat)
  store.write(chat.id, "chat", {
    session = chat.session, head = chat.head, known = next(chat.known) and chat.known or vim.empty_dict(), questions = chat.questions,
  })
end

---Forgets all that was said
function M.clear(id)
  local chat = chats[id]
  if chat then
    chat.gone = true
    if chat.process then
      chat.process:kill("sigterm")
    end
  end
  chats[id] = nil
  store.write(id, "chat", vim.empty_dict())
end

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

---What Claude has to know for a question about some lines
---@param known table<string, true>
local function about_lines(where, about, known)
  local file = about.file
  local out = {
    ("My question is about %s%s:"):format(where, about.side == "old" and not about.first and " of the old version, lines that may be removed now" or ""),
    "```\n" .. code(about) .. "\n```",
  }
  if not file.whole and not known[file.path] then
    known[file.path] = true
    local diff = claude.changes(file)
    table.insert(out, #diff < 50000 and "All changes of that file:\n\n```diff\n" .. diff .. "```" or "The changes of that file are too long to show here.")
  end
  return out
end

---The same for the whole change, or one file of it
---@param known table<string, true>
local function about_files(where, about, known)
  local files = about.files
  if files[1] and files[1].whole then -- it can read them itself
    return { "My question is about these files, read them first:\n\n" .. table.concat(vim.tbl_map(function(file)
      return "- " .. file.path
    end, files), "\n") }
  end
  local out = { ("My question is about %s."):format(about.file and "the file " .. where or where) }
  local new = vim.tbl_filter(function(file)
    return not known[file.path]
  end, files)
  vim.list_extend(out, claude.about(new, not known.description and about.description or nil))
  known.description = true
  for _, file in ipairs(new) do
    known[file.path] = true
  end
  return out
end

---@return string prompt
---@return table<string, true> known what the session knows after it
local function prompt_of(chat, job)
  local question, about = job.question, job.about
  local known, out = vim.deepcopy(chat.known), {}
  if not chat.session then
    known = {}
    table.insert(out, (job.whole and "I am reading code, not a change of it." or ("I am reviewing a change: %s."):format(job.title))
      .. " The code is in the current folder; look there for what you need. I will ask you one or more questions."
      .. " Answer each one briefly, in markdown without tables. Name places in the code like `path/from/this/folder.lua:12`.")
    local before = {}
    for _, one in ipairs(chat.questions) do -- the session is gone, but not what was said
      if one.answer then
        table.insert(before, ("My question%s:\n%s\n\nYour answer:\n%s"):format(one.where and " about " .. one.where or "", one.text, one.answer))
      end
    end
    if #before > 0 then
      table.insert(out, "This is what we said before:\n\n" .. table.concat(before, "\n\n"))
    end
  elseif chat.head ~= question.head then
    known = {}
    table.insert(out, "The code has changed since my last question. What you read before may be old, so look at it again.")
  end
  if about then
    vim.list_extend(out, about.files and about_files(question.where, about, known) or about_lines(question.where, about, known))
  end
  table.insert(out, "My question:\n\n" .. question.text)
  return table.concat(out, "\n\n"), known
end

local function ask_next(chat)
  local job = chat.queue[1]
  if chat.busy or not job then
    return
  end
  chat.busy = true
  local question = job.question
  local prompt, known = prompt_of(chat, job)
  chat.process = claude.run(job.folder, prompt, nil, function(err, answer, session)
    chat.busy, chat.process = false, nil
    if chat.gone then
      return
    elseif err and chat.session and err:find("No conversation found", 1, true) then -- Claude Code deletes old ones
      chat.session = nil
      return ask_next(chat)
    end
    table.remove(chat.queue, 1)
    question.answer, question.err = answer, err
    if not err then
      chat.session, chat.head, chat.known = session, question.head, known
    end
    save(chat)
    if chat.on_change then
      chat.on_change(question)
    else
      vim.notify(("%s: the answer to your question is ready"):format(job.title))
    end
    ask_next(chat)
  end, { session = chat.session })
end

---@param chat review.Chat
---@param question review.Question
---@param job { folder: string, title: string, whole: boolean?, about: table? } folder: Claude can read only what is in there;
---about: see View:commented; or { files, description } for the whole change, with `file` if it is only about that one
function M.ask(chat, question, job)
  table.insert(chat.questions, question)
  table.insert(chat.queue, vim.tbl_extend("error", { question = question }, job))
  save(chat)
  ask_next(chat)
end

---Marks the places in the code that an answer names
---@param find fun(path: string): string? the path in the folder of the review
local function mark_places(row, find)
  local at = 1
  while true do
    local from, path, line, to = row.text:match("()([^%s`'\"()%[%],:]+):(%d+)()", at)
    if not from then
      return
    end
    path = find(path)
    if path then
      table.insert(row.marks, { from = from - 1, to = to - 1, group = "ReviewLink", place = { path = path, side = "new", line = tonumber(line) } })
    end
    at = to
  end
end

---What the window shows
---@param chat review.Chat
---@param width integer
---@param head string? the commit on the screen
---@param find fun(path: string): string?
---@return { text: string, marks: table[], question: review.Question?, place: table? }[] rows place: where Enter goes to, if not to one of the marks
function M.rows(chat, width, head, find)
  local rows = {}
  local function add(text, group, question, place)
    table.insert(rows, { text = text, marks = text ~= "" and { { from = 0, to = #text, group = group } } or {}, question = question, place = place })
  end
  local function changed()
    local text = "── the code has changed "
    add(" " .. text .. ("─"):rep(math.max(0, width - 2 - vim.fn.strdisplaywidth(text))), "ReviewYellow")
    add("")
  end
  local ask = require("better-review.keys").show("answer")
  if #chat.questions == 0 then
    for _, part in ipairs(require("better-review.threads").wrap(("No questions yet. %s asks Claude: about the lines you selected, on the name of a file about that file, in here about nothing special, and anywhere else about everything."):format(ask), math.max(10, width - 2))) do
      add(" " .. part, "ReviewMuted")
    end
    return rows
  end
  for i, question in ipairs(chat.questions) do
    local before = chat.questions[i - 1]
    if before and before.head ~= question.head then
      changed()
    end
    local place = question.path and { path = question.path, side = question.side, line = question.line, asked = true } or nil
    add(" You" .. (question.where and " · " .. question.where or ""), "ReviewPath", question, place)
    for _, row in ipairs(description.rows(question.text, width - 1)) do
      table.insert(rows, { text = row.text, marks = row.marks, question = question, place = place })
    end
    add("", nil, question)
    if question.answer then
      add(" Claude", "ReviewGreen", question)
      for _, row in ipairs(description.rows(question.answer, width - 1)) do
        mark_places(row, find)
        table.insert(rows, { text = row.text, marks = row.marks, question = question })
      end
    elseif question.err then
      for _, part in ipairs(require("better-review.threads").wrap("No answer: " .. question.err:gsub("%s+", " "), math.max(10, width - 2))) do
        add(" " .. part, "ReviewRed", question)
      end
    else
      local reading = chat.queue[1] and chat.queue[1].question == question
      add(reading and " ↻ Claude is reading…" or " ○ waits for the one before", "ReviewMuted", question)
    end
    add("")
  end
  if chat.questions[#chat.questions].head ~= head then
    changed()
  end
  return rows
end

return M
