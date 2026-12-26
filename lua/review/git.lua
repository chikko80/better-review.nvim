-- Everything asked from local git. Reads only, except for fetching missing commits (no refs are changed).
-- What is not committed is written as git objects too, but into a folder of this nvim (see M.snapshot).
local diff = require("review.diff")
local run = require("review.run")
local M = {}

local function git(repo, args, cb, stdin, env)
  run(vim.list_extend({ "git", "-C", repo }, args), { stdin = stdin, env = env }, cb)
end

---Waits for one line of output; nil if git fails
local function line(dir, ...)
  local result = vim.system({ "git", "-C", dir, ... }):wait()
  return result.code == 0 and vim.trim(result.stdout) or nil
end

local objects ---@type string? the folder with what is not committed; nvim deletes it when it closes

---So that git finds what is in there
local function with_objects()
  local set = vim.env.GIT_ALTERNATE_OBJECT_DIRECTORIES
  return objects and { GIT_ALTERNATE_OBJECT_DIRECTORIES = objects .. (set and ":" .. set or "") } or nil
end

---Root of the checkout, and GitLab's host and project path from its origin.
function M.repo(dir)
  local root = line(dir, "rev-parse", "--show-toplevel")
  local url = root and line(dir, "remote", "get-url", "origin")
  if not url then
    return
  end
  local host, path = url:match("^%w+://[^/]-([^/@:]+):?%d*/(.+)$")
  if not host then
    host, path = url:match("^[^/]-([^@/:]+):(.+)$")
  end
  if not host then
    return
  end
  return { root = root, host = host, path = (path:gsub("/$", ""):gsub("%.git$", "")) }
end

---The checkout for a review without a merge request, and the default branch it is compared to.
---@return { root: string, branch: string, against: string }?
---@return string? err
function M.checkout(dir)
  local root = line(dir, "rev-parse", "--show-toplevel")
  if not root then
    return nil, "This folder is not a git checkout"
  elseif not line(root, "rev-parse", "--verify", "--quiet", "HEAD") then
    return nil, "There are no commits yet to compare with"
  end
  local default = line(root, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD")
  for _, name in ipairs({ default or "origin/main", "origin/main", "origin/master", "main", "master" }) do
    if line(root, "rev-parse", "--verify", "--quiet", name .. "^{commit}") then
      return { root = root, branch = line(root, "symbolic-ref", "--quiet", "--short", "HEAD") or "no branch", against = name }
    end
  end
  return nil, "No default branch found to compare with (origin/HEAD, main or master)"
end

---The code in the folder as it is now, with new files, but without ignored ones. The repository stays as it is: git
---works on a copy of its index, and writes the changed files into a folder of this nvim.
---@param cb fun(err: string?, mr: { base: string, start: string, head: string, commit: string }?) head: a tree, or the last commit if all is committed
function M.snapshot(root, against, cb)
  local commit, base = line(root, "rev-parse", "HEAD"), line(root, "merge-base", against, "HEAD")
  if not commit or not base then
    return cb(("This branch has nothing in common with %s"):format(against))
  end
  local index = line(root, "rev-parse", "--path-format=absolute", "--git-path", "index")
  local real = line(root, "rev-parse", "--path-format=absolute", "--git-path", "objects")
  local copy = vim.fn.tempname()
  if vim.uv.fs_stat(index) then
    local ok, err = vim.uv.fs_copyfile(index, copy) -- git then knows which files it need not read
    if not ok then
      return cb(err)
    end
  end
  objects = objects or vim.fn.tempname()
  vim.fn.mkdir(objects, "p")
  local env = {
    GIT_INDEX_FILE = copy, GIT_OBJECT_DIRECTORY = objects,
    GIT_ALTERNATE_OBJECT_DIRECTORIES = with_objects().GIT_ALTERNATE_OBJECT_DIRECTORIES .. ":" .. real,
  }
  -- These would run programs of the user, write next to the real index, or refuse a file
  local quiet = { "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.splitIndex=false", "-c", "core.safecrlf=false" }
  local function done(err, tree)
    vim.uv.fs_unlink(copy)
    cb(err, tree and { base = base, start = base, head = tree, commit = commit })
  end
  git(root, vim.list_extend(vim.list_slice(quiet), { "add", "--all", "--", "." }), function(err)
    if err then
      return done(err)
    end
    git(root, vim.list_extend(quiet, { "write-tree" }), function(tree_err, tree)
      if tree_err then
        return done(tree_err)
      end
      tree = vim.trim(tree)
      done(nil, tree == line(root, "rev-parse", commit .. "^{tree}") and commit or tree)
    end, nil, env)
  end, nil, env)
end

---Makes sure both commits are here; downloads the merge request's commits if not.
function M.ensure(repo, iid, shas, cb)
  local function missing(done)
    local input = table.concat(shas, "\n") .. "\n"
    git(repo, { "cat-file", "--batch-check" }, function(err, out)
      done(err, out:find(" missing", 1, true) ~= nil)
    end, input)
  end
  missing(function(err, is_missing)
    if err or not is_missing then
      return cb(err)
    end
    local fetch = { "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--refmap=", "origin" }
    git(repo, vim.list_extend(fetch, { ("refs/merge-requests/%d/head"):format(iid) }), function(fetch_err)
      if fetch_err then
        return cb(fetch_err)
      end
      missing(function(err2, still)
        cb(err2 or still and "The commits of this merge request could not be downloaded" or nil)
      end)
    end)
  end)
end

---The commits of a merge request, newest first.
---@param cb fun(err: string?, commits: { sha: string, parent: string, short: string, title: string }[]?)
function M.commits(repo, base, head, cb)
  -- First parents only: then each one starts where the one before it ends. What was merged in is one commit.
  git(repo, { "log", "--first-parent", "--format=%H %P%x00%h%x00%s", base .. ".." .. head }, function(err, out)
    if err then
      return cb(err)
    end
    local commits = {}
    for _, line in ipairs(diff.lines(out)) do
      local shas, short, title = unpack(vim.split(line, "\0", { plain = true }))
      local sha, parent = shas:match("^(%x+) (%x+)")
      if sha then
        commits[#commits + 1] = { sha = sha, parent = parent, short = short, title = title }
      end
    end
    cb(nil, commits)
  end)
end

---Changes between two commits, with the full text of both sides.
function M.diff(repo, from, to, cb)
  git(repo, {
    "-c", "core.quotePath=false", "diff", "--raw", "-z", "--patch", "--full-index", "--find-renames",
    "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/",
    "--submodule=short", "--unified=3", "--inter-hunk-context=0", from, to, "--",
  }, function(err, out)
    if err then
      return cb(err)
    end
    local ok, files = pcall(diff.parse, out)
    if not ok then
      return cb(tostring(files))
    end
    local shas = {}
    for _, f in ipairs(files) do
      f.old_lines, f.new_lines = {}, {}
      if not f.binary then
        vim.list_extend(shas, { f.old_sha, f.new_sha })
      end
    end
    git(repo, { "cat-file", "--batch" }, function(cat_err, out)
      if cat_err then
        return cb(cat_err)
      end
      local blobs, pos = {}, 1
      for _, sha in ipairs(shas) do
        local stop = out:find("\n", pos, true)
        local kind, size = out:sub(pos, stop - 1):match("^%x+ (%a+) (%d+)$")
        pos = stop + 1
        if size then -- "missing" for the empty side of an added or deleted file, and for submodules
          blobs[sha] = kind == "blob" and out:sub(pos, pos + size - 1) or nil
          pos = pos + size + 1
        end
      end
      for _, f in ipairs(files) do
        if not f.binary then
          local old, new = blobs[f.old_sha], blobs[f.new_sha]
          -- A submodule has no text to show
          if (old == nil and f.status ~= "A") or (new == nil and f.status ~= "D") then
            f.binary = true
          else
            f.old_lines, f.new_lines = diff.lines(old or ""), diff.lines(new or "")
          end
        end
      end
      cb(nil, files)
    end, table.concat(shas, "\n") .. "\n", with_objects())
  end, nil, with_objects())
end

---The folder with the code at the merge request's head: an existing worktree, or one made by worktrunk.
---@param cb fun(err: string?, path: string?, head: string?)
function M.worktree(repo, iid, sha, cb)
  git(repo, { "worktree", "list", "--porcelain" }, function(err, out)
    if err then
      return cb(err)
    end
    local path
    for _, line in ipairs(diff.lines(out)) do
      path = line:match("^worktree (.+)$") or path
      if line == "HEAD " .. sha and vim.fn.isdirectory(path) == 1 then
        return cb(nil, path, sha)
      end
    end
    if vim.fn.executable("wt") == 0 then
      return cb("worktrunk (`wt`) is needed to create the folder, and is not installed")
    end
    run({ "wt", "-C", repo, "switch", "mr:" .. iid, "--no-cd", "--format", "json" }, {}, function(wt_err, json)
      -- wt reports a folder it made even when a later step failed
      local ok, result = pcall(vim.json.decode, json)
      if not ok or type(result) ~= "table" or not result.path then
        return cb(wt_err or "wt gave no folder")
      end
      git(result.path, { "rev-parse", "HEAD" }, function(head_err, head)
        cb(head_err, result.path, vim.trim(head))
        if wt_err then
          vim.notify("wt: " .. wt_err, vim.log.levels.WARN)
        end
      end)
    end)
  end)
end

return M
