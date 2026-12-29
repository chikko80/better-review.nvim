-- What still keeps a merge request from being merged, for the lines above the file list; and merging it.
local forge_of = require("better-review.forge")
local status = require("better-review.status")
local M = {}

-- GitLab names only the first problem it finds. Those not here have a line of their own below, or their name is shown.
local STATUS = {
  not_approved = "approval missing",
  requested_changes = "changes requested",
  need_rebase = "needs a rebase",
  ci_must_pass = "pipeline must pass",
  ci_still_running = "pipeline running",
  merge_request_blocked = "blocked by another one",
  blocked_status = "blocked by another one", -- the same, in the list
}
local OWN_LINE = { mergeable = true, draft_status = true, conflict = true, discussions_not_resolved = true, not_open = true }
local CHECKING = { unchecked = true, checking = true, preparing = true, approvals_syncing = true }
local BLOCKED = { merge_request_blocked = true, blocked_status = true }
local PIPELINE = {
  failed = { "✗ pipeline failed", "ReviewRed" },
  canceled = { "✗ pipeline canceled", "ReviewRed" },
  running = { "● pipeline running", "ReviewYellow" },
  pending = { "● pipeline running", "ReviewYellow" },
  created = { "● pipeline running", "ReviewYellow" },
  checks_failed = { "✗ checks failed", "ReviewRed" }, -- of GitHub, like the next one
  checks_running = { "● checks running", "ReviewYellow" },
}

---GitLab or GitHub looks at it in the background after it was asked
function M.is_checking(state)
  return state.state == "opened" and CHECKING[state.status] == true
end

---@param state { state: string, draft: boolean, conflicts: boolean, status: string?, pipeline: string?, by: string? }
---@param open integer open threads
---@param stacked boolean? it waits for the one below it in the stack: that is normal, so it is not said
---@return { [1]: string, [2]: string }[] text and highlight group
function M.lines(state, open, stacked)
  if state.state ~= "opened" then
    return { { "◌ " .. state.state, "ReviewMuted" } } -- merged, closed
  end
  local out = {}
  local function add(text, group)
    out[#out + 1] = { text, group or "ReviewYellow" }
  end
  if state.draft then
    add("◌ draft", "ReviewMuted")
  end
  if state.conflicts then
    add("✗ conflicts", "ReviewRed")
  end
  local pipeline, status = PIPELINE[state.pipeline], state.status
  if pipeline then
    add(pipeline[1], pipeline[2])
  end
  if CHECKING[status] then
    add("◌ checking…", "ReviewMuted")
  elseif status and not (stacked and BLOCKED[status]) and not OWN_LINE[status] and not (pipeline and vim.startswith(status, "ci_")) then
    add("● " .. (STATUS[status] or status:gsub("_", " ")))
  end
  if open > 0 then
    add(("◆ %d thread%s"):format(open, open == 1 and "" or "s"))
  end
  return #out > 0 and out or { BLOCKED[status] and { "" } or { "✓ ready", "ReviewGreen" } }
end

-- What is a bar above the file list, by the text of M.lines(). The rest stays quiet, or nothing would stand out.
local BARS = {
  ["◌ merged"] = { " ✓ MERGED ", "ReviewPart", bar = true },
  ["◌ closed"] = { " ✗ CLOSED ", "ReviewClosed", bar = true },
  ["✓ ready"] = { " ✓ READY TO MERGE ", "ReviewDone", bar = true },
}

---M.lines() for above the file list
---@return { [1]: string, [2]: string, bar: boolean? }[]
function M.info(state, open)
  local lines = M.lines(state, open)
  if BARS[lines[1][1]] then
    return { BARS[lines[1][1]] }
  end
  return vim.tbl_map(function(line)
    return { line[1], line[1] == "◌ draft" and "ReviewYellow" or line[2] }
  end, lines)
end

---@return boolean
---@return string why not
function M.is_ready(state, open)
  local lines = M.lines(state, open)
  return state.status == "mergeable" and #lines == 1 and lines[1][2] == "ReviewGreen", table.concat(vim.tbl_map(function(line)
    return line[1]
  end, lines), "  ")
end

---Whether only an approval is missing, and the user could give it. Whether they may is asked before that, see M.run
function M.needs_approval(repo, state, open)
  return forge_of(repo).may_approve ~= nil and state.state == "opened" and state.status == "not_approved" and #M.lines(state, open) == 1
end

---@param mr table? one of forge.open_mrs; nil: not in there
---@param head string the commit the user has seen
---@param say fun(message: string, level: integer) says why not
---@param approve_in table? repo: a missing approval is fine, the user gives it
---@return boolean
local function can_merge(name, mr, head, target, say, approve_in)
  local why
  if not mr then
    why = "is not open any more"
  elseif mr.head ~= head or target and mr.target ~= target then
    why = "has just changed: look at it again"
  else
    local ready, lines = M.is_ready(mr.merge, mr.open)
    ready = ready or approve_in ~= nil and M.needs_approval(approve_in, mr.merge, mr.open)
    why = not ready and "is not ready: " .. lines or nil
  end
  if why then
    say(("Not merged, %s %s"):format(name, why), vim.log.levels.WARN)
  end
  return why == nil
end

local function find(mrs, iid)
  return vim.iter(mrs):find(function(mr)
    return mr.iid == iid
  end)
end

---@param head string the commit the user has seen
---@param done fun() it is approved
function M.approve(repo, iid, head, done)
  local forge = forge_of(repo)
  local name = forge.sign .. iid
  local finish = status.start(("Approving %s…"):format(name), forge.name)
  forge.approve(repo, iid, head, function(err)
    if err then
      return finish("Not approved: " .. err, vim.log.levels.ERROR)
    end
    done()
    finish("Approved " .. name)
  end)
end

---Asks, approves it if that is missing, and merges it
---@param approve boolean the user is asked to approve it too
local function ask(repo, mr, reviewed, load, done, approve)
  local forge = forge_of(repo)
  local name = forge.sign .. mr.iid
  local question = ("%s %s%s? This cannot be undone.%s\n%s %s"):format(
    approve and "An approval is missing. Approve this yourself and merge it into" or "Merge this into",
    mr.target, mr.method and (" (%s)"):format(mr.method) or "", reviewed and "" or " You have not reviewed all of it.", name, mr.title)
  if vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then -- a hasty Enter does nothing
    return
  end
  local finish = status.start((approve and "Approving and merging %s…" or "Merging %s…"):format(name), forge.name)
  local function merge(method)
    forge.merge(repo, mr.iid, mr.head, function(err)
      if err then
        return finish(("%s did not merge %s: %s"):format(forge.name, name, err), vim.log.levels.ERROR)
      end
      finish(("Merged %s into %s"):format(name, mr.target))
      done()
    end, method)
  end
  ---GitLab needs a moment until it counts the approval
  local function merge_approved(tries)
    load(function(err, mrs)
      local now = not err and find(mrs, mr.iid) or nil
      if tries > 1 and (err or now and (M.is_checking(now.merge) or now.merge.status == "not_approved")) then
        return vim.defer_fn(function() merge_approved(tries - 1) end, 1000)
      end
      local function say(message, level)
        finish(("Approved %s. %s"):format(name, message), level)
      end
      if err then
        say(("Not merged, it could not be checked: %s"):format(err), vim.log.levels.ERROR)
      elseif can_merge(name, now, mr.head, mr.target, say) then
        merge(now.method)
      end
    end)
  end
  load(function(load_err, mrs)
    if load_err then
      return finish(("Not merged, %s could not be checked: %s"):format(name, load_err), vim.log.levels.ERROR)
    end
    local now = find(mrs, mr.iid)
    if not can_merge(name, now, mr.head, mr.target, finish, approve and repo or nil) then
      return
    elseif M.is_ready(now.merge, now.open) then
      return merge(now.method)
    end
    forge.approve(repo, mr.iid, mr.head, function(err)
      if err then
        return finish(("Not approved and not merged, %s: %s"):format(name, err), vim.log.levels.ERROR)
      end
      merge_approved(10)
    end)
  end)
end

---Merges one that is ready, or only needs the user's approval, after asking
---@param mr table one of forge.open_mrs
---@param reviewed boolean the user has seen all of it
---@param load fun(cb: fun(err: string?, mrs: table[]?)) asks for the open ones again, `mr` may be old
---@param done fun() it is merged
---@param is_open (fun(): boolean)? whether the user is still there to be asked
function M.run(repo, mr, reviewed, load, done, is_open)
  local forge = forge_of(repo)
  local name = forge.sign .. mr.iid
  if not can_merge(name, mr, mr.head, nil, vim.notify, repo) then
    return
  elseif M.is_ready(mr.merge, mr.open) then
    return ask(repo, mr, reviewed, load, done, false)
  end
  local finish = status.start(("Looking whether you can approve %s…"):format(name), forge.name)
  forge.may_approve(repo, mr.iid, function(why_not)
    if why_not then
      return finish(("Not merged, %s: %s"):format(name, why_not), vim.log.levels.WARN)
    end
    finish(("You can approve %s"):format(name))
    if not is_open or is_open() then
      ask(repo, mr, reviewed, load, done, true)
    end
  end)
end

---The same from inside of a review, where less is known about it
---@param head string the commit on the screen
---@param reviewed boolean
---@param is_open fun(): boolean whether the user is still there to be asked
---@param done fun()
function M.run_from_review(repo, iid, head, reviewed, is_open, done)
  local forge = forge_of(repo)
  local name = forge.sign .. iid
  local function load(cb)
    forge.open_mrs({ repo }, function(answers)
      cb(answers[1].err, answers[1].mrs)
    end)
  end
  local finish = status.start(("Looking whether %s can be merged…"):format(name), forge.name)
  load(function(err, mrs)
    if err then
      return finish(("Not merged, %s could not be checked: %s"):format(name, err), vim.log.levels.ERROR)
    end
    local mr = find(mrs, iid)
    if can_merge(name, mr, head, nil, finish, repo) then
      finish(name .. (M.is_ready(mr.merge, mr.open) and " can be merged" or " needs an approval"))
      if is_open() then
        M.run(repo, mr, reviewed, load, done, is_open)
      end
    end
  end)
end

return M
