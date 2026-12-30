-- What the menu of `S` can do with a merge request: the same in the overview and inside of a review.
local agents = require("better-review.agents")
local forge_of = require("better-review.forge")
local merge = require("better-review.merge")
local status = require("better-review.status")
local M = {}

---@class review.About a merge request, and what its menu needs to know
---@field repo table
---@field mr { iid: integer, title: string, head: string, target: string?, source: string? }
---@field state table? see merge.lines, nil: not known yet
---@field unseen string? why it does not count as reviewed
---@field session table? the Claude session that made it
---@field merge table the line in the menu: text, what it does, and whether it is grey
---@field chapterize table? the same
---@field jobs table[] see merge.waiting_jobs
---@field approved fun() called after it is approved
---@field changed fun() called after something else has changed
---@field closed fun()? called instead of `changed` after it is closed
---@field leave fun()? called when another tab is shown

local function name_of(about)
  return forge_of(about.repo).sign .. about.mr.iid
end

---@param head string the newest commit
---@param seen string? the newest one that the user has reviewed
---@return string? why it does not count as reviewed
function M.unseen(head, seen)
  return not seen and "not reviewed yet" or seen ~= head and "new commits since your review" or nil
end

---@param about review.About
function M.approve(about)
  if about.unseen and vim.fn.confirm(("Approve %s? You have not reviewed all of it.\n%s %s"):format(name_of(about), name_of(about), about.mr.title), "&Yes\n&No", 2) ~= 1 then
    return
  end
  merge.approve(about.repo, about.mr.iid, about.mr.head, about.approved)
end

---Switches it between draft and ready
---@param about review.About
function M.toggle_draft(about)
  local draft, forge, name = not about.state.draft, forge_of(about.repo), name_of(about)
  if about.state.state ~= "opened" then
    return vim.notify(("%s is %s"):format(name, about.state.state), vim.log.levels.WARN)
  end
  local finish = status.start((draft and "Making %s a draft…" or "Marking %s as ready…"):format(name), forge.name)
  forge.set_draft(about.repo, about.mr.iid, draft, function(err)
    if err then
      return finish(("%s did not change %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
    end
    finish(("%s is %s"):format(name, draft and "a draft" or "ready"))
    about.changed()
  end)
end

---Closes it without merging. The window for the comment is also the question: Esc closes nothing
---@param about review.About
---@param text string? a comment that was not posted
local function close(about, text)
  local forge, name = forge_of(about.repo), name_of(about)
  local function close_it(commented)
    local finish = status.start(("Closing %s…"):format(name), forge.name)
    forge.close(about.repo, about.mr.iid, function(err)
      if err then
        finish(("%s%s not closed: %s"):format(commented and "The comment is posted, but " or "", name, err), vim.log.levels.ERROR)
        return commented and about.changed()
      end
      finish(("Closed %s without merging"):format(name))
      local done = about.closed or about.changed
      done()
    end)
  end
  require("better-review.input").open({
    title = ("Close %s without merging? Comment (can be empty)"):format(name),
    text = text,
    enter = "close " .. name,
    save = function(new)
      if new == "" then
        return close_it()
      end
      local finish = status.start(("Posting the comment on %s…"):format(name), forge.name)
      forge.send(about.repo, about.mr.iid, { body = new }, function(err)
        if err then
          finish(("%s not closed, the comment was not posted: %s"):format(name, err), vim.log.levels.ERROR)
          return close(about, new)
        end
        finish("Posted the comment")
        close_it(true)
      end)
    end,
  })
end

---@return string? why there is nothing to rebase
local function no_conflicts(state)
  -- While GitLab checks it says no conflicts, also if there are some
  return not state.conflicts and (merge.is_checking(state) and "still checking" or "no conflicts") or nil
end

---Gives one with conflicts to an agent
local function rebase(about)
  local forge, name, why, root = forge_of(about.repo), name_of(about), no_conflicts(about.state), about.repo.root
  if why then
    return vim.notify(("Nothing to rebase, %s: %s"):format(name, why), vim.log.levels.WARN)
  end
  local text = agents.rebase_text(about.mr, { name = name, link = forge.link(about.repo, about.mr.iid), folder = root, what = forge.what })
  agents.tell(root, root, text, function(new)
    if new and about.leave then -- it is in front of the new tab
      about.leave()
    end
  end, about.session, forge.what, "the rebase of " .. name)
end

---The lines of the menu
---@param about review.About
---@return table[] text, what it does, and whether it is grey: then it only says why not
function M.choices(about)
  local state, out = about.state, {}
  local function add(text, action, grey)
    table.insert(out, { text, function() action(about) end, grey })
  end
  if not state or state.state == "opened" then
    add(about.unseen and ("Approve (%s)"):format(about.unseen) or "Approve", M.approve)
    table.insert(out, about.merge)
    table.insert(out, merge.start_entry(about.repo, about.mr.iid, about.jobs, about.changed))
  end
  if state and state.state == "opened" then
    table.insert(out, merge.new_pipeline_entry(about.repo, about.mr.iid, state, about.changed))
    add(state.draft and "Mark as ready" or "Make it a draft", M.toggle_draft)
    if agents.can_tell() then
      local none = no_conflicts(state)
      add("Tell an agent to rebase" .. (none and (" (%s)"):format(none) or ""), rebase, none ~= nil)
    end
  end
  table.insert(out, about.chapterize)
  if about.session then
    add("Go to the Claude session", function() agents.go_to(about.session, about.leave) end)
  end
  if state and state.state == "opened" then
    add("Close without merging", function() close(about) end)
  end
  return out
end

---@param choices table[] see M.choices
function M.choose(choices, prompt)
  vim.ui.select(choices, {
    prompt = prompt,
    format_item = function(choice, colors) -- colors: only the picker of snacks.nvim can show them
      return colors and { { choice[1], choice[3] and "ReviewMuted" or nil } } or choice[1]
    end,
    snacks = { win = { input = { keys = { ["<Esc>"] = { "cancel", mode = { "n", "i" } } } } } }, -- else it takes two
  }, function(choice)
    if choice then
      choice[2]()
    end
  end)
end

return M
