-- The chat about a review: one Claude session per review, which is asked one question after the other. It goes on while
-- its window is closed, or the review. What it says is saved with the review.
local claude = require("better-review.claude")
local description = require("better-review.description")
local store = require("better-review.store")
local M = {}

local TICK = 100 -- ms, for the moving sign and new text
local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

---@class review.Question
---@field where string? what was selected: path and lines, or a comment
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
---@field chapters string? the ones that the session knows
---@field questions review.Question[]
---@field queue table[] those without an answer; the first one is being asked
---@field on_change fun(question: review.Question)? set while the review is open
---@field on_tick fun()? the same, called often while Claude is working
---@field live { doing: string, text: string, since: integer }? what it does right now, and the answer so far
---@field drawn table<review.Question, table[]>? rows of answers, for M.rows while Claude is working
---@field timer uv.uv_timer_t?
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
    chats[id] = { id = id, session = saved.session, head = saved.head, chapters = saved.chapters, questions = saved.questions or {}, queue = {} }
  end
  return chats[id]
end

local function save(chat)
  store.write(chat.id, "chat", { session = chat.session, head = chat.head, chapters = chat.chapters, questions = chat.questions })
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

---What the user has selected: Claude knows the change already
---@param about { file: table?, line: integer?, thread: table? } see View:commented
local function place_of(where, about)
  if about.thread then
    local notes = vim.tbl_map(function(note)
      return ("%s: %s"):format(note.author, note.body)
    end, about.thread.notes)
    return ("My question is about %s:\n\n%s"):format(where, table.concat(notes, "\n\n"))
  elseif not about.line then
    return ("My question is about the file %s."):format(where)
  end
  return ("My question is about %s%s:\n```\n%s\n```"):format(where,
    about.side == "old" and not about.first and " of the old version, which may be removed now" or "", code(about))
end

---@param job table see M.ask
---@return string[]
local function all_of(job)
  if not job.whole then
    return claude.about(job.files, job.description)
  end
  return { "It is about these files, read them when you need them:\n\n" .. table.concat(vim.tbl_map(function(file)
    return "- " .. file.path
  end, job.files), "\n") }
end

---The whole change goes along once, then only the question and what is selected
---@return string
local function prompt_of(chat, job)
  local question, out = job.question, {}
  if not chat.session then
    table.insert(out, (job.whole and "I am reading code, not a change of it." or ("I am reviewing a change: %s."):format(job.title))
      .. " The code is in the current folder; look there for what you need. I will ask you one or more questions, and sometimes point at a place in the code."
      .. " Answer each one briefly, in markdown without tables."
      .. " Name places in the code like `path/from/this/folder.lua:12`.")
    vim.list_extend(out, all_of(job))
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
    table.insert(out, "The code has changed since my last question. What you read before may be old. This is how it is now:")
    vim.list_extend(out, all_of(job))
  end
  if job.chapters and not (chat.session and chat.chapters == job.chapters) then
    table.insert(out, job.chapters)
  end
  if job.about then
    table.insert(out, place_of(question.where, job.about))
  end
  table.insert(out, "My question:\n\n" .. question.text)
  return table.concat(out, "\n\n")
end

local function ask_next(chat)
  local job = chat.queue[1]
  if chat.busy or not job then
    return
  end
  chat.busy = true
  local question = job.question
  chat.live = { doing = "Thinking", text = "", since = vim.uv.now() }
  chat.timer = assert(vim.uv.new_timer())
  chat.timer:start(TICK, TICK, vim.schedule_wrap(function()
    if chat.on_tick and chat.live and not chat.gone then
      chat.on_tick()
    end
  end))
  chat.process = claude.run(job.folder, prompt_of(chat, job), nil, function(err, answer, session)
    chat.timer:close()
    chat.busy, chat.process, chat.live, chat.timer = false, nil, nil, nil
    if chat.gone then
      return
    elseif err and chat.session and err:find("No conversation found", 1, true) then -- Claude Code deletes old ones
      chat.session = nil
      return ask_next(chat)
    end
    table.remove(chat.queue, 1)
    question.answer, question.err = answer, err
    if not err then
      chat.session, chat.head, chat.chapters = session, question.head, job.chapters
    end
    save(chat)
    if chat.on_change then
      chat.on_change(question)
    else
      vim.notify(("%s: the answer to your question is ready"):format(job.title))
    end
    ask_next(chat)
  end, { session = chat.session, on_step = function(doing, text)
    if chat.live then
      chat.live.doing, chat.live.text = doing, text
    end
  end })
end

---@param chat review.Chat
---@param question review.Question
---@param job { folder: string, title: string, description: string?, files: table[], whole: boolean?, about: table?, chapters: string? } folder:
---Claude can read only what is in there; about: what is selected, see View:commented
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
---@param live boolean? only what Claude does right now is new
---@return { text: string, marks: table[], question: review.Question?, place: table? }[] rows place: where Enter goes to, if not to one of the marks
function M.rows(chat, width, head, find, live)
  local rows = {}
  chat.drawn = live and chat.drawn or {}
  local function add(text, group, question, place)
    table.insert(rows, { text = text, marks = text ~= "" and { { from = 0, to = #text, group = group } } or {}, question = question, place = place })
  end
  local function changed()
    local text = "── the code has changed "
    add(" " .. text .. ("─"):rep(math.max(0, width - 2 - vim.fn.strdisplaywidth(text))), "ReviewYellow")
    add("")
  end
  local ask = require("better-review.keys").show("ask")
  if #chat.questions == 0 then
    for _, part in ipairs(require("better-review.threads").wrap(("No questions yet. %s asks Claude. It knows the whole change. To ask about a file, go to its name; about lines or a comment, select them first (V). %s can give an answer to an agent that fixes it."):format(ask, require("better-review.keys").show("send")), math.max(10, width - 2))) do
      add(" " .. part, "ReviewMuted")
    end
    return rows
  end
  ---@param drawn table[]?
  local function answer(question, text, drawn)
    add(" Claude", "ReviewGreen", question)
    if not drawn then
      drawn = {}
      for _, row in ipairs(description.rows(text, width - 1)) do
        mark_places(row, find)
        table.insert(drawn, { text = row.text, marks = row.marks, question = question })
      end
    end
    vim.list_extend(rows, drawn)
    return drawn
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
      chat.drawn[question] = answer(question, question.answer, chat.drawn[question])
    elseif question.err then
      for _, part in ipairs(require("better-review.threads").wrap("No answer: " .. question.err:gsub("%s+", " "), math.max(10, width - 2))) do
        add(" " .. part, "ReviewRed", question)
      end
    else
      local now = chat.queue[1] and chat.queue[1].question == question and chat.live
      if now and vim.trim(now.text) ~= "" then
        answer(question, now.text)
        add("", nil, question)
      end
      local passed = now and vim.uv.now() - now.since or 0
      local doing = now and (" %s %s · %ds"):format(SPINNER[math.floor(passed / TICK) % #SPINNER + 1], now.doing:gsub("%s+", " "), math.floor(passed / 1000))
      add(doing and vim.fn.strcharpart(doing, 0, width - 1) or " ○ waits for the one before", "ReviewMuted", question)
    end
    add("")
  end
  if chat.questions[#chat.questions].head ~= head then
    changed()
  end
  return rows
end

return M
