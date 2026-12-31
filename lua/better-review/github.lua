-- The same as gitlab.lua, for a pull request on GitHub, through `gh`. A thread has the shape described in threads.lua.
--
-- Two things that GitLab can do and GitHub cannot are written in the text of a comment, as a link that also works on the
-- website. The plugin reads it again, and does not show it (it is the `prefix` of the note):
-- a comment on a line far from any change is one on the file, and starts with a link to the line;
-- an answer to a comment on the whole pull request is another such comment, and starts with "Answer to <link>".
local gitlab = require("better-review.gitlab")
local run = require("better-review.run")
local M = {
  name = "GitHub", what = "pull request", sign = "#", cli = "gh", wt = "pr:", ref = "refs/pull/%d/head", pipelines = "actions",
  cached = gitlab.cached,
}

function M.link(repo, iid)
  return ("https://%s/%s/pull/%d"):format(repo.host, repo.path, iid)
end

function M.answer(repo, iid, sign)
  local text = "Post it as a reply on GitHub, and always start it with `%s`. Run this in the folder of the code, with the ID of the comment:"
    .. "\n\n```sh\ngh api --hostname %s repos/%s/pulls/%d/comments/ID/replies -f body='%sYour answer'\n```"
    .. "\n\nIf the ID is not a number, but like `issuecomment-1`, run this instead, with the ID in the link:"
    .. "\n\n```sh\ngh api --hostname %s repos/%s/issues/%d/comments -f body='Answer to %s#ID\n\n%sYour answer'\n```"
  return text:format(sign, repo.host, repo.path, iid, sign, repo.host, repo.path, iid, M.link(repo, iid), sign)
end

---@param args string[]
---@param cb fun(err: string?, answer: any, refused: boolean?) refused: GitHub understood it, but does not want it
local function api(repo, args, cb, data)
  local cmd = vim.list_extend({ "gh", "api", "--hostname", repo.host }, args)
  run(cmd, { cwd = repo.root, stdin = data and vim.json.encode(data) or nil }, function(err, out)
    local ok, answer = pcall(vim.json.decode, out, { luanil = { object = true } })
    answer = ok and type(answer) == "table" and answer or nil
    if not err then
      return cb(nil, answer)
    end
    local reasons = {} -- they are in the answer
    for _, reason in ipairs(answer and answer.errors or {}) do
      reasons[#reasons + 1] = type(reason) == "table" and (reason.message or reason.code) or tostring(reason)
    end
    local text = #reasons > 0 and table.concat(reasons, ", ") or answer and answer.message or err
    if text:find("one pending review", 1, true) then
      text = "you have a review on the GitHub website that is not submitted. Submit or discard it there first"
    end
    cb(text, nil, err:find("HTTP 422", 1, true) ~= nil)
  end)
end

---@param method string
local function rest(repo, method, path, data, cb)
  api(repo, { ("repos/%s/%s"):format(repo.path, path), "-X", method, "--input", "-" }, cb, data)
end

local function graphql(repo, query, cb, ...)
  api(repo, vim.list_extend({ "graphql", "-f", "query=" .. query }, { ... }), cb)
end

---A query about the repository, or with `iid` about a pull request
local function ask(repo, iid, fields, cb, ...)
  local owner, name = repo.path:match("^([^/]+)/(.+)$")
  local query = ("query($owner: String!, $name: String!%s) { viewer { login } repository(owner: $owner, name: $name) { %s } }"):format(
    (...) and ", $endCursor: String" or "", iid and ("pullRequest(number: %d) { %s }"):format(iid, fields) or fields)
  graphql(repo, query, cb, "-f", "owner=" .. (owner or ""), "-f", "name=" .. (name or ""), ...)
end

local FIELDS = "id number title body state isDraft mergeable mergeStateStatus reviewDecision baseRefName baseRefOid headRefName headRefOid "
  .. "author { login } commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } "
local CHECKS = { FAILURE = "checks_failed", ERROR = "checks_failed", PENDING = "checks_running", EXPECTED = "checks_running" }

---What merge.lua needs to know, in GitLab's words
local function merge_state(pr)
  local rollup = vim.tbl_get(pr, "commits", "nodes", 1, "commit", "statusCheckRollup")
  local checks = rollup and CHECKS[rollup.state]
  local status = "mergeable"
  if pr.mergeable == "UNKNOWN" or pr.mergeStateStatus == "UNKNOWN" then
    status = "checking"
  elseif pr.isDraft then
    status = "draft_status"
  elseif pr.mergeable == "CONFLICTING" then
    status = "conflict"
  elseif pr.reviewDecision == "CHANGES_REQUESTED" then
    status = "requested_changes"
  elseif pr.reviewDecision == "REVIEW_REQUIRED" then
    status = "not_approved"
  elseif pr.mergeStateStatus == "BEHIND" then
    status = "behind_the_target_branch"
  elseif pr.mergeStateStatus == "BLOCKED" then -- GitHub does not say by what
    status = checks and "ci_checks" or "blocked_by_the_rules_of_the_branch"
  end
  return {
    state = pr.state == "OPEN" and "opened" or pr.state:lower(), draft = pr.isDraft == true, conflicts = pr.mergeable == "CONFLICTING",
    status = status, pipeline = checks, by = "GitHub",
  }
end

---@param cb fun(err: string?, mrs: table[]?)
---@param closed boolean? see M.open_mrs
local function open_mrs(repo, cb, closed)
  -- shortcut: the newest 100 only, and 100 threads of each, read more pages once a project has more
  local fields = closed and "number title state baseRefName headRefOid author { login } " -- only what the list says about them
    or FIELDS:gsub("body ", "") .. "isCrossRepository headRef { branchProtectionRule { id } } reviewThreads(first: 100) { nodes { isResolved } } latestOpinionatedReviews(first: 100) { nodes { state } } "
  ask(repo, nil, ("viewerDefaultMergeMethod defaultBranchRef { name } pullRequests(states: %s, first: 100, orderBy: { field: UPDATED_AT, direction: DESC }) { nodes { %s} }"):format(
    closed and "[MERGED, CLOSED]" or "OPEN", fields), function(err, answer)
    local project = vim.tbl_get(answer or {}, "data", "repository")
    if err or not project then
      return cb(err or "GitHub gave no list of pull requests")
    end
    cb(nil, vim.tbl_map(function(pr)
      local main = pr.headRefName == vim.tbl_get(project, "defaultBranchRef", "name") or vim.tbl_get(pr, "headRef", "branchProtectionRule")
      return {
        iid = pr.number, title = pr.title, author = pr.author and pr.author.login or "ghost", head = pr.headRefOid, target = pr.baseRefName,
        source = not pr.isCrossRepository and not main and pr.headRefName or nil, -- nil: others cannot build on it
        open = #vim.tbl_filter(function(thread) return not thread.isResolved end, vim.tbl_get(pr, "reviewThreads", "nodes") or {}),
        approvals = #vim.tbl_filter(function(review) return review.state == "APPROVED" end, vim.tbl_get(pr, "latestOpinionatedReviews", "nodes") or {}),
        approved = pr.reviewDecision ~= "REVIEW_REQUIRED" and pr.reviewDecision ~= "CHANGES_REQUESTED",
        merge = merge_state(pr), method = project.viewerDefaultMergeMethod:lower(),
      }
    end, project.pullRequests.nodes))
  end)
end

---The open pull requests, last changed first.
---@param repos table[]
---@param closed boolean? those that are merged or closed instead
---@param cb fun(answers: { err: string?, mrs: table[]? }[]) one for each project
---@param landed fun(some: table<integer, table>)? after each call, with its answer by the index of the project
---@return integer calls how many it makes
function M.open_mrs(repos, cb, closed, landed)
  local answers, waiting = {}, #repos
  for i, repo in ipairs(repos) do
    open_mrs(repo, function(err, mrs)
      answers[i], waiting = { err = err, mrs = mrs }, waiting - 1
      if landed then
        landed({ [i] = answers[i] })
      end
      if waiting == 0 then
        cb(answers)
      end
    end, closed)
  end
  return #repos
end

---@param cb fun(err: string?, mr: review.Mr?)
function M.mr(repo, iid, cb)
  ask(repo, iid, FIELDS, function(err, answer)
    local pr = vim.tbl_get(answer or {}, "data", "repository", "pullRequest")
    if err or not pr then
      return cb(err or "GitHub gave no pull request")
    end
    local function done(base)
      local mr = { title = pr.title, description = pr.body, base = base, start = pr.baseRefOid, head = pr.headRefOid, target = pr.baseRefName, source = pr.headRefName }
      gitlab.cache(repo, iid, mr)
      mr.merge = merge_state(pr) -- not saved: it changes all the time
      cb(nil, mr)
    end
    local before = M.cached(repo, iid)
    if before and before.head == pr.headRefOid and before.start == pr.baseRefOid then
      return done(before.base)
    end
    -- The second page: the files are only on the first one, and nobody needs them here
    api(repo, { ("repos/%s/compare/%s...%s?per_page=1&page=2"):format(repo.path, pr.baseRefOid, pr.headRefOid) }, function(compare_err, compared)
      local base = vim.tbl_get(compared or {}, "merge_base_commit", "sha")
      if not base then
        return cb(compare_err or "GitHub has no diff for this pull request")
      end
      done(base)
    end)
  end)
end

local my_name = {} ---@type table<string, string> by host
local nodes = {} ---@type table<string, { id: string, plain: boolean? }> what GraphQL calls a thread, by its id

function M.my_name(repo)
  return my_name[repo.host] or "You"
end

local function note_of(comment, edit)
  return {
    author = comment.author and comment.author.login or "ghost", at = comment.createdAt or "", body = comment.body,
    edit = comment.viewerDidAuthor and ("%s/%d"):format(edit, comment.databaseId) or nil,
  }
end

---Takes the link off the text of a note, see the top
---@return string? what the pattern has caught in it
local function take_prefix(note, pattern)
  local prefix, rest_of_it = note.body:match("^(" .. pattern:gsub("[()]", "") .. "%s+)(.*)$")
  if prefix then
    note.prefix, note.body = prefix, rest_of_it
    return prefix:match(pattern)
  end
end

local LINE = "https://%S+/blob/(%x+/%S+#L%d+%-?L?%d*)"
local ANSWER = "Answer to https://%S+#(%a+%-%d+)"

---@return table? thread nil if there is nothing in it but what the user has not submitted on the website
local function thread_of(node, mr)
  local notes = {}
  for _, comment in ipairs(node.comments.nodes) do
    if comment.state ~= "PENDING" then
      notes[#notes + 1] = note_of(comment, "pulls/comments")
    end
  end
  if #notes == 0 then
    return
  end
  local first = node.comments.nodes[1]
  local thread = { id = ("%d"):format(first.databaseId), notes = notes, resolved = node.isResolved, resolvable = true, path = node.path }
  nodes[thread.id] = { id = node.id }
  if node.subjectType == "FILE" then
    local spot = take_prefix(notes[1], LINE)
    if spot then
      local sha, path, from, to = spot:match("^(%x+)/([^#]+)#L(%d+)%-?L?(%d*)$")
      thread.side, thread.from, thread.line = "new", tonumber(from), tonumber(to) or tonumber(from)
      thread.origin = { head = sha, line = thread.line, from = thread.from }
      thread.outdated, thread.old_path = sha ~= mr.head, vim.uri_decode((path:gsub("%?.*", "")))
    end
    return thread
  end
  thread.outdated = not node.line
  thread.side = node.diffSide == "LEFT" and "old" or "new"
  thread.line = node.line or node.originalLine
  -- For one line, startLine is some line too; only the original one is nil then
  local from = node.originalStartLine and (node.line and node.startLine or node.originalStartLine)
  local from_side = node.startDiffSide == "LEFT" and "old" or "new"
  if from and node.startDiffSide and from_side ~= thread.side then
    thread.first = { side = from_side, line = from }
  else
    thread.from = from
  end
  local original = first.originalCommit and first.originalCommit.oid
  local moved = original ~= mr.head and thread.side == "new" -- the numbers on the left only change with the base
  thread.origin = {
    base = node.line and mr.base or nil, head = original, first = thread.first,
    line = moved and node.originalLine or thread.line, from = moved and not thread.first and node.originalStartLine or thread.from,
  }
  return thread
end

---Finds the lines far from any change again that were written on an older commit: GitHub does not move them along
local function follow(repo, iid, mr, threads, cb)
  local old = vim.tbl_filter(function(thread) return thread.old_path and thread.outdated end, threads)
  if #old == 0 then
    return cb(nil, threads)
  end
  local git = require("better-review.git")
  git.ensure(repo, M, iid, { mr.head }, function()
    for _, thread in ipairs(old) do
      local before, now = git.lines(repo.root, thread.origin.head, thread.old_path), git.lines(repo.root, mr.head, thread.path)
      local map = before and now and require("better-review.commits").map(before, now)
      local line = map and map(thread.line)
      if line then
        thread.line, thread.from, thread.outdated = line, map(thread.from), false
      else -- gone: then it is on the left where the commits after that one are shown
        thread.side, thread.origin.base, thread.origin.head = "old", thread.origin.head, nil
      end
    end
    cb(nil, threads)
  end)
end

---Every page of a list that a pull request has
local function list(repo, iid, name, fields, cb)
  local query = ("%s(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor } nodes { %s } }"):format(name, fields)
  ask(repo, iid, query, function(err, pages)
    local all = {}
    for _, page in ipairs(pages or {}) do
      my_name[repo.host] = page.data.viewer.login
      vim.list_extend(all, page.data.repository.pullRequest[name].nodes)
    end
    cb(err, all)
  end, "--paginate", "--slurp")
end

local COMMENT = "databaseId body viewerDidAuthor author { login } "

---All comments, as threads. Notes the user can change or delete have `edit`, see M.edit.
---@param mr review.Mr
---@param cb fun(err: string?, threads: table[]?)
function M.threads(repo, iid, mr, cb)
  local got, waiting, failed = {}, 3, nil
  local function done()
    if failed then
      return cb(failed)
    end
    local plain, threads, by_id = {}, {}, {}
    for _, review in ipairs(got.reviews) do
      if review.state ~= "PENDING" and review.body ~= "" then
        plain[#plain + 1] = { review, "pullrequestreview", ("pulls/%d/reviews"):format(iid) }
      end
    end
    for _, comment in ipairs(got.comments) do
      plain[#plain + 1] = { comment, "issuecomment", "issues/comments" }
    end
    table.sort(plain, function(a, b) return a[1].createdAt < b[1].createdAt end)
    for _, one in ipairs(plain) do
      local comment, note = one[1], note_of(one[1], one[3])
      local id = ("%s-%d"):format(one[2], comment.databaseId)
      local answered = by_id[note.body:match("^" .. ANSWER)]
      if answered then
        take_prefix(note, ANSWER)
        table.insert(answered.notes, note)
      else
        -- `optional`: resolving it hides it on GitHub, but nobody has to
        threads[#threads + 1] = { id = id, notes = { note }, resolved = comment.isMinimized, resolvable = true, optional = true }
        nodes[id] = { id = comment.id, plain = true }
      end
      by_id[id] = answered or threads[#threads]
    end
    for _, node in ipairs(got.reviewThreads) do
      threads[#threads + 1] = thread_of(node, mr)
    end
    follow(repo, iid, mr, threads, cb)
  end
  for name, fields in pairs({
    -- shortcut: the first 100 comments of a thread only
    reviewThreads = "id isResolved path subjectType line startLine originalLine originalStartLine diffSide startDiffSide "
      .. "comments(first: 100) { nodes { state createdAt originalCommit { oid } " .. COMMENT .. "} }",
    comments = "id isMinimized createdAt " .. COMMENT,
    reviews = "id isMinimized state createdAt: submittedAt " .. COMMENT,
  }) do
    list(repo, iid, name, fields, function(err, all)
      got[name], failed, waiting = all, failed or err, waiting - 1
      if waiting == 0 then
        done()
      end
    end)
  end
end

---The two ends of a comment, from what drafts.position says for GitLab
---@return { line: integer, side: string, start_line: integer?, start_side: string? }
local function ends(position)
  local range = position.line_range or {}
  local last, first = range["end"] or position, range.start
  local side = last.type ~= "old" and last.new_line and "RIGHT" or "LEFT"
  local function number(at, wanted)
    return wanted == "RIGHT" and at.new_line or wanted == "LEFT" and at.old_line or nil
  end
  local out = { line = number(last, side), side = side }
  if first then
    out.start_side = number(first, side) and side or side == "LEFT" and "RIGHT" or "LEFT"
    out.start_line = number(first, out.start_side)
    if out.start_side == side and out.start_line == out.line then
      out.start_line, out.start_side = nil, nil
    end
  end
  return out
end

---Sends a comment. This, M.edit, M.delete, M.resolve, M.set_draft, M.close, M.merge and M.approve are the only things that change something on GitHub.
---@param comment { body: string, position: table?, reply_to: string? }
---@param cb fun(err: string?, id: string?) id of its thread
function M.send(repo, iid, comment, cb)
  local position, reply_to = comment.position, comment.reply_to
  if reply_to and reply_to:find("%a") then
    local body = ("Answer to %s#%s\n\n%s"):format(M.link(repo, iid), reply_to, comment.body)
    return rest(repo, "POST", ("issues/%d/comments"):format(iid), { body = body }, function(err) cb(err, reply_to) end)
  elseif reply_to then
    return rest(repo, "POST", ("pulls/%d/comments/%s/replies"):format(iid, reply_to), { body = comment.body }, function(err) cb(err, reply_to) end)
  elseif not position then
    return rest(repo, "POST", ("issues/%d/comments"):format(iid), { body = comment.body }, function(err, answer)
      cb(err, answer and answer.id and ("issuecomment-%d"):format(answer.id))
    end)
  end
  local mr = assert(M.cached(repo, iid))
  local function post(data, failed)
    data.path = position.new_path
    rest(repo, "POST", ("pulls/%d/comments"):format(iid), data, function(err, answer, refused)
      if err and refused and failed then
        return failed()
      end
      cb(err, answer and answer.id and ("%d"):format(answer.id))
    end)
  end
  if position.position_type == "file" then
    return post({ body = comment.body, commit_id = mr.head, subject_type = "file" })
  end
  local at = ends(position)
  local function on_file()
    local left = at.side == "LEFT"
    local path = left and position.old_path or position.new_path
    -- An unchanged line is linked on the right, where it is looked for later
    local range = position.line_range
    local last, first = range and range["end"] or position, range and range.start or position
    left = left and not last.new_line
    local line, from = left and last.old_line or last.new_line, left and first.old_line or not left and first.new_line or nil
    path = left and path or position.new_path
    local link = ("https://%s/%s/blob/%s/%s%s#L%d%s"):format(repo.host, repo.path, left and position.base_sha or position.head_sha,
      (vim.uri_encode(path, "rfc2396"):gsub("%%2[Ff]", "/")), path:find("%.md$") and "?plain=1" or "", from or line,
      from and from ~= line and "-L" .. line or "")
    post({ body = link .. "\n\n" .. comment.body, commit_id = mr.head, subject_type = "file" })
  end
  if at.side == "LEFT" and position.base_sha ~= mr.base then
    return on_file() -- GitHub would take the number, but for a line of the base it knows
  end
  post(vim.tbl_extend("error", at, { body = comment.body, commit_id = position.head_sha }), on_file)
end

---Changes the text of a comment that is on GitHub
---@param note table one with `edit`
---@param cb fun(err: string?)
function M.edit(repo, _, note, text, cb)
  rest(repo, note.edit:find("reviews", 1, true) and "PUT" or "PATCH", note.edit,
    { body = (note.prefix or "") .. text }, cb)
end

---Deletes a comment that is on GitHub
---@param note table one with `edit`
---@param cb fun(err: string?)
function M.delete(repo, _, note, cb)
  if note.edit:find("reviews", 1, true) then
    return vim.schedule(function() cb("the text of a submitted review can only be changed, or resolved to hide it") end)
  end
  rest(repo, "DELETE", note.edit, vim.empty_dict(), cb)
end

---Marks a thread as resolved, or opens it again
---@param cb fun(err: string?)
function M.resolve(repo, _, id, resolved, cb)
  local node = nodes[id]
  local mutation = node.plain and (resolved and "minimizeComment(input: { subjectId: $id, classifier: RESOLVED })" or "unminimizeComment(input: { subjectId: $id })")
    or (resolved and "resolveReviewThread" or "unresolveReviewThread") .. "(input: { threadId: $id })"
  graphql(repo, ("mutation($id: ID!) { %s { clientMutationId } }"):format(mutation), cb, "-f", "id=" .. node.id)
end

---What GraphQL calls a pull request, and its newest commit
local function find(repo, iid, cb)
  ask(repo, iid, "id headRefOid", function(err, answer)
    local pr = vim.tbl_get(answer or {}, "data", "repository", "pullRequest")
    cb(err or not pr and "no answer" or nil, pr)
  end)
end

---@param cb fun(err: string?)
function M.set_draft(repo, iid, draft, cb)
  find(repo, iid, function(err, pr)
    if err then
      return cb(err)
    end
    graphql(repo, ("mutation($id: ID!) { %s(input: { pullRequestId: $id }) { clientMutationId } }"):format(
      draft and "convertPullRequestToDraft" or "markPullRequestReadyForReview"), cb, "-f", "id=" .. pr.id)
  end)
end

---Closes it without merging
---@param cb fun(err: string?)
function M.close(repo, iid, cb)
  rest(repo, "PATCH", ("pulls/%d"):format(iid), { state = "closed" }, cb)
end

---Merges it. Whether the branch is deleted is a setting of the repository.
---@param head string GitHub refuses if there are newer commits than this one
---@param cb fun(err: string?)
---@param method string see M.open_mrs
function M.merge(repo, iid, head, cb, method)
  rest(repo, "PUT", ("pulls/%d/merge"):format(iid), { sha = head, merge_method = method }, cb)
end

---@param head string if there are newer commits than this one, it is not approved
function M.approve(repo, iid, head, cb)
  find(repo, iid, function(err, pr)
    if err or pr.headRefOid ~= head then
      return cb(err or "there are newer commits, open it again to see them")
    end
    rest(repo, "POST", ("pulls/%d/reviews"):format(iid), { event = "APPROVE", commit_id = head }, function(post_err)
      cb(post_err and post_err:find("your own pull request", 1, true) and "GitHub does not allow you to approve your own pull request" or post_err)
    end)
  end)
end

return M
