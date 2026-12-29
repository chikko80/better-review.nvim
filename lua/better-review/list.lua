-- The overview: a buffer with the open merge requests (on GitHub pull requests), below the Claude session that made them.
-- That of all projects has them below their project, with the session behind them.
local forge_of = require("better-review.forge")
local agents = require("better-review.agents")
local chapters = require("better-review.chapters")
local keymap = require("better-review.keys")
local git = require("better-review.git")
local status = require("better-review.status")
local stacks = require("better-review.stacks")
local store = require("better-review.store")
local M = {}
local api = vim.api
local NAME = "review://overview"
local ns = api.nvim_create_namespace("better-review.overview")

---@class review.Project
---@field repo table
---@field mrs table[]? nil: not loaded yet
---@field at integer? when they were loaded
---@field fresh boolean? by this nvim, so not only the list of the last time
---@field err string?
---@field loads integer?

---`closed`: those that are merged or closed. `other`: the list of the open ones for it, and the other way round; `at`: link of the one the cursor was on there
---@type { all: boolean, popup: boolean, closed: boolean?, other: table?, at: string?, projects: review.Project[], on: table, sessions: table<string, table>, rows: table<integer, { mr: table?, project: review.Project?, session: table? }>, filter: string?, wanted: string?, running: integer, err: string?, before: integer? }
local shown -- there is one overview: a second :Review in another project takes its place

local function text_of(parts)
  return table.concat(vim.tbl_map(function(part)
    return part[1]
  end, parts))
end

local function width_of(parts)
  return vim.fn.strdisplaywidth(text_of(parts)) + 2 * (#parts - 1)
end

---@param text string
---@param wide integer
local function cut(text, wide)
  if vim.fn.strdisplaywidth(text) <= wide then
    return text
  end
  return vim.fn.strcharpart(text, 0, wide - 1) .. "…"
end

---Adds to a stack how many are `reviewed`, the `next` one to review, and whether not all are from the same session (`mixed`)
local function look_at(stack, repo)
  if stack.reviewed then
    return -- done
  end
  stack.reviewed = 0
  local first
  for i, mr in ipairs(stack.mrs) do
    if mr.head and shown.on.last(repo, mr) == mr.head then
      stack.reviewed = stack.reviewed + 1
    else
      stack.next = stack.next or mr
    end
    local session = shown.sessions[forge_of(repo).link(repo, mr.iid)]
    first = i == 1 and session or first
    stack.mixed = stack.mixed or (session and session.name) ~= (first and first.name)
  end
end

---Puts each stack together, where the newest change in it is
local function in_stacks(entries)
  local out, seen = {}, {}
  for _, entry in ipairs(entries) do
    local stack = entry.place and entry.place.stack
    if not stack then
      table.insert(out, entry)
    elseif not seen[stack] then
      seen[stack] = true
      local own = vim.tbl_filter(function(other) return other.place and other.place.stack == stack end, entries)
      table.sort(own, function(a, b) return a.place.at < b.place.at end)
      vim.list_extend(out, own)
    end
  end
  return out
end

---@return { [1]: string, [2]: string }? text and highlight group, nil if nobody has approved it
local function approval(mr)
  local count = mr.approvals or 0 -- a list from an older version has none
  if count > 0 then
    return mr.approved and { "✓ approved", "ReviewGreen" } or { ("● %d approval%s"):format(count, count == 1 and "" or "s"), "ReviewYellow" }
  end
end

local CHAPTERS = {
  reading = { "↻ chapters", "ReviewBlue" }, failed = { "✗ chapters", "ReviewRed" },
  current = { "✓ chapters", "ReviewGreen" }, old = { "● old chapters", "ReviewYellow" },
}

---@param row { mr: table, project: review.Project }
---@return string? state see chapters.state
---@return string? err
local function chapters_of(row)
  return chapters.state(shown.on.id(row.project.repo, row.mr.iid), row.mr.head)
end

---The merge requests to show, with their `columns`. Each has parts: text and highlight group
---@return { mr: table, project: review.Project, session: table?, place: review.Place?, columns: table[] }[]
---@return integer[] wide
local function entries_of(projects, hide_drafts)
  local wide, entries = { 0, 0, 0 }, {}
  for _, project in ipairs(projects) do
    local forge = forge_of(project.repo)
    local places = shown.closed and {} or stacks.of(project.mrs or {}) -- a branch name may have been used again
    for _, place in pairs(places) do
      look_at(place.stack, project.repo)
    end
    for _, mr in ipairs(project.mrs or {}) do
      if not (hide_drafts and mr.merge.draft) then
        table.insert(entries, { mr = mr, project = project, session = shown.sessions[forge.link(project.repo, mr.iid)], place = places[mr.iid] })
      end
    end
  end
  for _, entry in ipairs(entries) do
    local mr, head = entry.mr, shown.on.last(entry.project.repo, entry.mr)
    entry.columns = {
      { { forge_of(entry.project.repo).sign .. mr.iid } },
      vim.list_extend({ not head and { shown.closed and "○ not reviewed" or "○ to review", "ReviewMuted" } or head == mr.head and { "✓ reviewed", "ReviewGreen" } or { "● new commits", "ReviewYellow" } }, vim.iter({ approval(mr) or false, CHAPTERS[chapters_of(entry)] or false }):filter(function(part) return part end):totable()),
      require("better-review.merge").lines(mr.merge, mr.open, entry.place and entry.place.below ~= nil),
    }
    for i, parts in ipairs(entry.columns) do
      wide[i] = math.max(wide[i], width_of(parts))
    end
  end
  return in_stacks(entries), wide
end

local function title_of(entry)
  local title, place = entry.mr.title:gsub("^Draft: ", ""), entry.place -- the column says draft
  local depth, tag = place and place.depth or 0, place and place.stack.tag
  if tag then -- the line above the stack says it
    title = title:gsub("%s*" .. vim.pesc("[" .. tag .. "]"), "", 1):gsub("^%s+", "")
  end
  return (depth > 0 and ("  "):rep(depth - 1) .. "└ " or "") .. title
end

---Switches one between draft and ready
local function toggle_draft(row)
  local mr, repo = row.mr, row.project.repo
  if shown.closed then
    return vim.notify(("%s%d is %s"):format(forge_of(repo).sign, mr.iid, mr.merge.state), vim.log.levels.WARN)
  end
  local draft, forge = not mr.merge.draft, forge_of(repo)
  local name = forge.sign .. mr.iid
  local finish = status.start((draft and "Making %s a draft…" or "Marking %s as ready…"):format(name), forge.name)
  forge.set_draft(repo, mr.iid, draft, function(err)
    if err then
      return finish(("%s did not change %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
    end
    finish(("%s is %s"):format(name, draft and "a draft" or "ready"))
    M.load({ row.project })
  end)
end

local function merge(row)
  local repo = row.project.repo
  require("better-review.merge").run(repo, row.mr, shown.on.last(repo, row.mr) == row.mr.head, function(cb)
    M.load({ row.project }, cb)
  end, function()
    M.load({ row.project })
  end)
end

local watching = false
---While Claude reads some of them: looks every 2 seconds whether it is done
local function watch()
  local function reading()
    return vim.tbl_filter(function(row) return row.mr and chapters_of(row) == "reading" end, vim.tbl_values(shown.rows))
  end
  local before = reading()
  if watching or #before == 0 then
    return
  end
  watching = true
  vim.defer_fn(function()
    watching = false
    local buf = vim.fn.bufnr("^" .. NAME .. "$")
    if buf < 0 or #vim.fn.win_findbuf(buf) == 0 then
      return -- the next render() goes on
    elseif #reading() ~= #before and vim.fn.mode() == "n" then
      for _, row in ipairs(before) do
        local state, err = chapters_of(row)
        if state == "failed" then
          vim.notify(("No chapters for %s%d: %s"):format(forge_of(row.project.repo).sign, row.mr.iid, err), vim.log.levels.ERROR)
        end
      end
      M.render()
    end
    watch()
  end, 2000)
end

---@param rows table[]
local function chapterize(rows)
  local todo = vim.tbl_filter(function(row) return chapters_of(row) ~= "reading" end, rows)
  if #todo == 0 then
    return vim.notify("Claude is still chapterizing", vim.log.levels.WARN)
  end
  local err = chapters.start(vim.tbl_map(function(row)
    return { id = shown.on.id(row.project.repo, row.mr.iid), repo = row.project.repo, iid = row.mr.iid }
  end, todo))
  if err then
    vim.notify("Claude could not be started: " .. err, vim.log.levels.ERROR)
  end
  M.render()
end

---@return string? why it cannot be approved yet
local function unseen(row)
  local seen = shown.on.last(row.project.repo, row.mr)
  return not seen and "not reviewed yet" or seen ~= row.mr.head and "new commits since your review" or nil
end

local function approve(row)
  local repo, mr, why = row.project.repo, row.mr, unseen(row)
  if why then
    return vim.notify(("Not approved, %s%d: %s"):format(forge_of(repo).sign, mr.iid, why), vim.log.levels.WARN)
  end
  require("better-review.merge").approve(repo, mr.iid, mr.head, function()
    M.load({ row.project })
  end)
end

---@return { session: table?, mixed: boolean?, entries: table[] }[] in the order of the newest change, those without a session last.
---A stack that several sessions made is `mixed`, and has a group of its own
local function by_session(entries)
  local out, by_name, rest = {}, {}, { entries = {} }
  for _, entry in ipairs(entries) do
    local session = entry.session
    local stack = entry.place and entry.place.stack.mixed and entry.place.stack or nil
    local key = stack or session and session.name
    local group = not key and rest or by_name[key]
    if not group then
      group = { session = not stack and session or nil, mixed = stack ~= nil, entries = {} }
      by_name[key] = group
      table.insert(out, group)
    end
    table.insert(group.entries, entry)
  end
  if #rest.entries > 0 then
    table.insert(out, rest)
  end
  return out
end

local function buffer()
  local buf = vim.fn.bufnr("^" .. NAME .. "$")
  return buf > 0 and api.nvim_buf_is_loaded(buf) and buf or nil
end

---Whether a line has all words of the filter, in any order. `!draft`: not that word, but `!98` is a merge request.
---@param text string
---@param filter string
local function matches(text, filter)
  text = text:lower()
  return vim.iter(filter:lower():gmatch("%S+")):all(function(word)
    local without = word:match("^!(%D.*)")
    return (text:find(without or word, 1, true) ~= nil) == not without
  end)
end

---Whether the list is old, and a new one is on its way
---@return { [1]: string, [2]: string } text and highlight group
local function freshness()
  local oldest, failed, waiting = nil, false, shown.running > 0
  for _, project in ipairs(shown.projects) do
    failed = failed or project.err ~= nil
    waiting = waiting or not project.fresh and not project.err -- it is asked for in a moment
    if project.mrs then
      oldest = math.min(oldest or math.huge, project.at or 0)
    end
  end
  local time = oldest and os.date(os.date("%x", oldest) == os.date("%x") and "%H:%M" or "%d %b %H:%M", oldest)
  if waiting then
    return { time and ("↻ old list from %s, loading the new one…"):format(time) or "↻ loading…", "ReviewYellow" }
  elseif failed or shown.err then
    return { time and ("✗ not up to date, list from %s"):format(time) or "✗ not loaded", "ReviewRed" }
  end
  return { time and ("✓ up to date, %s"):format(time) or "", "ReviewGreen" }
end

---@param row table? see shown.rows
---@return string?
local function link_of(row)
  return row and row.mr and forge_of(row.project.repo).link(row.project.repo, row.mr.iid)
end

---@param back_to string? link of the one the cursor was on when the user left
---@param to_top boolean? cursor on the first one
---@param scroll_up boolean? as far as the cursor allows it
local function render(back_to, to_top, scroll_up)
  local buf = buffer()
  if not buf then
    return
  end
  local closed = shown.closed == true
  local hidden, projects = vim.g.review_hide_drafts == true and not closed, shown.projects
  local what = shown.all and "merge request" or forge_of(projects[1].repo).what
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
  local function add_error(err, old)
    add({ { " " .. (old and "Not up to date: " or "") .. err:gsub("%s*\n%s*", " "), "ReviewRed" } })
  end

  add({ { (" %s %ss · %s"):format(closed and "Merged and closed" or "Open", what, shown.all and "all projects" or vim.fs.basename(projects[1].repo.path)), "ReviewPath" }, { "  " }, freshness(), { hidden and "  no drafts" or "", "ReviewMuted" },
    { shown.filter and ("  filter: %s"):format(shown.filter) or "", "ReviewYellow" }, { shown.filter and ("  %s shows all"):format(keymap.show("list_show_all")) or "", "ReviewMuted" } })
  add({ { (" %s open · %s menu · %s filter · %s go to the Claude session"):format(keymap.show("list_open"), keymap.show("list_menu"), keymap.show("list_filter"), keymap.show("session"))
    .. (closed and "" or (" · %s %s drafts"):format(keymap.show("list_hide_drafts"), hidden and "show" or "hide"))
    .. (" · %s %s"):format(keymap.show("list_closed"), closed and "the open ones" or "merged and closed"), "ReviewMuted" } })
  if shown.err then
    add_error(shown.err)
  end
  local entries, wide = entries_of(projects, hidden)
  local any = #entries > 0
  if shown.filter and any then
    entries = vim.tbl_filter(function(entry)
      local session = entry.session
      local words = { entry.mr.title, entry.mr.author, session and session.name .. " " .. agents.status(session)[1] or "no Claude session",
        shown.all and vim.fs.basename(entry.project.repo.path) or "", entry.place and entry.place.stack.name or "" }
      return matches(table.concat(vim.list_extend(words, vim.tbl_map(text_of, entry.columns)), " "), shown.filter)
    end, entries)
  end

  ---@param title_wide integer? puts the session behind the title, which gets so much room
  ---@param edge string? the line that holds a stack together
  local function add_entry(entry, title_wide, edge)
    local parts = { { ("  %s "):format(edge or " "), "ReviewBlue" } }
    for i, column in ipairs(entry.columns) do
      for _, part in ipairs(column) do
        vim.list_extend(parts, { part, { "  " } })
      end
      table.insert(parts, { (" "):rep(wide[i] - width_of(column)) })
    end
    local title, author = title_of(entry), ("  (%s)"):format(entry.mr.author)
    if title_wide then
      title = cut(title, math.max(10, title_wide - vim.fn.strdisplaywidth(author)))
    end
    vim.list_extend(parts, { { title }, { author, "ReviewMuted" } })
    if title_wide and entry.session then
      local state = agents.status(entry.session)
      vim.list_extend(parts, { { (" "):rep(title_wide - vim.fn.strdisplaywidth(title .. author) + 2) }, { entry.session.name, "ReviewHeader" }, { " · " .. state[1], state[2] } })
    end
    add(parts, { mr = entry.mr, project = entry.project, session = entry.session })
  end

  -- With the sessions behind them, the titles get the room that is left, so that the sessions are in one column and on the screen
  local titles, sessions = 0, 0
  for _, entry in ipairs(entries) do
    titles = math.max(titles, vim.fn.strdisplaywidth(title_of(entry) .. entry.mr.author) + 4)
    sessions = math.max(sessions, entry.session and vim.fn.strdisplaywidth(entry.session.name .. agents.status(entry.session)[1]) + 5 or 0)
  end
  local win = vim.fn.win_findbuf(buf)[1]
  local room = (win and api.nvim_win_get_width(win) or vim.o.columns) - 4 - wide[1] - wide[2] - wide[3] - 6 - sessions - 1
  titles = math.min(titles, math.max(30, room))

  ---The ones below a heading. Each stack has a name, and a line on the left
  ---@param title_wide integer? see add_entry
  local function add_entries(list, title_wide)
    local alone, stacked = {}, {}
    for _, entry in ipairs(list) do
      table.insert(entry.place and stacked or alone, entry)
    end
    list = vim.list_extend(alone, stacked)
    local function stack_at(i)
      return list[i] and list[i].place and list[i].place.stack
    end
    for i, entry in ipairs(list) do
      local stack = stack_at(i)
      if stack and stack ~= stack_at(i - 1) then
        local go_on = stack.next and (" · %s with %s%d"):format(stack.reviewed == 0 and "start" or "go on", forge_of(entry.project.repo).sign, stack.next.iid) or ""
        add({ { "  ┌ " .. stack.name, "ReviewBlue" }, { (" · %d %ss · %d reviewed%s"):format(#stack.mrs, forge_of(entry.project.repo).what, stack.reviewed, go_on), "ReviewMuted" } })
      end
      add_entry(entry, title_wide, stack and (stack == stack_at(i + 1) and "│" or "└"))
    end
  end

  if shown.all then
    local none = {}
    for _, project in ipairs(projects) do
      local own = vim.tbl_filter(function(entry) return entry.project == project end, entries)
      local name = vim.fs.basename(project.repo.path)
      if #own > 0 or project.err and not shown.filter then
        add({ { "" } })
        add({ { " " .. name, "ReviewHeader" }, { #own > 0 and "  " .. #own or "", "ReviewMuted" } })
        if project.err then
          add_error(project.err, project.mrs)
        end
        add_entries(own, titles)
      elseif project.mrs and not shown.filter then
        table.insert(none, name)
      end
    end
    if #none > 0 then
      add({ { "" } })
      add({ { (closed and " Nothing merged or closed: " or hidden and " Only drafts, or nothing open: " or " Nothing open: ") .. table.concat(none, ", "), "ReviewMuted" } })
    elseif #projects == 0 and shown.running == 0 then
      add({ { "" } })
      add({ { " No projects. Put their folders in vim.g.review_projects", "ReviewMuted" } })
    end
  else
    local project = projects[1]
    if project.err then
      add_error(project.err, project.mrs)
    end
    if not any and (project.mrs or not project.err) then
      add({ { "" } })
      add({ { not project.mrs and " Loading…" or #project.mrs > 0 and " Only drafts" or (closed and " No merged or closed %ss" or " No open %ss"):format(what), "ReviewMuted" } })
    end
    if closed and #entries > 0 then -- the last changed first, not by session
      add({ { "" } })
      add_entries(entries, titles)
    end
    for _, group in ipairs(closed and {} or by_session(entries)) do
      add({ { "" } })
      if group.session then
        add({ { " " .. group.session.name, "ReviewHeader" }, { "  " }, agents.status(group.session) }, { session = group.session })
      elseif not group.mixed and next(shown.sessions) then
        add({ { " no Claude session", "ReviewMuted" } })
      end
      add_entries(group.entries, group.mixed and titles or nil)
    end
  end
  if any and #entries == 0 then
    add({ { "" } })
    add({ { " Nothing matches", "ReviewMuted" } })
  end

  -- The cursor stays on its merge request, at first it is on the newest one
  local cursors = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local lnum = api.nvim_win_get_cursor(win)[1]
    cursors[win] = { lnum = lnum, link = back_to or link_of(shown.rows[lnum]), top = vim.fn.line("w0", win) }
  end
  local first = to_top or not next(shown.rows)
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
      local link = link_of(rows[lnum])
      local below = scroll_up and not cursor.link and lnum > cursor.lnum -- a tiny window has pushed it away
      if link and ((first or below) and not at or not first and link == cursor.link) then
        at = lnum
      end
    end
    at = at or math.min(cursor.lnum, #lines)
    api.nvim_win_set_cursor(win, { at, 0 })
    local up = (first or scroll_up) and at <= api.nvim_win_get_height(win)
    api.nvim_win_call(win, function() vim.fn.winrestview({ topline = up and 1 or cursor.top }) end)
  end
  watch()
end

function M.render()
  render()
end

---Asks which sessions made these, and shows it
---@param links string[]
local function name_sessions(this, links, done)
  agents.sessions_of(links, function(sessions)
    for _, link in ipairs(links) do
      this.sessions[link] = sessions[link]
    end
    done()
  end)
end

---@param projects review.Project[]
local function links_of(projects)
  local links = {}
  for _, project in ipairs(projects) do
    for _, mr in ipairs(project.mrs or {}) do
      table.insert(links, forge_of(project.repo).link(project.repo, mr.iid))
    end
  end
  return links
end

---Puts the cursor on a merge request. The same number in several projects: on the next one
---@param text string its link or number
---@param waited boolean? it was not in the old list, and a new one is here
local function jump(text, waited)
  shown.wanted = nil
  if api.nvim_get_current_buf() ~= buffer() then
    return -- the user went on while it was loading
  end
  local iid, repo = git.parse_mr(vim.trim(text))
  if not iid then
    return vim.notify("That is no link or number of a merge request", vim.log.levels.WARN)
  end
  local function is_it(project, mr)
    return mr.iid == iid and (not repo or git.is_same(project.repo, repo))
  end
  local function go()
    local at, last = vim.fn.line("."), vim.fn.line("$")
    for i = 0, last - 1 do
      local lnum = (at + i) % last + 1
      local row = shown.rows[lnum]
      if row and row.mr and is_it(row.project, row.mr) then
        api.nvim_win_set_cursor(0, { lnum, 0 })
        return true
      end
    end
  end
  local filter = shown.filter
  if go() then
    return
  elseif filter then
    shown.filter = nil
    render()
    if go() then
      return
    end
    shown.filter = filter
    render()
  end
  local hidden = vim.iter(shown.projects):any(function(project)
    return vim.iter(project.mrs or {}):any(function(mr) return is_it(project, mr) end)
  end)
  if not hidden and shown.running > 0 then
    shown.wanted = text
    return not waited and vim.notify(("%d is not in the old list, waiting for the new one…"):format(iid))
  end
  vim.notify(hidden and ("%d is a draft, and drafts are hidden: %s shows them"):format(iid, keymap.show("list_hide_drafts"))
    or shown.closed and ("%d is not in the list: it has only the last ones"):format(iid)
    or ("%d is not in the list: not open, %s shows the others"):format(iid, keymap.show("list_closed")), vim.log.levels.WARN)
end

---So that the next one has something to show at once
local function save()
  store.write("projects", nil, { list = vim.tbl_map(function(project)
    return { repo = project.repo, mrs = project.mrs, at = project.at }
  end, shown.projects) })
end

local KEEP_CLOSED = 5 * 60 -- seconds: merged and closed ones hardly change

---@param repo table
---@return string for `store`
local function closed_id(repo)
  return repo.host .. "/" .. repo.path
end

---Whether the list of merged and closed ones is still good, so that it is not asked for again
---@param project review.Project
local function is_kept(project)
  return project.fresh and os.time() - project.at < KEEP_CLOSED
end

---If one is not open any more, the kept list of merged and closed ones lacks it: the next time it is asked for again
---@param project review.Project with the open ones of before
---@param mrs table[] the open ones now
local function outdate_closed(project, mrs)
  local open = {}
  for _, mr in ipairs(mrs) do
    open[mr.iid] = true
  end
  if vim.iter(project.mrs or {}):any(function(mr) return not open[mr.iid] end) then
    local kept = store.read(closed_id(project.repo), "closed")
    if kept.mrs then
      kept.outdated = true
      store.write(closed_id(project.repo), "closed", kept)
    end
  end
end

local RECHECK_AFTER = 300 -- seconds. On a busy project every merge makes GitLab forget what it knew

---Lets GitLab look which ones can be merged, but not all the time
---@param projects review.Project[]
---@param done fun(asked: review.Project[]) those it looks at now
local function recheck(projects, done)
  local asked, waiting = {}, 0
  for _, project in ipairs(projects) do
    local id, last = closed_id(project.repo), store.read("rechecked") -- on disk: the popup is a new nvim each time
    if os.time() - (last[id] or 0) >= RECHECK_AFTER then
      last[id] = os.time()
      store.write("rechecked", nil, last)
      waiting = waiting + 1
      forge_of(project.repo).recheck(project.repo, function(err)
        if err then
          local now = store.read("rechecked")
          now[id] = nil
          store.write("rechecked", nil, now)
        else
          table.insert(asked, project)
        end
        waiting = waiting - 1
        if waiting == 0 and #asked > 0 then
          done(asked)
        end
      end)
    end
  end
end

---Asks for the merge requests and the sessions again
---@param projects review.Project[]
---@param done fun(err: string?, mrs: table[]?)? for the first project
---@param tries integer? how often to ask again while GitHub is checking
function M.load(projects, done, tries)
  local this = shown
  local by_host = {}
  for _, project in ipairs(projects) do
    project.loads = (project.loads or 0) + 1
    by_host[project.repo.host] = by_host[project.repo.host] or {}
    table.insert(by_host[project.repo.host], project)
  end
  for _, group in pairs(by_host) do
    local numbers = vim.tbl_map(function(project) return project.loads end, group)
    local function again(ms, list, left_tries)
      vim.defer_fn(function()
        list = vim.tbl_filter(function(project)
          return vim.tbl_contains(this.projects, project) and project.loads == numbers[vim.fn.index(group, project) + 1]
        end, list)
        if #list > 0 and this == shown and buffer() and #vim.fn.win_findbuf(buffer()) > 0 then
          M.load(list, nil, left_tries)
        end
      end, ms)
    end
    this.running = this.running + 1
    forge_of(group[1].repo).open_mrs(vim.tbl_map(function(project) return project.repo end, group), function(answers)
      if done then
        done(answers[1].err, answers[1].mrs)
      end
      local failed, checking, unknown = {}, {}, {}
      for i, project in ipairs(group) do
        local answer = answers[i]
        if answer.err then
          table.insert(failed, project)
        elseif vim.iter(answer.mrs):any(function(mr) return require("better-review.merge").is_checking(mr.merge) end) then
          table.insert((tries or not forge_of(project.repo).recheck) and checking or unknown, project)
        end
      end
      if #failed > 0 and not tries then
        again(1000, failed, 5) -- glab fails if another one renews its login at the same moment
      end
      -- GitHub only starts to look whether something can be merged when it is asked, and that takes some seconds
      if #checking > 0 and (tries or 5) > 0 then
        again(2000, checking, (tries or 5) - 1)
      end
      recheck(unknown, function(asked) again(2000, asked, 10) end) -- 20 of them took GitLab about 15 seconds
      local function show()
        this.running = this.running - 1
        for i, project in ipairs(group) do
          if project.loads == numbers[i] then -- else a later one is on its way
            if answers[i].mrs and this.closed then
              store.write(closed_id(project.repo), "closed", { mrs = answers[i].mrs, at = os.time() })
            elseif answers[i].mrs then
              outdate_closed(project, answers[i].mrs)
            end
            project.err, project.mrs = answers[i].err, answers[i].mrs or project.mrs
            if answers[i].mrs then
              project.at, project.fresh = os.time(), true
            end
          end
        end
        if this == shown then
          render()
          if this.all and not this.closed then
            save()
          end
          if this.wanted then
            jump(this.wanted, true)
          end
        end
      end
      local links = {}
      for i, project in ipairs(group) do
        vim.list_extend(links, links_of({ { repo = project.repo, mrs = answers[i].mrs } }))
      end
      if #links == 0 then
        return show()
      end
      name_sessions(this, links, show)
    end, this.closed)
  end
end

---Asks for everything again, but not for merged and closed ones that are kept: in the overview of all projects also for the projects
local function refresh()
  local this = shown
  local function old()
    return this.closed and vim.tbl_filter(function(project) return not is_kept(project) end, this.projects) or this.projects
  end
  if this.running > 0 or this.closed and #this.projects > 0 and #old() == 0 then
    return
  elseif not this.all then
    M.load(this.projects)
    return render()
  end
  this.running = 1
  render()
  require("better-review.projects").find(function(err, repos)
    this.running = this.running - 1
    this.err = err
    if not err or #this.projects == 0 then
      this.projects = vim.tbl_map(function(repo)
        local old = vim.iter(this.projects):find(function(project) return git.is_same(project.repo, repo) end) or {}
        old.repo = repo
        return old
      end, repos)
    end
    M.load(old())
    if this == shown then
      render()
    end
  end)
end

---Switches between the open ones, and those that are merged or closed
local function toggle_closed()
  local from = shown
  from.at, from.wanted = link_of(from.rows[vim.fn.line(".")]), nil
  from.other = from.other or {
    all = from.all, popup = from.popup, on = from.on, closed = true, other = from, sessions = {}, rows = {}, running = 0,
    projects = vim.tbl_map(function(project) return { repo = project.repo } end, from.projects),
  }
  shown = from.other
  shown.before = from.before
  if shown.closed then
    for _, project in ipairs(shown.projects) do
      local kept = store.read(closed_id(project.repo), "closed")
      if kept.mrs then
        project.mrs, project.at, project.fresh = kept.mrs, kept.at, not kept.outdated
      end
    end
    name_sessions(shown, links_of(shown.projects), render)
  end
  render(shown.at)
  refresh()
end

---@param fn fun(row: table) with a merge request in it
local function on_mr(fn)
  return function()
    local row = shown.rows[vim.fn.line(".")]
    if row and row.mr then
      fn(row)
    end
  end
end

local left -- link of the merge request the cursor was on when the user left

---In a popup, nvim is only there for the overview
local function quit()
  vim.cmd("qall!")
end

---A line to type in, over the top of the overview: only what matches stays
local function filter()
  local host = api.nvim_get_current_win()
  vim.fn.winrestview({ topline = 1 })
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.b[buf].completion = false -- blink.cmp
  api.nvim_buf_set_lines(buf, 0, -1, false, { shown.filter or "" })
  local win = api.nvim_open_win(buf, true, {
    relative = "win", win = host, row = 0, col = 0, width = math.max(20, math.min(70, api.nvim_win_get_width(host) - 2)), height = 1,
    border = "rounded", style = "minimal", title = " Filter ", footer = " Enter keep · Esc show all ", footer_pos = "right",
  })
  local function type(text)
    shown.filter = text:find("%S") and text or nil
    render(nil, true)
  end
  local function close()
    vim.cmd.stopinsert()
    left = nil -- the cursor is on the first match now
    pcall(api.nvim_win_close, win, true)
  end
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, { buffer = buf, callback = function()
    type(api.nvim_buf_get_lines(buf, 0, 1, false)[1])
  end })
  api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
  vim.keymap.set({ "n", "i" }, "<CR>", close, { buffer = buf, nowait = true })
  vim.keymap.set({ "n", "i" }, "<Esc>", function()
    type("")
    close()
  end, { buffer = buf, nowait = true })
  vim.cmd("startinsert!")
end

local function go_to_session(row)
  agents.go_to(row.session, shown.popup and quit or nil)
end

local function open(row)
  shown.on.open(row.project.repo, row.mr, shown.popup and quit or nil)
end

---The overview stays, also in a popup
local function open_behind(row)
  shown.on.open(row.project.repo, row.mr, nil, true)
end

local function open_in_browser(row)
  local _, err = vim.ui.open(link_of(row))
  if err then
    vim.notify(err, vim.log.levels.ERROR)
  end
end

---@return string? why there is nothing to rebase
local function no_conflicts(mr)
  -- While GitLab checks it says no conflicts, also if there are some
  return not mr.merge.conflicts and (require("better-review.merge").is_checking(mr.merge) and "still checking" or "no conflicts") or nil
end

---Gives one with conflicts to an agent
local function rebase(row)
  local repo, mr = row.project.repo, row.mr
  local forge, popup = forge_of(repo), shown.popup
  local name, why = forge.sign .. mr.iid, no_conflicts(mr)
  if why then
    return vim.notify(("Nothing to rebase, %s: %s"):format(name, why), vim.log.levels.WARN)
  end
  agents.tell(repo.root, repo.root, agents.rebase_text(mr, { name = name, link = link_of(row), folder = repo.root, what = forge.what }), function(new)
    if new and popup then -- it is in front of the new tab
      quit()
    end
  end, row.session, forge.what, "the rebase of " .. name)
end

---@param choices table[] text, what it does, and whether it is grey
local function choose(choices, prompt, arg)
  vim.ui.select(choices, {
    prompt = prompt,
    format_item = function(choice, colors) -- colors: only the picker of snacks.nvim can show them
      return colors and { { choice[1], choice[3] and "ReviewMuted" or nil } } or choice[1]
    end,
    snacks = { win = { input = { keys = { ["<Esc>"] = { "cancel", mode = { "n", "i" } } } } } }, -- else it takes two
  }, function(choice)
    if choice then
      choice[2](arg)
    end
  end)
end

---What can be done with all selected ones
local function menu_of_many(rows)
  local todo = vim.tbl_filter(function(row) return chapters_of(row) ~= "current" end, rows)
  local choices = {}
  if #todo > 0 and #todo < #rows then
    table.insert(choices, { ("Chapterize %d, those without new chapters"):format(#todo), function() chapterize(todo) end })
  end
  table.insert(choices, { ("Chapterize all %d%s"):format(#rows, #todo < #rows and " again" or ""), function() chapterize(rows) end })
  choose(choices, ("%d selected"):format(#rows))
end

---What can be done with the merge request under the cursor
---@param jobs table[] see merge.waiting_jobs
local function menu_with(row, jobs)
  local mr = row.mr
  local merge_text, mergeable = require("better-review.merge").entry(row.project.repo, mr.merge, mr.open)
  local why_not = unseen(row)
  local choices = { -- the third one: grey, it only says why not
    { "Open the review", open },
    { why_not and ("Approve (%s)"):format(why_not) or "Approve", approve, why_not ~= nil },
    { merge_text, merge, not mergeable },
    { mr.merge.draft and "Mark as ready" or "Make it a draft", toggle_draft },
  }
  local start = require("better-review.merge").start_entry(row.project.repo, mr.iid, jobs, function() M.load({ row.project }) end)
  if start then
    table.insert(choices, 4, start)
  end
  if agents.can_tell() then
    local none = no_conflicts(mr)
    table.insert(choices, { "Tell an agent to rebase" .. (none and (" (%s)"):format(none) or ""), rebase, none ~= nil })
  end
  if shown.closed then
    choices = { choices[1] }
  end
  local state, err = chapters_of(row)
  local about = { reading = " (Claude is at it)", failed = (" again (failed: %s)"):format(cut((err or ""):gsub("%s+", " "), 60)), current = " again", old = " again (new commits)" }
  table.insert(choices, { "Chapterize" .. (about[state] or ""), function() chapterize({ row }) end, state == "reading" })
  if row.session then
    table.insert(choices, { "Go to the Claude session", go_to_session })
  end
  choose(choices, ("%s%d %s"):format(forge_of(row.project.repo).sign, mr.iid, mr.title), row)
end

local function menu(row)
  local buf = vim.api.nvim_get_current_buf()
  require("better-review.merge").waiting_jobs(row.project.repo, row.mr.iid, row.mr.merge, function(jobs)
    if vim.api.nvim_get_current_buf() == buf then -- else the user went on
      menu_with(row, jobs)
    end
  end)
end

---The menu of the selected ones
local function selected_menu()
  local from, to = vim.fn.line("v"), vim.fn.line(".")
  vim.cmd("normal! \27")
  local rows = {}
  for lnum = math.min(from, to), math.max(from, to) do
    table.insert(rows, shown.rows[lnum] and shown.rows[lnum].mr and shown.rows[lnum] or nil)
  end
  if #rows > 1 then
    menu_of_many(rows)
  elseif rows[1] then
    menu(rows[1])
  end
end

local keys = {
  { "n", "list_filter", filter, "show only what matches" },
  { "n", "list_paste", function() jump(vim.fn.getreg(vim.v.register)) end, "go to the merge request whose link or number was copied" },
  { "n", "list_show_all", function()
    if shown.popup and not shown.filter then
      return quit()
    end
    shown.filter = nil
    render()
  end, "show all again" },
  { "n", "list_open", on_mr(open), "open it" },
  { "n", "list_open_behind", on_mr(open_behind), "open it in the background and stay here" },
  { "n", "list_browser", on_mr(open_in_browser), "open it in the browser" },
  { "n", "list_menu", on_mr(menu), "menu: approve, merge, draft / ready, rebase, chapterize, Claude session" },
  { "x", "list_menu", selected_menu, "menu of the selected ones: chapterize" },
  { "n", "session", function()
    local row = shown.rows[vim.fn.line(".")]
    if row then
      go_to_session(row)
    end
  end, "go to the Claude session that made it" },
  { "n", "list_closed", toggle_closed, "merged and closed ones / the open ones" },
  { "n", "list_hide_drafts", function()
    if shown.closed then
      return
    end
    shown.on.hide_drafts(vim.g.review_hide_drafts ~= true)
    render()
  end, "hide drafts / show them" },
  { "n", "list_draft", on_mr(toggle_draft), "draft / ready" },
  { "n", "list_merge", on_mr(merge), "merge" },
  { "n", "close", function()
    if shown.popup then
      return quit()
    end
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
  end) and (shown.all and 2 or 1) or nil
end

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
      refresh()
    end
  end)
end

---What the terminal pastes (Cmd-v, Ctrl-Shift-v) goes to `jump` in the overview. It may come in parts
local function catch_paste()
  local paste, text = vim.paste, ""
  vim.paste = function(lines, phase)
    if api.nvim_get_current_buf() ~= buffer() or vim.fn.mode() ~= "n" then
      return paste(lines, phase)
    end
    text = (phase == 2 or phase == 3) and text .. table.concat(lines, "\n") or table.concat(lines, "\n")
    if phase == -1 or phase == 3 then
      local all = text
      text = ""
      jump(all)
    end
    return true
  end
  catch_paste = function() end -- once is enough
end

local function create()
  catch_paste()
  local old = vim.fn.bufnr("^" .. NAME .. "$") -- :bdelete keeps the name
  if old > 0 then
    api.nvim_buf_delete(old, { force = true })
  end
  local buf = api.nvim_create_buf(true, true)
  api.nvim_buf_set_name(buf, NAME)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "hide", false
  vim.bo[buf].filetype, vim.bo[buf].undolevels, vim.bo[buf].modifiable = "review-overview", -1, false
  vim.b[buf].winbuf_include, vim.b[buf].winbuf_name = true, "Merge requests"
  vim.b[buf].snacks_main = true -- pickers open files here, else in the window of the sidebar
  for _, key in ipairs(keymap.resolve(keys)) do
    vim.keymap.set(key[1], key[2], key[3], { buffer = buf, nowait = true, desc = key[4] })
  end
  local group = api.nvim_create_augroup("better-review.overview", {})
  api.nvim_create_autocmd("BufLeave", { group = group, buffer = buf, callback = function()
    left = link_of(shown.rows[vim.fn.line(".")])
  end })
  -- A popup starts tiny and grows, and with 'splitkeep' a winbar or tabline that comes later pushes the first lines out
  api.nvim_create_autocmd({ "VimResized", "WinResized" }, { group = group, callback = function() render(nil, nil, true) end })
  api.nvim_create_autocmd({ "BufEnter", "FocusGained" }, { group = group, callback = function()
    if api.nvim_get_current_buf() == buf then
      enter()
    end
  end })
  api.nvim_create_autocmd({ "BufEnter", "WinClosed" }, { group = group, callback = vim.schedule_wrap(remember) })
  return buf
end

---Shows the overview and puts the cursor in it
---@param repo table? nil: of all projects
---@param on { last: fun(repo: table, mr: table): string?, hide_drafts: fun(on: boolean), open: fun(repo: table, mr: table, done: fun()?, behind: boolean?) }
---@param popup boolean? nvim is only there for this: it closes with the overview, and when something is opened
function M.show(repo, on, popup)
  require("better-review.colors").setup()
  local all = repo == nil
  if shown and shown.closed then
    shown = shown.other
  end
  if not shown or shown.all ~= all or repo and not git.is_same(shown.projects[1].repo, repo) then
    shown = { all = all, popup = popup == true, projects = all and store.read("projects").list or { repo and { repo = repo } }, on = on, sessions = {}, rows = {}, running = 0 }
    if #shown.projects > 0 and all then
      name_sessions(shown, links_of(shown.projects), render)
    end
  end
  local buf = buffer()
  local is_new = not buf
  buf = buf or create()
  local win = vim.fn.win_findbuf(buf)[1]
  if not win then
    win = require("better-review.view").find_window()
    shown.before = api.nvim_win_get_buf(win)
  end
  api.nvim_set_current_win(win)
  api.nvim_win_set_buf(win, buf)
  if is_new then -- while nvim starts the window may still move (see create), and that must not move the cursor
    vim.wo[win][0].scrolloff = 0
    vim.defer_fn(function()
      if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
        vim.wo[win][0].scrolloff = -1 -- the global one
      end
    end, 1000)
  end
  enter() -- also without BufEnter: while a session is loaded there are no events, and if the user is here already
end

return M
