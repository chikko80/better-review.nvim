-- What still keeps a merge request from being merged, for the lines above the file list; and merging it.
local forge_of = require("better-review.forge")
local status = require("better-review.status")
local M = {}
local ALL = { draft = true, approval = true, pipeline = true }
local RUNNING, MANUAL = "● pipeline running", "● pipeline waits for a manual job"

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
  running = { RUNNING, "ReviewYellow" },
  pending = { RUNNING, "ReviewYellow" },
  created = { RUNNING, "ReviewYellow" },
  checks_failed = { "✗ checks failed", "ReviewRed" }, -- of GitHub, like the next one
  checks_running = { "● checks running", "ReviewYellow" },
}

---GitLab or GitHub looks at it in the background after it was asked
function M.is_checking(state)
  return state.state == "opened" and CHECKING[state.status] == true
end

---@param state { state: string, draft: boolean, conflicts: boolean, status: string?, pipeline: string?, auto: boolean?, by: string? } auto: it is set to auto-merge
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
  if state.auto then
    add("↻ auto-merge", "ReviewBlue")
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
    -- GitLab calls that "still running" too, but nothing goes on until somebody starts the job
    add(state.pipeline == "manual" and vim.startswith(status, "ci_") and MANUAL or "● " .. (STATUS[status] or status:gsub("_", " ")))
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

---What the user could do so that it can be merged: mark it as ready, approve it, let GitLab wait for the pipeline. Whether they may approve is asked before that, see M.run
---@return { draft: true?, approval: true?, pipeline: true|"manual"? }? missing empty: it is ready; nil: something else is in the way
function M.missing(repo, state, open)
  if M.is_ready(state, open) then
    return {}
  end
  local lines, forge = M.lines(state, open), forge_of(repo)
  local function says(text)
    return vim.iter(lines):any(function(line) return line[1] == text end)
  end
  local missing = {
    draft = state.draft or nil, approval = state.status == "not_approved" and forge.may_approve ~= nil or nil,
    pipeline = forge.auto_merge ~= nil and (says(MANUAL) and "manual" or says(RUNNING)) or nil,
  }
  local count = vim.tbl_count(missing)
  return state.state == "opened" and count > 0 and #lines == count and missing or nil
end

---@return boolean whether it is set to auto-merge, and that can be canceled here
local function is_auto(repo, state)
  return state.state == "opened" and state.auto == true and forge_of(repo).cancel_auto_merge ~= nil
end

---How the menus call it
---@return string text
---@return boolean possible
function M.entry(repo, state, open)
  if is_auto(repo, state) then
    return "Cancel auto-merge", true
  end
  local missing = M.missing(repo, state, open)
  if not missing then
    return ("Merge (not ready: %s)"):format(select(2, M.is_ready(state, open))), false
  elseif missing.pipeline then
    return (missing.draft and missing.approval and "Mark as ready, approve, and merge" or missing.draft and "Mark as ready, and merge"
      or missing.approval and "Approve, and merge" or "Merge") .. " when the pipeline passes", true
  end
  return missing.draft and missing.approval and "Mark as ready, approve and merge" or missing.draft and "Mark as ready and merge"
    or missing.approval and "Approve and merge" or "Merge", true
end

---@param mr table? one of forge.open_mrs; nil: not in there
---@param head string the commit the user has seen
---@param say fun(message: string, level: integer) says why not
---@param allowed { draft: true?, approval: true?, pipeline: true? } this may be missing, the user does it
---@return boolean
local function can_merge(repo, name, mr, head, target, say, allowed)
  local why
  if not mr then
    why = "is not open any more"
  elseif mr.head ~= head or target and mr.target ~= target then
    why = "has just changed: look at it again"
  else
    local missing = M.missing(repo, mr.merge, mr.open)
    local ready = missing and (allowed.draft or not missing.draft) and (allowed.approval or not missing.approval) and (allowed.pipeline or not missing.pipeline)
    why = not ready and "is not ready: " .. select(2, M.is_ready(mr.merge, mr.open)) or nil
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

---What ask() says
---@return string question
---@return string doing
local function words(missing, name, target, method)
  if missing.pipeline then
    local steps = (missing.draft and missing.approval and "This is a draft and an approval is missing. Mark it as ready, approve it yourself, and let GitLab merge it"
      or missing.draft and "This is a draft. Mark it as ready, and let GitLab merge it"
      or missing.approval and "An approval is missing. Approve this yourself, and let GitLab merge it" or "Let GitLab merge this")
    local note = missing.pipeline == "manual" and "Somebody has to start its manual job first." or "If it has passed by now, it is merged right away."
    return ("%s into %s when the pipeline passes? %s"):format(steps, target, note), ("Setting auto-merge for %s…"):format(name)
  end
  return ("%s %s%s? This cannot be undone."):format(
    missing.draft and missing.approval and "This is a draft and an approval is missing. Mark it as ready, approve it yourself and merge it into"
      or missing.draft and "This is a draft. Mark it as ready and merge it into"
      or missing.approval and "An approval is missing. Approve this yourself and merge it into" or "Merge this into",
    target, method and (" (%s)"):format(method) or ""),
    (missing.draft and missing.approval and "Marking %s as ready, approving and merging it…" or missing.draft and "Marking %s as ready and merging it…"
      or missing.approval and "Approving and merging %s…" or "Merging %s…"):format(name)
end

---Asks, marks it as ready and approves it if that is missing, and merges it, or lets GitLab do that when the pipeline passes
---@param missing { draft: true?, approval: true?, pipeline: true? } the user is asked to do this too
local function ask(repo, mr, reviewed, load, done, missing)
  local forge = forge_of(repo)
  local name = forge.sign .. mr.iid
  local question, doing = words(missing, name, mr.target, mr.method)
  question = ("%s%s\n%s %s"):format(question, reviewed and "" or " You have not reviewed all of it.", name, mr.title)
  if vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then -- a hasty Enter does nothing
    return
  end
  local finish = status.start(doing, forge.name)
  local allowed, did = vim.deepcopy(missing), {}
  local function fail(message, level)
    if #did > 0 then
      message = ("%s. %s"):format(table.concat(did, " and "), message)
      done() -- it looks different now
    end
    finish(message, level or vim.log.levels.ERROR)
  end
  local function merge(method)
    forge.merge(repo, mr.iid, mr.head, function(err)
      if err then
        return fail(("%s did not merge %s: %s"):format(forge.name, name, err))
      end
      finish(("Merged %s into %s"):format(name, mr.target))
      done()
    end, method)
  end
  local function merge_later()
    forge.auto_merge(repo, mr.iid, mr.head, function(err, merged)
      if err then
        return fail(("%s did not set auto-merge for %s: %s"):format(forge.name, name, err))
      end
      finish(merged and ("Merged %s into %s"):format(name, mr.target) or ("%s merges %s when the pipeline passes"):format(forge.name, name))
      done()
    end)
  end
  ---GitLab needs a moment until it counts what was done
  local function is_old(state)
    return M.is_checking(state) or missing.draft and not allowed.draft and (state.draft or state.status == "draft_status")
      or missing.approval and not allowed.approval and state.status == "not_approved"
  end
  ---Does the next thing that is missing, each only once, or merges it
  local function go_on(tries)
    load(function(load_err, mrs)
      local now = not load_err and find(mrs, mr.iid) or nil
      if tries > 1 and (load_err or now and is_old(now.merge)) then
        return vim.defer_fn(function() go_on(tries - 1) end, 1000)
      elseif load_err then
        return fail(("Not merged, %s could not be checked: %s"):format(name, load_err))
      elseif not can_merge(repo, name, now, mr.head, mr.target, fail, allowed) then
        return
      end
      local left = M.missing(repo, now.merge, now.open)
      if left.draft then
        allowed.draft = nil
        forge.set_draft(repo, mr.iid, false, function(err)
          if err then
            return fail(("Not marked as ready and not merged, %s: %s"):format(name, err))
          end
          table.insert(did, ("Marked %s as ready"):format(name))
          go_on(10)
        end)
      elseif left.approval then
        allowed.approval = nil
        forge.approve(repo, mr.iid, mr.head, function(err)
          if err then
            return fail(("Not approved and not merged, %s: %s"):format(name, err))
          end
          table.insert(did, #did > 0 and "approved it" or "Approved " .. name)
          go_on(10)
        end)
      elseif left.pipeline then
        merge_later()
      else
        merge(now.method)
      end
    end)
  end
  go_on(1)
end

---Asks, and takes it back that GitLab merges it when the pipeline passes
local function cancel(repo, mr, done)
  local forge = forge_of(repo)
  local name = forge.sign .. mr.iid
  if vim.fn.confirm(("%s is set to auto-merge. Cancel that?\n%s %s"):format(name, name, mr.title), "&Yes\n&No", 2) ~= 1 then
    return
  end
  local finish = status.start(("Canceling auto-merge of %s…"):format(name), forge.name)
  forge.cancel_auto_merge(repo, mr.iid, function(err)
    if err then
      finish(("Auto-merge of %s not canceled: %s"):format(name, err), vim.log.levels.ERROR)
    else
      finish(("%s is not merged by itself any more"):format(name))
    end
    done() -- also after an error: it may be merged already
  end)
end

---Merges one that is ready, or only is a draft, needs the user's approval or waits for its pipeline, after asking. Cancels auto-merge if that is set
---@param mr table one of forge.open_mrs
---@param reviewed boolean the user has seen all of it
---@param load fun(cb: fun(err: string?, mrs: table[]?)) asks for the open ones again, `mr` may be old
---@param done fun() it is merged, or something else has changed
---@param is_open (fun(): boolean)? whether the user is still there to be asked
function M.run(repo, mr, reviewed, load, done, is_open)
  local forge = forge_of(repo)
  local name = forge.sign .. mr.iid
  if is_auto(repo, mr.merge) then
    return cancel(repo, mr, done)
  elseif not can_merge(repo, name, mr, mr.head, nil, vim.notify, ALL) then
    return
  end
  local missing = M.missing(repo, mr.merge, mr.open)
  if not next(missing) or not forge.may_approve then
    return ask(repo, mr, reviewed, load, done, missing)
  end
  local finish = status.start((missing.approval and "Looking whether you can approve %s…" or "Looking whether %s needs an approval…"):format(name), forge.name)
  forge.may_approve(repo, mr.iid, function(why_not, needed)
    if why_not then
      return finish(("Not merged, %s: %s"):format(name, why_not), vim.log.levels.WARN)
    end
    missing.approval = missing.approval or needed or nil -- of a draft GitLab does not say it in the list
    finish((missing.approval and "You can approve %s" or "%s needs no approval"):format(name))
    if not is_open or is_open() then
      ask(repo, mr, reviewed, load, done, missing)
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
    if mr and is_auto(repo, mr.merge) then
      finish(name .. " is set to auto-merge")
      return is_open() and cancel(repo, mr, done)
    elseif can_merge(repo, name, mr, head, nil, finish, ALL) then
      finish(name .. (M.is_ready(mr.merge, mr.open) and " can be merged" or mr.merge.draft and " is a draft" or mr.merge.status == "not_approved" and " needs an approval" or " waits for its pipeline"))
      if is_open() then
        M.run(repo, mr, reviewed, load, done, is_open)
      end
    end
  end)
end

return M
