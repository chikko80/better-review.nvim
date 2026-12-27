-- The overview: a buffer with the open merge requests (on GitHub pull requests), below the Claude session that made them.
local forge_of = require("review.forge")
local agents = require("review.agents")
local keymap = require("review.keys")
local status = require("review.status")
local M = {}
local api = vim.api
local NAME = "review://overview"
local ns = api.nvim_create_namespace("review.overview")

---@type { repo: table, on: table, mrs: table[]?, sessions: table<string, table>, rows: table<integer, { mr: table?, session: table? }>, err: string? }
local shown -- there is one overview: a second :Review in another project takes its place

local function text_of(parts)
  return table.concat(vim.tbl_map(function(part)
    return part[1]
  end, parts))
end

local function width_of(parts)
  return vim.fn.strdisplaywidth(text_of(parts)) + 2 * (#parts - 1)
end

---Sets the `columns` of all. Each has parts: text and highlight group
---@param last fun(mr: table): string? the newest commit the user has reviewed
---@param sign string "!" or "#"
---@return integer[] wide
local function set_columns(mrs, last, sign)
  local wide = { 0, 0, 0 }
  for _, mr in ipairs(mrs) do
    local head = last(mr)
    mr.columns = {
      { { sign .. mr.iid } },
      { not head and { "○ to review", "ReviewMuted" } or head == mr.head and { "✓ reviewed", "ReviewGreen" } or { "● new commits", "ReviewYellow" } },
      require("review.merge").lines(mr.merge, mr.open),
    }
    for i, parts in ipairs(mr.columns) do
      wide[i] = math.max(wide[i], width_of(parts))
    end
  end
  return wide
end

---Switches one between draft and ready, after asking
local function toggle_draft(mr)
  local repo = shown.repo
  local draft, forge = not mr.merge.draft, forge_of(repo)
  local name = forge.sign .. mr.iid
  local question = (draft and "Make this a draft on %s?" or "Mark this as ready on %s, for everyone?"):format(forge.name)
  if vim.fn.confirm(("%s\n%s %s"):format(question, name, mr.title), "&Yes\n&No", 1) ~= 1 then
    return
  end
  local finish = status.start((draft and "Making %s a draft…" or "Marking %s as ready…"):format(name), false, forge.name)
  forge.set_draft(repo, mr.iid, draft, function(err)
    if err then
      return finish(("%s did not change %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
    end
    finish(("%s is %s"):format(name, draft and "a draft" or "ready"))
    M.load()
  end)
end

---Merges one that is ready, after asking
local function merge(mr)
  local repo, reviewed = shown.repo, shown.on.last(mr) == mr.head
  local iid, head, forge = mr.iid, mr.head, forge_of(repo)
  local name = forge.sign .. iid
  local function is_ready(now, say)
    local ready, lines = require("review.merge").is_ready(now.merge, now.open)
    if not ready then
      say(("Not merged, %s is not ready: %s"):format(name, text_of(lines)), vim.log.levels.WARN)
    end
    return ready
  end
  if not is_ready(mr, vim.notify) then
    return
  end
  local question = ("Merge this into %s%s? This cannot be undone.%s\n%s %s"):format(
    mr.target, mr.method and (" (%s)"):format(mr.method) or "", reviewed and "" or " You have not reviewed all of it.", name, mr.title)
  if vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then -- a hasty Enter does nothing
    return
  end
  local finish = status.start(("Merging %s…"):format(name), true, forge.name)
  M.load(function(load_err, mrs) -- the list may be old
    if load_err then
      return finish(("Not merged, %s could not be checked: %s"):format(name, load_err), vim.log.levels.ERROR)
    end
    local now = vim.iter(mrs):find(function(other)
      return other.iid == iid
    end)
    if not now then
      return finish(("Not merged, %s is not open any more"):format(name), vim.log.levels.WARN)
    elseif now.head ~= head or now.target ~= mr.target then
      return finish(("Not merged, %s has just changed: look at it again"):format(name), vim.log.levels.WARN)
    elseif not is_ready(now, finish) then
      return
    end
    forge.merge(repo, iid, head, function(err)
      if err then
        return finish(("%s did not merge %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
      end
      finish(("Merged %s into %s"):format(name, mr.target), nil, true)
      M.load()
    end, now.method)
  end)
end

---@return table[] in the order of the newest change, those without a session last
local function groups(mrs)
  local forge, out, by_name, rest = forge_of(shown.repo), {}, {}, { mrs = {} }
  for _, mr in ipairs(mrs) do
    local session = shown.sessions[forge.link(shown.repo, mr.iid)]
    local group = session and by_name[session.name] or not session and rest
    if not group then
      group = { session = session, mrs = {} }
      by_name[session.name] = group
      table.insert(out, group)
    end
    table.insert(group.mrs, mr)
  end
  if #rest.mrs > 0 then
    table.insert(out, rest)
  end
  return out
end

local function buffer()
  local buf = vim.fn.bufnr("^" .. NAME .. "$")
  return buf > 0 and api.nvim_buf_is_loaded(buf) and buf or nil
end

---@param back_to integer? where the cursor was when the user left
local function render(back_to)
  local buf = buffer()
  if not buf then
    return
  end
  local forge, hidden = forge_of(shown.repo), vim.g.review_hide_drafts == true
  local lines, marks, rows = {}, {}, {}
  ---@param parts { [1]: string, [2]: string? }[] text and highlight group
  local function add(parts, row)
    local text = ""
    for _, part in ipairs(parts) do
      if part[2] then
        table.insert(marks, { #lines, #text, #text + #part[1], part[2] })
      end
      text = text .. part[1]
    end
    lines[#lines + 1] = text
    rows[#lines] = row
  end

  add({ { (" Open %ss · %s"):format(forge.what, vim.fs.basename(shown.repo.path)), "ReviewPath" }, { hidden and "  no drafts" or "", "ReviewMuted" } })
  add({ { (" %s open · %s go to the Claude session · %s %s drafts · %s draft/ready · %s merge"):format(keymap.show("list_open"), keymap.show("session"),
    keymap.show("list_hide_drafts"), hidden and "show" or "hide", keymap.show("list_draft"), keymap.show("list_merge")), "ReviewMuted" } })
  if shown.err then
    add({ { " " .. (shown.mrs and "Not up to date: " or "") .. shown.err:gsub("%s*\n%s*", " "), "ReviewRed" } })
  end
  local mrs = vim.tbl_filter(function(mr)
    return not (hidden and mr.merge.draft)
  end, shown.mrs or {})
  if #mrs == 0 and (shown.mrs or not shown.err) then
    add({ { "" } })
    add({ { not shown.mrs and " Loading…" or #shown.mrs > 0 and " Only drafts" or (" No open %ss"):format(forge.what), "ReviewMuted" } })
  end
  local wide, all = set_columns(mrs, shown.on.last, forge.sign), groups(mrs)
  for _, group in ipairs(all) do
    local session = group.session
    add({ { "" } })
    if session then
      add({ { " " .. session.name, "ReviewHeader" }, { "  " }, agents.status(session) }, { session = session })
    elseif #all > 1 then
      add({ { " no Claude session", "ReviewMuted" } })
    end
    for _, mr in ipairs(group.mrs) do
      local parts = { { "   " } }
      for i, column in ipairs(mr.columns) do
        for _, part in ipairs(column) do
          vim.list_extend(parts, { part, { "  " } })
        end
        table.insert(parts, { (" "):rep(wide[i] - width_of(column)) })
      end
      table.insert(parts, { (mr.title:gsub("^Draft: ", "")) }) -- the column says draft
      table.insert(parts, { ("  (%s)"):format(mr.author), "ReviewMuted" })
      add(parts, { mr = mr, session = session })
    end
  end

  -- The cursor stays on its merge request, at first it is on the newest one
  local cursors = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local lnum = api.nvim_win_get_cursor(win)[1]
    cursors[win] = { lnum = lnum, iid = back_to or vim.tbl_get(shown.rows, lnum, "mr", "iid") }
  end
  local first = not next(shown.rows)
  shown.rows = rows
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  for win, cursor in pairs(cursors) do
    local at
    for lnum = 1, #lines do
      local mr = rows[lnum] and rows[lnum].mr
      if mr and (first and not at or not first and mr.iid == cursor.iid) then
        at = lnum
      end
    end
    api.nvim_win_set_cursor(win, { at or math.min(cursor.lnum, #lines), 0 })
  end
end

---Asks for the merge requests and the sessions again
---@param done fun(err: string?, mrs: table[]?)?
---@param tries integer? how often to ask again while GitHub is checking
function M.load(done, tries)
  local this = shown
  this.loads = (this.loads or 0) + 1
  local number, forge = this.loads, forge_of(this.repo)
  forge.open_mrs(this.repo, function(err, mrs)
    if done then
      done(err, mrs)
    end
    local function show()
      if this == shown and number == this.loads then -- else a later one is on its way
        this.err, this.mrs = err, mrs or this.mrs
        render()
      end
    end
    if err or #mrs == 0 then
      return show()
    end
    agents.sessions_of(vim.tbl_map(function(mr)
      return forge.link(this.repo, mr.iid)
    end, mrs), function(sessions)
      this.sessions = sessions
      show()
    end)
    -- GitHub only starts to look whether something can be merged when it is asked, and that takes some seconds
    tries = tries or 5
    if tries > 0 and vim.iter(mrs):any(function(mr)
      return mr.merge.by and require("review.merge").is_checking(mr.merge)
    end) then
      vim.defer_fn(function()
        if this == shown and number == this.loads and buffer() and #vim.fn.win_findbuf(buffer()) > 0 then
          M.load(nil, tries - 1)
        end
      end, 2000)
    end
  end)
end

---@param what "mr"|"session"
local function on_row(what, fn)
  return function()
    local row = shown.rows[vim.fn.line(".")] or {}
    if row[what] or row.mr then
      fn(row[what])
    end
  end
end

local keys = {
  { "n", "list_open", on_row("mr", function(mr) shown.on.open(mr) end), "open it" },
  { "n", "session", on_row("session", agents.go_to), "go to the Claude session that made it" },
  { "n", "list_hide_drafts", function()
    shown.on.hide_drafts(vim.g.review_hide_drafts ~= true)
    render()
  end, "hide drafts / show them" },
  { "n", "list_draft", on_row("mr", toggle_draft), "draft / ready" },
  { "n", "list_merge", on_row("mr", merge), "merge" },
  { "n", "close", function()
    local before = shown.before
    if before and api.nvim_buf_is_valid(before) and api.nvim_buf_get_name(before) ~= "" then
      api.nvim_win_set_buf(0, before)
    end
  end, "back to the file before" },
}

---Notes in a global whether it is on the screen, or a review that was opened from it: a session of nvim keeps that, but not this buffer.
---Not when the session is written: many write it when nvim closes, and there are no events then.
local function remember()
  local buf = buffer()
  vim.g.ReviewOverview = buf and vim.iter(api.nvim_list_wins()):any(function(win)
    local on_screen = api.nvim_win_get_buf(win)
    return on_screen == buf or vim.b[on_screen].review_from == buf
  end) and 1 or nil
end

local left -- the merge request the cursor was on when the user left

---The overview is in the current window now
local function enter()
  local options = { number = false, relativenumber = false, wrap = false, cursorline = true, signcolumn = "no", list = false, foldenable = false }
  for name, value in pairs(options) do
    vim.wo[api.nvim_get_current_win()][0][name] = value
  end
  vim.schedule(function() -- the cursor comes back after BufEnter
    if api.nvim_get_current_buf() == buffer() then
      remember()
      render(left) -- what was reviewed meanwhile
      left = nil
      M.load()
    end
  end)
end

local function create()
  local old = vim.fn.bufnr("^" .. NAME .. "$") -- :bdelete keeps the name
  if old > 0 then
    api.nvim_buf_delete(old, { force = true })
  end
  local buf = api.nvim_create_buf(true, true)
  api.nvim_buf_set_name(buf, NAME)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "hide", false
  vim.bo[buf].filetype, vim.bo[buf].undolevels, vim.bo[buf].modifiable = "review-overview", -1, false
  vim.b[buf].winbuf_include, vim.b[buf].winbuf_name = true, "Merge requests"
  for _, key in ipairs(keymap.resolve(keys)) do
    vim.keymap.set(key[1], key[2], key[3], { buffer = buf, nowait = true, desc = key[4] })
  end
  local group = api.nvim_create_augroup("review.overview", {})
  api.nvim_create_autocmd("BufLeave", { group = group, buffer = buf, callback = function()
    left = vim.tbl_get(shown.rows, vim.fn.line("."), "mr", "iid")
  end })
  api.nvim_create_autocmd({ "BufEnter", "FocusGained" }, { group = group, callback = function()
    if api.nvim_get_current_buf() == buf then
      enter()
    end
  end })
  api.nvim_create_autocmd({ "BufEnter", "WinClosed" }, { group = group, callback = vim.schedule_wrap(remember) })
  return buf
end

---Shows the overview and puts the cursor in it
---@param on { last: fun(mr: table): string?, hide_drafts: fun(on: boolean), open: fun(mr: table) }
function M.show(repo, on)
  require("review.colors").setup()
  if not shown or shown.repo.host ~= repo.host or shown.repo.path ~= repo.path then
    shown = { repo = repo, on = on, sessions = {}, rows = {} }
  end
  local buf = buffer() or create()
  local win = vim.fn.win_findbuf(buf)[1]
  if not win then
    win = require("review.view").find_window()
    shown.before = api.nvim_win_get_buf(win)
  end
  api.nvim_set_current_win(win)
  api.nvim_win_set_buf(win, buf)
  enter() -- also without BufEnter: while a session is loaded there are no events, and if the user is here already
end

return M
