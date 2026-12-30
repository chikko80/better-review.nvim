-- For an agent: writes comments on lines of a merge request or pull request, see skills/better-review-comments.
-- nvim --clean --headless -l comment.lua [--post] <number or link>, in a checkout of the project. The comments come from stdin, as JSON.
-- They stay on this computer; with --post they go to GitLab or GitHub instead. If one is wrong, none is written.
vim.opt.rtp:prepend(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local git, drafts, SIGN = require("better-review.git"), require("better-review.drafts"), require("better-review.agents").SIGN

local function fail(message)
  io.stderr:write(message .. "\n")
  os.exit(1)
end

---Waits for a function that calls back with an error and a result
local function get(fn, ...)
  local done, err, result
  local args = { ... }
  table.insert(args, function(e, r)
    done, err, result = true, e, r
  end)
  fn(unpack(args))
  if not vim.wait(120000, function() return done end, 20) then
    return "No answer after two minutes"
  end
  return err, result
end

local function must(fn, ...)
  local err, result = get(fn, ...)
  if err then
    fail(err)
  end
  return result
end

local post = arg[1] == "--post"
local iid, linked = git.parse_mr(arg[post and 2 or 1] or "")
if not iid then
  fail("Usage: nvim --clean --headless -l comment.lua [--post] <number or link of the merge request> <<'EOF'")
end
local repo = git.repo(vim.uv.cwd())
if not repo then
  fail("This folder is not a checkout with a remote")
elseif linked and not git.is_same(linked, repo) then
  fail(("The link is of %s, but this folder is a checkout of %s"):format(linked.path, repo.path))
end
local ok, list = pcall(vim.json.decode, io.read("*a"), { luanil = { object = true } })
if not ok or not vim.islist(list) or #list == 0 then
  fail('Stdin has to be a JSON list: [{ "path": "src/a.lua", "line": 12, "code": "what line 12 says", "body": "the comment" }]')
end

local forge = require("better-review.forge")(repo)
local mr = must(forge.mr, repo, iid)
must(git.ensure, repo, forge, iid, { mr.base, mr.head })
local files = must(git.diff, repo.root, mr.base, mr.head)

---@return string? err
---@return table? draft
local function read(one)
  if type(one) ~= "table" or type(one.body) ~= "string" or vim.trim(one.body) == "" then
    return "it has no body"
  elseif not one.path then
    if one.line then
      return "it has a line, but no path"
    end
    return nil, {}
  end
  local file = vim.iter(files):find(function(f)
    return f.path == one.path
  end)
  if not file then
    return ("%s is not changed in this %s"):format(one.path, forge.what)
  elseif not one.line then
    return nil, drafts.new({ file = file }, mr)
  end
  local side, line, from = one.side or "new", one.line, one.from or one.line
  if side ~= "new" and side ~= "old" then
    return 'side has to be "new" or "old"'
  end
  local function is_line(n)
    return type(n) == "number" and n % 1 == 0
  end
  local shown = is_line(line) and is_line(from) and from <= line and vim.iter(file.hunks):any(function(hunk)
    return from >= hunk[side] and line < hunk[side] + hunk[side .. "_n"]
  end)
  if not shown then
    return ("%s:%s (%s side) is not in one block of the diff"):format(one.path, from == line and line or from .. "-" .. line, side)
  end
  local text = vim.trim(file[side .. "_lines"][line])
  if type(one.code) ~= "string" or vim.trim(one.code) ~= text then
    return ("code is not what %s:%d (%s side) says: %s"):format(one.path, line, side, text)
  end
  return nil, drafts.new({ file = file, side = side, line = line, from = from }, mr)
end

local ready, wrong = {}, {}
for i, one in ipairs(list) do
  local err, draft = read(one)
  if err then
    table.insert(wrong, ("Comment %d: %s"):format(i, err))
  else
    draft.body = vim.trim(one.body)
    table.insert(ready, draft)
  end
end
if #wrong > 0 then
  fail(table.concat(wrong, "\n") .. "\nNothing was written")
end

for i, draft in ipairs(ready) do
  if post then
    local body = vim.startswith(draft.body, SIGN) and draft.body or SIGN .. draft.body
    local err = get(forge.send, repo, iid, { body = body, position = draft.path and drafts.position(draft, files, mr) or nil })
    if err then
      fail(("%s did not take comment %d: %s\nPosted before that: %d. Do not send those again"):format(forge.name, i, err, i - 1))
    end
  else
    drafts.save(("%s/%s!%d"):format(repo.host, repo.path, iid), vim.tbl_extend("error", draft, {
      id = drafts.new_id(), agent = true, at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }))
  end
end
print(("%d comment%s %s"):format(#ready, #ready == 1 and "" or "s", post and "posted to " .. forge.name or "written, only on this computer"))
