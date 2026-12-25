-- What GitLab knows about a merge request, read through `glab`, and kept on disk to open faster next time.
local run = require("review.run")
local M = {}

local function cache_file(repo, iid)
  local name = ("%s/%s!%d"):format(repo.host, repo.path, iid):gsub("/", "%%")
  return vim.fs.joinpath(vim.fn.stdpath("cache"), "review.nvim", name .. ".json")
end

---@alias review.Mr { title: string, base: string, start: string?, head: string }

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

---The open merge requests, last changed first.
---@param cb fun(err: string?, mrs: { iid: integer, title: string, author: string }[]?)
function M.open_mrs(repo, cb)
  -- shortcut: the newest 100 only, read more pages once a project has more open ones
  local endpoint = ("projects/%s/merge_requests?state=opened&order_by=updated_at&per_page=100"):format(
    vim.uri_encode(repo.path, "rfc2396"))
  run({ "glab", "api", endpoint }, { cwd = repo.root }, function(err, out)
    if err then
      return cb(err)
    end
    local ok, data = pcall(vim.json.decode, out, { luanil = { object = true } })
    if not ok or not vim.islist(data) then
      return cb("GitLab gave no list of merge requests")
    end
    cb(nil, vim.tbl_map(function(mr)
      return { iid = mr.iid, title = mr.title, author = mr.author and mr.author.name or "?" }
    end, data))
  end)
end

---Sets where a thread is
local function place(thread, pos, head)
  if pos and (pos.new_path or pos.old_path) then -- a draft about everything has a position without a path
    thread.path = pos.new_path or pos.old_path
    thread.side = pos.new_line and "new" or "old"
    thread.line = pos.new_line or pos.old_line
    local from = pos.line_range and pos.line_range.start or {}
    thread.from = from[thread.side .. "_line"]
    thread.outdated = pos.head_sha ~= head -- GitLab moves the others along with new commits
  end
end

---One of GitLab's discussions as a thread (see threads.lua), or nil if GitLab wrote it itself ("added 1 commit").
---@param me integer the user's id
local function thread_of(discussion, head, me)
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
  local thread = { id = discussion.id, notes = notes, resolved = first.resolved == true }
  place(thread, first.position, head)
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

local my_id = {} ---@type table<string, integer> host -> the user's id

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
    my_id[repo.host] = user.id
    cb(nil, user.id)
  end)
end

local function threads_of(repo, iid, head, id, cb)
  list(repo, endpoint_of(repo, iid, "/discussions"), function(err, discussions)
    if err then
      return cb(err)
    end
    list(repo, endpoint_of(repo, iid, "/draft_notes"), function(draft_err, drafts)
      if draft_err then
        return cb(draft_err)
      end
      local threads, by_id = {}, {}
      for _, discussion in ipairs(discussions) do
        local thread = thread_of(discussion, head, id)
        if thread then
          threads[#threads + 1], by_id[thread.id] = thread, thread
        end
      end
      for _, draft in ipairs(drafts) do
        local note = { author = "You, draft on GitLab", at = "", body = draft.note, private = true, edit = "/draft_notes/" .. draft.id }
        local thread = by_id[draft.discussion_id]
        if thread then
          table.insert(thread.notes, note)
        else
          thread = { id = "gitlab-draft-" .. draft.id, notes = { note } }
          place(thread, draft.position, head)
          threads[#threads + 1] = thread
        end
      end
      cb(nil, threads)
    end)
  end)
end

---All comments, as threads, with the user's own drafts on GitLab. Notes the user can change have `edit`, see M.edit.
---@param head string the commit that is shown
---@param cb fun(err: string?, threads: table[]?)
function M.threads(repo, iid, head, cb)
  me(repo, function(me_err, id)
    if me_err then
      return cb(me_err)
    end
    threads_of(repo, iid, head, id, cb)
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
      cb(err)
    end)
end

---Sends a comment. This, M.edit, M.delete_draft and M.approve are the only things that change something on GitLab.
---@param comment { body: string, position: table?, reply_to: string? }
---@param private boolean as a draft, that only the user sees until they submit it on GitLab
---@param cb fun(err: string?)
function M.send(repo, iid, comment, private, cb)
  if private then
    return post(repo, endpoint_of(repo, iid, "/draft_notes"),
      { note = comment.body, position = comment.position, in_reply_to_discussion_id = comment.reply_to }, cb)
  end
  local rest = comment.reply_to and ("/discussions/%s/notes"):format(comment.reply_to) or "/discussions"
  post(repo, endpoint_of(repo, iid, rest), { body = comment.body, position = comment.position }, cb)
end

---Changes the text of a comment or draft that is on GitLab
---@param note table one with `edit`
---@param cb fun(err: string?)
function M.edit(repo, iid, note, text, cb)
  post(repo, endpoint_of(repo, iid, note.edit), { [note.private and "note" or "body"] = text }, cb, "PUT")
end

---Deletes a draft that is on GitLab
---@param note table one with `edit`
---@param cb fun(err: string?)
function M.delete_draft(repo, iid, note, cb)
  post(repo, endpoint_of(repo, iid, note.edit), vim.empty_dict(), cb, "DELETE")
end

---@param head string GitLab refuses if there are newer commits than this one
function M.approve(repo, iid, head, cb)
  post(repo, endpoint_of(repo, iid, "/approve"), { sha = head }, cb)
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
    local mr = { title = data.title, base = refs.base_sha, start = refs.start_sha, head = refs.head_sha }
    local path = cache_file(repo, iid)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({ vim.json.encode(mr) }, path)
    cb(nil, mr)
  end)
end

return M
