-- nvim --clean --headless -l calls_main.lua <parser> <repo> <commit>: prints the functions, and the types and constants, as JSON; see calls.lua
local parser, repo, commit = arg[1], arg[2], arg[3]
vim.opt.rtp:prepend(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))))
vim.treesitter.language.add("rust", { path = parser })
local calls = require("better-review.calls")

local function git(args, stdin)
  local result = vim.system(vim.list_extend({ "git", "-C", repo }, args), { stdin = stdin }):wait()
  if result.code ~= 0 then
    io.stderr:write(result.stderr)
    os.exit(1)
  end
  return result.stdout
end

local shas, paths = {}, {}
for entry in vim.gsplit(git({ "ls-tree", "-r", "-z", commit }), "\0", { plain = true }) do
  local sha, path = entry:match("^%d+ blob (%x+)\t(.*%.rs)$")
  if sha then
    shas[#shas + 1], paths[#paths + 1] = sha, path
  end
end
local out, pos, all = git({ "cat-file", "--batch" }, table.concat(shas, "\n") .. "\n"), 1, {}
local fields, others = {}, {}
for i in ipairs(shas) do
  local stop = out:find("\n", pos, true)
  local size = tonumber(out:sub(pos, stop - 1):match(" (%d+)$"))
  local path, found, more = paths[i], nil, nil
  found, fields[path], more = calls.functions(out:sub(stop + 1, stop + size))
  for _, fn in ipairs(vim.list_extend(vim.list_slice(found), more)) do
    fn.path = path
    fn.test = fn.test or path:find("tests?/") ~= nil or path:find("testkit") ~= nil or path:find("tests?%.rs$") ~= nil
    table.insert(fn.kind and others or all, fn)
  end
  pos = stop + size + 2
end
io.stdout:write(vim.json.encode({ functions = calls.link(all, fields), others = others }))
