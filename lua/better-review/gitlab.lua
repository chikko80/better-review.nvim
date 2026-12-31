-- What GitLab knows about a merge request, read through `glab`, and kept on disk to open faster next time.
local run = require("better-review.run")
local M = { name = "GitLab", what = "merge request", sign = "!", cli = "glab", wt = "mr:", ref = "refs/merge-requests/%d/head", pipelines = "-/pipelines" }

function M.link(repo, iid)
  return ("https://%s/%s/-/merge_requests/%d"):format(repo.host, repo.path, iid)
end

---How an agent answers a comment
---@param sign string how the answer starts
function M.answer(repo, iid, sign)
  return ("Post it as a reply on GitLab, and always start it with `%s`. Run this in the folder of the code, with the ID of the comment:\n\n```sh\nglab api %s -X POST -f body='%sYour answer'\n```")
    :format(sign, vim.fn.shellescape(("projects/%s/merge_requests/%d/discussions/ID/notes"):format(vim.uri_encode(repo.path, "rfc2396"), iid)), sign)
end

local function cache_file(repo, iid)
  local name = ("%s/%s!%d"):format(repo.host, repo.path, iid):gsub("/", "%%")
  return vim.fs.joinpath(vim.fn.stdpath("cache"), "better-review.nvim", name .. ".json")
end

---@alias review.Mr { title: string, description: string?, base: string, start: string?, head: string, target: string?, source: string? }

---The merge request as it was last time, if it was opened before.
---@return review.Mr?
function M.cached(repo, iid)
  local handle = io.open(cache_file(repo, iid))
  if handle then
    local ok, mr = pcall(vim.json.decode, handle:read("*a"))
    handle:close()
    return ok and mr or nil
  end
end

---@param mr review.Mr
function M.cache(repo, iid, mr)
  local path = cache_file(repo, iid)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ vim.json.encode(mr) }, path)
end

local OPEN_MRS = "project(fullPath: $p%d) { mergeRequests(state: opened, sort: UPDATED_DESC, first: 100) { nodes { "
  .. "iid title targetBranch sourceBranch sourceProjectId targetProjectId sourceBranchProtected draft conflicts autoMergeEnabled detailedMergeStatus diffHeadSha resolvableDiscussionsCount resolvedDiscussionsCount "
  .. "headPipeline { status } author { name } approved approvedBy { nodes { id } } } } }"
-- Only what the list says about those that are not open: with the rest GitLab needs four times as long
local CLOSED_MRS = "project(fullPath: $p%d) { mergeRequests(state: all, sort: UPDATED_DESC, first: 100) { nodes { iid title targetBranch state diffHeadSha author { name } } } }"
local AT_ONCE = 4 -- GitLab allows a "complexity" of 250 in one call, and one such project is about 57

---The open merge requests of projects on the same host, last changed first.
---@param repos table[]
---@param closed boolean? those that are merged or closed instead: what is not open of the last 100
---@param cb fun(answers: { err: string?, mrs: { iid: integer, title: string, author: string, head: string?, target: string, source: string?, merge: table, open: integer }[]? }[]) one for each project
---@param landed fun(some: table<integer, table>)? after each call, with its answers by the index of the project
---@return integer calls how many it makes
function M.open_mrs(repos, cb, closed, landed)
  -- shortcut: the newest 100 of each only, read more pages once a project has more open ones
  local answers = {}
  local function ask(first) -- one call after the other: glab fails if another one renews its login at the same moment
    if first > #repos then
      return cb(answers)
    end
    local last = math.min(first + AT_ONCE - 1, #repos)
    local variables, fields, args = {}, {}, {}
    for i = first, last do
      table.insert(variables, ("$p%d: ID!"):format(i))
      table.insert(fields, ("p%d: %s"):format(i, (closed and CLOSED_MRS or OPEN_MRS):format(i)))
      vim.list_extend(args, { "-f", ("p%d=%s"):format(i, repos[i].path) })
    end
    local query = ("query(%s) { %s }"):format(table.concat(variables, ", "), table.concat(fields, " "))
    run(vim.list_extend({ "glab", "api", "graphql", "-f", "query=" .. query }, args), { cwd = repos[first].root }, function(err, out)
      local ok, answer = pcall(vim.json.decode, out, { luanil = { object = true } })
      for i = first, last do
        local list = not err and ok and vim.tbl_get(answer, "data", "p" .. i, "mergeRequests", "nodes")
        list = closed and list and vim.tbl_filter(function(mr) return mr.state ~= "opened" end, list) or list
        answers[i] = not list and { err = err or "GitLab gave no list of merge requests" } or { mrs = vim.tbl_map(function(mr)
          return {
            iid = tonumber(mr.iid), title = mr.title, author = mr.author and mr.author.name or "?", head = mr.diffHeadSha, target = mr.targetBranch,
            -- nil: others cannot build on it. A fork has its own branches, and a protected one is like main
            source = mr.sourceProjectId == mr.targetProjectId and not mr.sourceBranchProtected and mr.sourceBranch or nil,
            open = (mr.resolvableDiscussionsCount or 0) - (mr.resolvedDiscussionsCount or 0),
            -- `approved` alone is also true if the project needs no approval and nobody gave one
            approvals = #(vim.tbl_get(mr, "approvedBy", "nodes") or {}), approved = mr.approved == true,
            merge = { -- see merge.lua
              state = mr.state or "opened", draft = mr.draft == true, conflicts = mr.conflicts == true, auto = mr.autoMergeEnabled == true,
              status = mr.detailedMergeStatus and mr.detailedMergeStatus:lower(),
              pipeline = mr.headPipeline and mr.headPipeline.status and mr.headPipeline.status:lower(),
            },
          }
        end, list) }
      end
      if landed then
        local some = {}
        for i = first, last do
          some[i] = answers[i]
        end
        landed(some)
      end
      ask(last + 1)
    end)
  end
  ask(1)
  return math.ceil(#repos / AT_ONCE)
end

---Sets where a thread is
local function place(thread, pos, mr)
  if pos then
    thread.path = pos.new_path or pos.old_path
    local range = pos.line_range or {}
    local left = pos.old_line and (not pos.new_line or range["end"] and range["end"].type == "old") -- see drafts.position
    thread.side = left and "old" or "new"
    thread.line = left and pos.old_line or pos.new_line
    local from = range.start or {}
    thread.from = from[thread.side .. "_line"]
    local other = left and "new" or "old"
    if not thread.from and from[other .. "_line"] then
      thread.first = { side = other, line = from[other .. "_line"] }
    end
    thread.origin = { base = pos.base_sha, head = pos.head_sha, line = thread.line, from = thread.from, first = thread.first }
    -- GitLab moves the others along with new commits. One on a line that only some commits remove keeps their base.
    thread.outdated = pos.position_type ~= "file" and (pos.head_sha ~= mr.head or left and pos.base_sha ~= mr.base)
  end
end

---One of GitLab's discussions as a thread (see threads.lua), or nil if GitLab wrote it itself ("added 1 commit").
---@param me integer the user's id
local function thread_of(discussion, mr, me)
  local notes = {}
  for _, note in ipairs(discussion.notes) do
    if not note.system then
      table.insert(notes, {
        author = note.author and note.author.name or "?", at = note.created_at, body = note.body,
        edit = note.author and note.author.id == me and ("/discussions/%s/notes/%d"):format(discussion.id, note.id) or nil,
      })
    end
  end
  if #notes == 0 then
    return
  end
  local first = discussion.notes[1]
  local thread = { id = discussion.id, notes = notes, resolved = first.resolved == true, resolvable = first.resolvable == true }
  place(thread, first.position, mr)
  return thread
end
local function endpoint_of(repo, iid, rest)
  return ("projects/%s/merge_requests/%d%s"):format(vim.uri_encode(repo.path, "rfc2396"), iid, rest)
end

---Every page of a list
local function list(repo, endpoint, cb)
  local all = {}
  local function page(number)
    run({ "glab", "api", ("%s?per_page=100&page=%d"):format(endpoint, number) }, { cwd = repo.root }, function(err, out)
      if err then
        return cb(err)
      end
      local ok, data = pcall(vim.json.decode, out, { luanil = { object = true } })
      if not ok or not vim.islist(data) then
        return cb("GitLab gave no list")
      end
      vim.list_extend(all, data)
      if #data == 100 then
        return page(number + 1)
      end
      cb(nil, all)
    end)
  end
  page(1)
end

local my_id, my_name = {}, {} ---@type table<string, integer>, table<string, string> by host

local function me(repo, cb)
  if my_id[repo.host] then
    return cb(nil, my_id[repo.host])
  end
  run({ "glab", "api", "user" }, { cwd = repo.root }, function(err, out)
    if err then
      return cb(err)
    end
    local ok, user = pcall(vim.json.decode, out)
    if not ok or type(user) ~= "table" or not user.id then
      return cb("GitLab does not say who you are")
    end
    my_id[repo.host], my_name[repo.host] = user.id, user.name
    cb(nil, user.id)
  end)
end

function M.my_name(repo)
  return my_name[repo.host] or "You"
end

---All comments, as threads. Notes the user can change or delete have `edit`, see M.edit.
---@param mr review.Mr
---@param cb fun(err: string?, threads: table[]?)
function M.threads(repo, iid, mr, cb)
  me(repo, function(me_err, id)
    if me_err then
      return cb(me_err)
    end
    list(repo, endpoint_of(repo, iid, "/discussions"), function(err, discussions)
      if err then
        return cb(err)
      end
      local threads = {}
      for _, discussion in ipairs(discussions) do
        threads[#threads + 1] = thread_of(discussion, mr, id)
      end
      cb(nil, threads)
    end)
  end)
end

local function post(repo, endpoint, data, cb, method)
  run({ "glab", "api", endpoint, "-X", method or "POST", "-H", "Content-Type: application/json", "--input", "-" },
    { cwd = repo.root, stdin = vim.json.encode(data) }, function(err, out)
      if err then -- GitLab's reason is in the answer
        local ok, answer = pcall(vim.json.decode, out)
        local reason = ok and type(answer) == "table" and (answer.message or answer.error)
        err = reason and (type(reason) == "string" and reason or vim.json.encode(reason)) or err
      end
      cb(err, out)
    end)
end

---Sends a comment. This, M.edit, M.delete, M.resolve, M.set_draft, M.close, M.merge, M.auto_merge, M.cancel_auto_merge, M.play, M.new_pipeline and M.approve
---are the only things that change something on GitLab.
---@param comment { body: string, position: table?, reply_to: string? }
---@param cb fun(err: string?, id: string?) id of its thread
function M.send(repo, iid, comment, cb)
  local rest = comment.reply_to and ("/discussions/%s/notes"):format(comment.reply_to) or "/discussions"
  post(repo, endpoint_of(repo, iid, rest), { body = comment.body, position = comment.position }, function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "")
    cb(err, comment.reply_to or ok and type(answer) == "table" and answer.id or nil)
  end)
end

---Changes the text of a comment that is on GitLab
---@param note table one with `edit`
---@param cb fun(err: string?)
function M.edit(repo, iid, note, text, cb)
  post(repo, endpoint_of(repo, iid, note.edit), { body = text }, cb, "PUT")
end

---Deletes a comment that is on GitLab
---@param note table one with `edit`
---@param cb fun(err: string?)
function M.delete(repo, iid, note, cb)
  post(repo, endpoint_of(repo, iid, note.edit), vim.empty_dict(), cb, "DELETE")
end

---Marks a thread as resolved, or opens it again
---@param cb fun(err: string?)
function M.resolve(repo, iid, id, resolved, cb)
  post(repo, endpoint_of(repo, iid, "/discussions/" .. id), { resolved = resolved }, cb, "PUT")
end

local SET_DRAFT = "mutation($path: ID!, $iid: String!, $draft: Boolean!) { "
  .. "mergeRequestSetDraft(input: { projectPath: $path, iid: $iid, draft: $draft }) { errors } }"

---@param cb fun(err: string?)
function M.set_draft(repo, iid, draft, cb)
  run({ "glab", "api", "graphql", "-f", "query=" .. SET_DRAFT, "-f", "path=" .. repo.path, "-f", "iid=" .. iid, "-F", "draft=" .. tostring(draft) },
    { cwd = repo.root }, function(err, out)
      if err then
        return cb(err)
      end
      local ok, answer = pcall(vim.json.decode, out, { luanil = { object = true } })
      local errors = ok and vim.tbl_get(answer, "data", "mergeRequestSetDraft", "errors")
      if not errors then -- not allowed: no data, and why is next to it
        return cb(ok and vim.tbl_get(answer, "errors", 1, "message") or "no answer")
      end
      cb(errors[1])
    end)
end

---Closes it without merging
---@param cb fun(err: string?)
function M.close(repo, iid, cb)
  post(repo, endpoint_of(repo, iid, ""), { state_event = "close" }, cb, "PUT")
end

---Merges it the way the merge request and the project are set up (squash, delete the branch)
---@param head string GitLab refuses if there are newer commits than this one
---@param cb fun(err: string?)
function M.merge(repo, iid, head, cb)
  post(repo, endpoint_of(repo, iid, "/merge"), { sha = head }, cb, "PUT")
end

---Lets GitLab merge it when the pipeline passes. If it has passed already, it is merged now.
---@param head string GitLab refuses if there are newer commits than this one
---@param cb fun(err: string?, merged: boolean?)
function M.auto_merge(repo, iid, head, cb)
  -- Both names: before 17.11 GitLab only knows the second one, and without it would merge right away
  post(repo, endpoint_of(repo, iid, "/merge"), { sha = head, auto_merge = true, merge_when_pipeline_succeeds = true }, function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "")
    cb(err, ok and type(answer) == "table" and answer.state == "merged")
  end, "PUT")
end

---@param cb fun(err: string?)
function M.cancel_auto_merge(repo, iid, cb)
  -- The old name: `cancel_auto_merge` only exists since GitLab 19.5
  post(repo, endpoint_of(repo, iid, "/cancel_merge_when_pipeline_succeeds"), vim.empty_dict(), function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "")
    if not err and ok and type(answer) == "table" and answer.status == "error" then
      err = type(answer.message) == "string" and answer.message or "it is not set any more"
    end
    cb(err)
  end)
end

---@param head string GitLab refuses if there are newer commits than this one
function M.approve(repo, iid, head, cb)
  post(repo, endpoint_of(repo, iid, "/approve"), { sha = head }, function(err)
    cb(err and err:find("401", 1, true) and "GitLab does not allow you to approve this one. Is it your own?" or err)
  end)
end

local RIGHTS = "query($path: ID!, $iid: String!) { project(fullPath: $path) { mergeRequest(iid: $iid) { approvalsLeft userPermissions { canApprove canMerge } } } }"

---Whether the user's approval is all it needs. Not part of the list: for four projects at once GitLab refuses that as too complex.
---@param cb fun(why_not: string?, needed: boolean?) needed: their approval is missing
function M.may_approve(repo, iid, cb)
  run({ "glab", "api", "graphql", "-f", "query=" .. RIGHTS, "-f", "path=" .. repo.path, "-f", "iid=" .. iid }, { cwd = repo.root }, function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "", { luanil = { object = true } })
    local mr = not err and ok and vim.tbl_get(answer, "data", "project", "mergeRequest")
    if not mr then
      return cb(err or "GitLab did not say who can approve it")
    end
    local left, rights = mr.approvalsLeft or 0, mr.userPermissions or {}
    cb(not rights.canMerge and "you are not allowed to merge it" or left > 1 and ("%d approvals are missing"):format(left)
      or left == 1 and not rights.canApprove and "an approval is missing, and you cannot give it" or nil, left == 1)
  end)
end

local MANUAL_JOBS = "query($path: ID!, $iid: String!) { project(fullPath: $path) { mergeRequest(iid: $iid) { "
  .. "headPipeline { jobs(statuses: MANUAL, first: 100) { nodes { id name allowFailure canPlayJob } } } } } }"

---The jobs that have to be started by hand before the pipeline goes on. Not those that it can do without, like a deployment.
---@param cb fun(err: string?, jobs: { id: string, name: string, may_play: boolean }[]?)
function M.manual_jobs(repo, iid, cb)
  run({ "glab", "api", "graphql", "-f", "query=" .. MANUAL_JOBS, "-f", "path=" .. repo.path, "-f", "iid=" .. iid }, { cwd = repo.root }, function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "", { luanil = { object = true } })
    local mr = not err and ok and vim.tbl_get(answer, "data", "project", "mergeRequest")
    if not mr then
      return cb(err or "GitLab did not say which job it waits for")
    end
    local jobs = vim.tbl_filter(function(job) return job.allowFailure == false end, vim.tbl_get(mr, "headPipeline", "jobs", "nodes") or {})
    cb(nil, vim.tbl_map(function(job) return { id = job.id, name = job.name, may_play = job.canPlayJob == true } end, jobs))
  end)
end

local PLAY = "mutation($id: CiProcessableID!) { jobPlay(input: { id: $id }) { errors } }"

---Starts a manual job
---@param job table one of M.manual_jobs
---@param cb fun(err: string?)
function M.play(repo, job, cb)
  run({ "glab", "api", "graphql", "-f", "query=" .. PLAY, "-f", "id=" .. job.id }, { cwd = repo.root }, function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "", { luanil = { object = true } })
    local errors = not err and ok and vim.tbl_get(answer, "data", "jobPlay", "errors")
    if not errors then
      return cb(err or ok and vim.tbl_get(answer, "errors", 1, "message") or "no answer")
    end
    cb(errors[1])
  end)
end

---Makes a new pipeline, like "Run pipeline" on the page
---@param cb fun(err: string?)
function M.new_pipeline(repo, iid, cb)
  post(repo, endpoint_of(repo, iid, "/pipelines"), vim.empty_dict(), function(err, out)
    local ok, answer = pcall(vim.json.decode, out or "")
    if not err and ok and type(answer) == "table" and answer.status == "skipped" then -- "[skip ci]" in the title or a commit
      err = "it was skipped again"
    end
    cb(err)
  end)
end

---Lets GitLab look again which open ones can be merged. It does that in the background, and only for those it does not know:
---all of them after a merge into their target. The list alone never makes it look.
---@param cb fun(err: string?) it has been asked, not: it is done
function M.recheck(repo, cb)
  local endpoint = ("projects/%s/merge_requests?state=opened&order_by=updated_at&per_page=100&view=simple&with_merge_status_recheck=true")
    :format(vim.uri_encode(repo.path, "rfc2396"))
  run({ "glab", "api", endpoint }, { cwd = repo.root }, function(err) cb(err) end)
end

---@param cb fun(err: string?, mr: review.Mr?)
function M.mr(repo, iid, cb)
  local endpoint = ("projects/%s/merge_requests/%d"):format(vim.uri_encode(repo.path, "rfc2396"), iid)
  run({ "glab", "api", endpoint }, { cwd = repo.root }, function(err, out)
    if err then
      return cb(err)
    end
    local ok, data = pcall(vim.json.decode, out, { luanil = { object = true } })
    local refs = ok and data.diff_refs
    if not (refs and refs.base_sha and refs.head_sha) then
      return cb("GitLab has no diff for this merge request")
    end
    local mr = { title = data.title, description = data.description, base = refs.base_sha, start = refs.start_sha, head = refs.head_sha, target = data.target_branch, source = data.source_branch }
    M.cache(repo, iid, mr)
    mr.merge = { -- not saved: it changes all the time. See merge.lua
      state = data.state or "opened", draft = data.draft == true, conflicts = data.has_conflicts == true, auto = data.merge_when_pipeline_succeeds == true,
      status = data.detailed_merge_status, pipeline = data.head_pipeline and data.head_pipeline.status,
    }
    cb(nil, mr)
  end)
end

return M
