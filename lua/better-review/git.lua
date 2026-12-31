-- Everything asked from local git. Reads only, except for fetching missing commits (no refs are changed).
-- What is not committed is written as git objects too, but into a folder of this nvim (see M.snapshot), and
-- kept in one of the plugin if an agent was told about it (see M.keep).
local diff = require("better-review.diff")
local run = require("better-review.run")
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
local kept = {} ---@type string[] folders of M.keep that are in use
local KEEP, KEEP_BYTES = 10, 20 * 1024 * 1024 -- so many states, each at most this big

---So that git finds what is in these folders too
local function with_objects(folders)
  folders = vim.list_extend({}, folders or vim.list_extend({ objects }, kept))
  table.insert(folders, vim.env.GIT_ALTERNATE_OBJECT_DIRECTORIES)
  return #folders > 0 and { GIT_ALTERNATE_OBJECT_DIRECTORIES = table.concat(folders, ":") } or nil
end

M.objects_env = with_objects

---Root of the checkout, and the host and project path of its remote: origin, but on GitHub upstream if there is one. Then
---origin is the user's fork, and the pull requests are not there.
function M.repo(dir)
  local root = line(dir, "rev-parse", "--show-toplevel")
  local upstream = root and line(dir, "remote", "get-url", "upstream")
  local remote = upstream and upstream:find("github.", 1, true) and "upstream" or "origin"
  local url = root and line(dir, "remote", "get-url", remote)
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
  return { root = root, remote = remote, host = host, path = (path:gsub("/$", ""):gsub("%.git$", "")) }
end

---@return string? root of the checkout that a folder is in
function M.root(dir)
  return line(dir, "rev-parse", "--show-toplevel")
end

---@return string? path inside of the checkout, nil if it is not in there
function M.inside(root, path)
  local folder, real = vim.uv.fs_realpath(root), vim.uv.fs_realpath(path)
  return folder and real and vim.fs.relpath(folder, real)
end

---Whether both are checkouts of the same project
---@param a table? see M.repo
---@param b table?
function M.is_same(a, b)
  return a ~= nil and b ~= nil and a.host == b.host and a.path:lower() == b.path:lower()
end

---@param text string link to a merge request or pull request, or only its number
---@return integer? iid
---@return { host: string, path: string }? repo none for a number
function M.parse_mr(text)
  local host, path, iid = text:match("^https?://([^/]+)/(.-)/%-/merge_requests/(%d+)")
  if not host then
    host, path, iid = text:match("^https?://([^/]+)/([^/]+/[^/]+)/pull/(%d+)")
  end
  return tonumber(iid or text:match("^[!#]?(%d+)$")), host and { host = host, path = path } or nil
end

---@param root string of a checkout
---@return string the root of the one it is a worktree of, or of itself
function M.main_checkout(root)
  local common = line(root, "rev-parse", "--path-format=absolute", "--git-common-dir")
  return common and vim.fs.basename(common) == ".git" and vim.fs.dirname(common) or root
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
---@param cb fun(err: string?, mr: { base: string, start: string, head: string, commit: string, tree: string }?) head: a tree, or the last commit if all is committed
function M.snapshot(root, against, cb)
  local commit, base = line(root, "rev-parse", "HEAD"), line(root, "merge-base", against, "HEAD")
  if not commit or not base then
    return cb(("This branch has nothing in common with %s"):format(against))
  end
  local index = line(root, "rev-parse", "--path-format=absolute", "--git-path", "index")
  local real = line(root, "rev-parse", "--path-format=absolute", "--git-path", "objects")
  local copy = vim.fn.tempname()
  local stat = vim.uv.fs_stat(index)
  if stat then
    local ok, err = vim.uv.fs_copyfile(index, copy) -- git then knows which files it need not read
    if ok then -- with a newer time git would miss a file changed in the second of the commit, if its size is the same
      ok, err = vim.uv.fs_utime(copy, stat.mtime.sec, stat.mtime.sec)
    end
    if not ok then
      return cb(err)
    end
  end
  objects = objects or vim.fn.tempname()
  vim.fn.mkdir(objects, "p")
  local env = {
    GIT_INDEX_FILE = copy, GIT_OBJECT_DIRECTORY = objects,
    GIT_ALTERNATE_OBJECT_DIRECTORIES = with_objects({ objects, real }).GIT_ALTERNATE_OBJECT_DIRECTORIES, -- not those of M.keep: they may be deleted
  }
  -- These would run programs of the user, write next to the real index, or refuse a file
  local quiet = { "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.splitIndex=false", "-c", "core.safecrlf=false" }
  local function done(err, tree)
    vim.uv.fs_unlink(copy)
    local head = tree and tree == line(root, "rev-parse", commit .. "^{tree}") and commit or tree
    cb(err, tree and { base = base, start = base, head = head, commit = commit, tree = tree })
  end
  git(root, vim.list_extend(vim.list_slice(quiet), { "add", "--all", "--", "." }), function(err)
    if err then
      return done(err)
    end
    git(root, vim.list_extend(quiet, { "write-tree" }), function(tree_err, tree)
      if tree_err then
        return done(tree_err)
      end
      done(nil, vim.trim(tree))
    end, nil, env)
  end, nil, env)
end

local function kept_folder(tree)
  return vim.fs.joinpath(vim.fn.stdpath("state"), "better-review.nvim", "states", tree)
end

---Whether all files of a tree can still be read, also from what M.keep kept
function M.whole(root, tree)
  local folder = kept_folder(tree)
  if vim.uv.fs_stat(folder) and not vim.tbl_contains(kept, folder) then
    table.insert(kept, folder)
  end
  return vim.system({ "git", "-C", root, "rev-list", "--objects", "--quiet", tree }, { env = with_objects() }):wait().code == 0
end

---Keeps the code of a snapshot for a later nvim: the part of it that is not in the repository
---@return boolean whether that worked
function M.keep(root, tree)
  local listed = vim.system({ "git", "-C", root, "ls-tree", "-rtz", "--full-tree", tree }, { env = with_objects() }):wait()
  if listed.code ~= 0 then
    return false
  end
  local shas, size, files = { [tree] = true }, 0, {}
  for sha in listed.stdout:gmatch("%d+ %a+ (%x+)\t[^%z]*%z") do
    shas[sha] = true
  end
  for path, kind in vim.fs.dir(objects, { depth = 2 }) do
    if kind == "file" and shas[(path:gsub("/", ""))] then
      size = size + vim.uv.fs_stat(objects .. "/" .. path).size
      table.insert(files, path)
    end
  end
  local folder = kept_folder(tree)
  local all = vim.fs.dirname(folder)
  if size > KEEP_BYTES then
    return false
  elseif #files > 0 then
    vim.fn.mkdir(all, "p", tonumber("700", 8)) -- it is the user's code
    vim.fn.mkdir(folder, "p", tonumber("700", 8))
    for _, path in ipairs(files) do
      vim.fn.mkdir(vim.fs.dirname(folder .. "/" .. path), "p")
      if not vim.uv.fs_stat(folder .. "/" .. path) and not vim.uv.fs_copyfile(objects .. "/" .. path, folder .. "/" .. path) then
        vim.fs.rm(folder, { recursive = true, force = true })
        return false
      end
    end
    local now = os.time()
    vim.uv.fs_utime(folder, now, now)
    local folders = vim.tbl_map(function(name)
      return { path = all .. "/" .. name, at = name == tree and math.huge or vim.uv.fs_stat(all .. "/" .. name).mtime.sec }
    end, vim.fn.readdir(all))
    table.sort(folders, function(a, b)
      return a.at > b.at
    end)
    for i = KEEP + 1, #folders do
      vim.fs.rm(folders[i].path, { recursive = true, force = true })
    end
  end
  return M.whole(root, tree)
end

---Makes sure both commits are here; downloads the merge request's commits if not.
---@param forge table see forge.lua
function M.ensure(repo, forge, iid, shas, cb)
  local function missing(done)
    local input = table.concat(shas, "\n") .. "\n"
    git(repo.root, { "cat-file", "--batch-check" }, function(err, out)
      done(err, out:find(" missing", 1, true) ~= nil)
    end, input)
  end
  missing(function(err, is_missing)
    if err or not is_missing then
      return cb(err)
    end
    local fetch = { "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--refmap=", repo.remote }
    git(repo.root, vim.list_extend(fetch, { forge.ref:format(iid) }), function(fetch_err)
      if fetch_err then
        return cb(fetch_err)
      end
      missing(function(err2, still)
        cb(err2 or still and "The commits of this " .. forge.what .. " could not be downloaded" or nil)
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

---What a commit has that `base` did not have when it split off
function M.diff_since_split(repo, base, head, cb)
  git(repo, { "merge-base", base, head }, function(err, out)
    if err then
      return cb(err)
    end
    M.diff(repo, vim.trim(out), head, cb)
  end)
end

---@return string[]? lines of a file in a commit, nil if that is not here
function M.lines(repo, sha, path)
  local result = vim.system({ "git", "-C", repo, "show", sha .. ":" .. path }):wait()
  return result.code == 0 and diff.lines(result.stdout) or nil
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
---@param name string what worktrunk calls it: "mr:5"
---@param branch string? its branch
---@param cb fun(err: string?, path: string?, head: string?, is_new: boolean?)
function M.worktree(repo, name, sha, branch, cb)
  git(repo, { "worktree", "list", "--porcelain" }, function(err, out)
    if err then
      return cb(err)
    end
    local path, on_branch, gone
    for _, line in ipairs(diff.lines(out)) do
      local new = line:match("^worktree (.+)$")
      path, on_branch = new or path, not new and on_branch
      if branch and line == "branch refs/heads/" .. branch then
        on_branch = true
      elseif on_branch and vim.startswith(line, "prunable") and vim.fn.isdirectory(path) == 0 then -- not said of locked ones
        gone = path
      end
      if line == "HEAD " .. sha and vim.fn.isdirectory(path) == 1 then
        return cb(nil, path, sha)
      end
    end
    if vim.fn.executable("wt") == 0 then
      return cb("worktrunk (`wt`) is needed to create the folder, and is not installed")
    end
    if gone then -- its folder was deleted, but git still has the branch checked out there, and wt gives up. Only forgets that
      return git(repo, { "worktree", "remove", gone }, function(remove_err)
        if remove_err then
          return cb(remove_err)
        end
        M.worktree(repo, name, sha, branch, cb)
      end)
    end
    -- no hooks: they may need a yes, which nobody can give here, and a review only reads the code
    run({ "wt", "-C", repo, "switch", name, "--no-cd", "--no-hooks", "--format", "json" }, {}, function(wt_err, json)
      -- wt reports a folder it made even when a later step failed
      local ok, result = pcall(vim.json.decode, json)
      if not ok or type(result) ~= "table" or not result.path then
        return cb(wt_err or "wt gave no folder")
      end
      git(result.path, { "rev-parse", "HEAD" }, function(head_err, head)
        cb(head_err, result.path, vim.trim(head), result.action == "created")
        if wt_err then
          vim.notify("wt: " .. wt_err, vim.log.levels.WARN)
        end
      end)
    end)
  end)
end

---Moves a folder and the branch in it to another commit, but only if nothing can get lost by that: all in there is
---committed, and was pushed at some time.
---@param repo table see M.repo
---@param sha string has to be there already, see M.ensure
---@param branch string? the one of the merge request
---@param cb fun(why: string?) why it stays as it is
function M.update_folder(repo, path, sha, branch, cb)
  if not line(path, "symbolic-ref", "--quiet", "HEAD") then
    return cb("no branch is checked out there, maybe a rebase is running")
  end
  git(path, { "status", "--porcelain", "--untracked-files=normal" }, function(err, changes)
    if err or changes ~= "" then
      return cb(err or "it has changes that are not committed")
    end
    -- After a rebase the old commits are in no branch anymore, but git remembers what was pushed and fetched
    local remote = ("refs/remotes/%s/%s"):format(repo.remote, branch or "")
    git(path, { "log", "--walk-reflogs", "--format=%H", remote, "--" }, function(none, pushed)
      local count = { "rev-list", "--count", "HEAD", "--not", sha, "--remotes" }
      git(path, vim.list_extend(count, none and {} or vim.split(pushed, "\n", { trimempty = true })), function(count_err, new)
        new = tonumber(new)
        if count_err or new ~= 0 then
          return cb(count_err or ("%d commit%s in it %s never pushed"):format(new, new == 1 and "" or "s", new == 1 and "was" or "were"))
        end
        git(path, { "reset", "--quiet", "--keep", sha }, cb) -- --keep: stops if something was changed meanwhile
      end)
    end)
  end)
end

return M
