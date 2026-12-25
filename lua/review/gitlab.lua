-- What GitLab knows about a merge request, read through `glab`, and kept on disk to open faster next time.
local run = require("review.run")
local M = {}

local function cache_file(repo, iid)
  local name = ("%s/%s!%d"):format(repo.host, repo.path, iid):gsub("/", "%%")
  return vim.fs.joinpath(vim.fn.stdpath("cache"), "review.nvim", name .. ".json")
end

---@alias review.Mr { title: string, base: string, head: string }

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
    local mr = { title = data.title, base = refs.base_sha, head = refs.head_sha }
    local path = cache_file(repo, iid)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({ vim.json.encode(mr) }, path)
    cb(nil, mr)
  end)
end

return M
