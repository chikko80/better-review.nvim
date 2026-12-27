-- For an agent: answers a comment that is only on this computer. The answer comes from stdin.
-- nvim --clean --headless -l answer.lua <file with the comments> <id of the comment>
local here = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2)))
vim.opt.rtp:prepend(here)
local file, id = arg[1], arg[2]
local function fail(message)
  io.stderr:write(message .. "\n")
  os.exit(1)
end
if not (file and id) or not vim.uv.fs_stat(file) then
  fail("Usage: nvim --clean --headless -l answer.lua <file with the comments> <id of the comment> <<'EOF'")
end
local body = vim.trim(io.read("*a"))
if body == "" then
  fail("The answer is empty")
end
if not require("better-review.drafts").answer(file, id, body) then
  fail("There is no comment " .. id .. " any more")
end
print("Answered")
