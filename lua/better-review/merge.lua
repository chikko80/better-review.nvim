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
  preparing = { RUNNING, "ReviewYellow" },
  waiting_for_resource = { RUNNING, "ReviewYellow" },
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
  if state.state ~= "opened" or count == 0 or #lines ~= count then
    return nil
  elseif (missing.draft or missing.approval) and state.pipeline == "manual" and forge.manual_jobs then
    missing.pipeline = "manual" -- GitLab only says that once the others are done
  end
  return missing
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
    local steps = {}
    table.insert(steps, missing.draft and "mark as ready" or nil)
    table.insert(steps, missing.approval and "approve" or nil)
    table.insert(steps, missing.pipeline == "manual" and "start the pipeline" or nil)
    local text = #steps > 0 and table.concat(steps, ", ") .. ", and merge when " or "merge when "
    return text:gsub("^%l", string.upper) .. (missing.pipeline == "manual" and "it passes" or "the pipeline passes"), true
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
---@param jobs string[]? those to start
---@return string question
---@return string doing
local function words(missing, name, target, method, jobs)
  if missing.pipeline then
    local steps = {}
    table.insert(steps, missing.draft and "mark it as ready" or nil)
    table.insert(steps, missing.approval and (missing.draft and "approve it yourself" or "approve this yourself") or nil)
    table.insert(steps, jobs and "start " .. table.concat(jobs, " and ") or nil)
    local why = missing.draft and missing.approval and "This is a draft and an approval is missing. " or missing.draft and "This is a draft. "
      or missing.approval and "An approval is missing. " or ""
    local text = (#steps > 0 and table.concat(steps, ", ") .. ", and let" or "let"):gsub("^%l", string.upper)
    return ("%s%s GitLab merge %s into %s when the pipeline passes?%s"):format(why, text, why ~= "" and "it" or "this", target,
      jobs and "" or " If it has passed by now, it is merged right away."), ("Setting auto-merge for %s…"):format(name)
  end
  return ("%s %s%s? This cannot be undone."):format(
    missing.draft and missing.approval and "This is a draft and an approval is missing. Mark it as ready, approve it yourself and merge it into"
      or missing.draft and "This is a draft. Mark it as ready and merge it into"
      or missing.approval and "An approval is missing. Approve this yourself and merge it into" or "Merge this into",
    target, method and (" (%s)"):format(method) or ""),
    (missing.draft and missing.approval and "Marking %s as ready, approving and merging it…" or missing.draft and "Marking %s as ready and merging it…"
      or missing.approval and "Approving and merging %s…" or "Merging %s…"):format(name)
end

---Starts manual jobs, one after the other
---@param cb fun(err: string?)
local function play(repo, jobs, cb)
  if #jobs == 0 then
    return cb()
  end
  forge_of(repo).play(repo, jobs[1], function(err)
    if err then
      return cb(("%s was not started: %s"):format(jobs[1].name, err))
    end
    play(repo, vim.list_slice(jobs, 2), cb)
  end)
end

local function names_of(jobs)
  return vim.tbl_map(function(job) return job.name end, jobs)
end

---Asks, marks it as ready and approves it if that is missing, and merges it, or lets GitLab do that when the pipeline passes
---@param missing { draft: true?, approval: true?, pipeline: true|"manual"? } the user is asked to do this too
---@param names string[]? the manual jobs to start, if the pipeline waits for them
local function ask(repo, mr, reviewed, load, done, missing, names)
  local forge = forge_of(repo)
  local name = forge.sign .. mr.iid
  local question, doing = words(missing, name, mr.target, mr.method, names)
  question = ("%s%s\n%s %s"):format(question, reviewed and "" or " You have not reviewed all of it.", name, mr.title)
  if vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then -- a hasty Enter does nothing
    return
  end
  local finish = status.start(doing, forge.name)
  local allowed, did, started = vim.deepcopy(missing), {}, false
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
      done(true)
    end, method)
  end
  local function merge_later()
    forge.auto_merge(repo, mr.iid, mr.head, function(err, merged)
      if err then
        return fail(("%s did not set auto-merge for %s: %s"):format(forge.name, name, err))
      end
      local text = merged and ("Merged %s into %s"):format(name, mr.target) or ("%s merges %s when the pipeline passes"):format(forge.name, name)
      finish(started and ("Started %s. %s"):format(table.concat(names, " and "), text) or text)
      done(merged)
    end)
  end
  ---GitLab needs a moment until it counts what was done
  local function is_old(state)
    return M.is_checking(state) or missing.draft and not allowed.draft and (state.draft or state.status == "draft_status")
      or missing.approval and not allowed.approval and state.status == "not_approved" or started and state.pipeline == "manual"
  end
  ---Does the next thing that is missing, each only once, or merges it
  local go_on
  ---Before auto-merge is set: if the project does not ask for a pipeline, GitLab refuses that as long as nothing runs
  local function start_jobs()
    forge.manual_jobs(repo, mr.iid, function(err, jobs)
      local other = vim.iter(jobs or {}):find(function(job) return not vim.tbl_contains(names, job.name) end)
      if err or other then
        return fail(("Not merged, %s: %s"):format(name, err or other.name .. " waits too, and you were not asked about that"))
      end
      play(repo, jobs, function(play_err)
        if play_err then
          return fail(("Not merged, %s: %s"):format(name, play_err))
        end
        started = true
        table.insert(did, (#did > 0 and "started " or "Started ") .. table.concat(names, " and "))
        go_on(10)
      end)
    end)
  end
  function go_on(tries)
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
      if missing.pipeline and not left.pipeline and now.merge.pipeline ~= "success" then -- the project would merge it without one
        left.pipeline = now.merge.pipeline == "manual" and "manual" or true
      end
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
      elseif left.pipeline == "manual" and names and not started then
        start_jobs()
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
---@param done fun(merged: boolean?) it is merged, or something else has changed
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
    local function go_on(names)
      finish((missing.approval and "You can approve %s" or "%s needs no approval"):format(name))
      if not is_open or is_open() then
        ask(repo, mr, reviewed, load, done, missing, names)
      end
    end
    if missing.pipeline ~= "manual" then
      return go_on()
    end
    forge.manual_jobs(repo, mr.iid, function(err, jobs)
      local locked = vim.iter(jobs or {}):find(function(job) return not job.may_play end)
      if err or locked then
        return finish(("Not merged, %s: %s"):format(name, err or "you are not allowed to start " .. locked.name), vim.log.levels.WARN)
      elseif #jobs == 0 then -- somebody has just started it
        missing.pipeline = true
      end
      go_on(#jobs > 0 and names_of(jobs) or nil)
    end)
  end)
end

---The manual jobs that its pipeline waits for, for the menus
---@param state table see M.lines
---@param cb fun(jobs: { id: string, name: string, may_play: boolean }[]) at once if there is nothing to ask
function M.waiting_jobs(repo, iid, state, cb)
  local forge = forge_of(repo)
  if state.state ~= "opened" or state.pipeline ~= "manual" or not forge.manual_jobs then
    return cb({})
  end
  local name = forge.sign .. iid
  local finish = status.start(("Looking which job %s waits for…"):format(name), forge.name)
  forge.manual_jobs(repo, iid, function(err, jobs)
    if err then
      finish(("%s did not say which job %s waits for: %s"):format(forge.name, name, err), vim.log.levels.WARN)
    else
      finish(#jobs > 0 and ("%s waits for %s"):format(name, table.concat(names_of(jobs), " and ")) or name .. " waits for no job any more")
    end
    cb(jobs or {})
  end)
end

---The line in the menus that starts them
---@param jobs table[] see M.waiting_jobs
---@param done fun() they run
---@return table? line text, what it does, and whether it is grey
function M.start_entry(repo, iid, jobs, done)
  if #jobs == 0 then
    return nil
  end
  local forge, names = forge_of(repo), table.concat(names_of(jobs), " and ")
  local locked = vim.iter(jobs):any(function(job) return not job.may_play end)
  return { ("Start the pipeline (%s%s)"):format(names, locked and ": you are not allowed to" or ""), function()
    if locked then
      return vim.notify("You are not allowed to start " .. names, vim.log.levels.WARN)
    end
    local finish = status.start(("Starting %s…"):format(names), forge.name)
    play(repo, jobs, function(err)
      if err then
        return finish(err, vim.log.levels.ERROR)
      end
      finish(("Started %s of %s%d"):format(names, forge.sign, iid))
      vim.defer_fn(done, 2000) -- GitLab says "manual" for a moment longer
    end)
  end, locked }
end

---The line in the menus for a skipped pipeline: it has no jobs to start, so it takes a new one
---@param state table see M.lines
---@param done fun() there is a new one
---@return table? line text and what it does
function M.new_pipeline_entry(repo, iid, state, done)
  local forge = forge_of(repo)
  if state.pipeline ~= "skipped" or not forge.new_pipeline then
    return nil
  end
  return { "Start a new pipeline (the last one was skipped)", function()
    local name = forge.sign .. iid
    local finish = status.start(("Starting a new pipeline for %s…"):format(name), forge.name)
    forge.new_pipeline(repo, iid, function(err)
      if err then
        return finish(("No new pipeline for %s: %s"):format(name, err), vim.log.levels.ERROR)
      end
      finish(("Started a new pipeline for %s"):format(name))
      vim.defer_fn(done, 2000) -- GitLab shows the old one for a moment longer
    end)
  end }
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
