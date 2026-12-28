-- :checkhealth better-review
local M = {}

function M.check()
  local health = vim.health
  ---@param without string? what does not work then; nothing works without the others
  local function program(name, without)
    if vim.fn.executable(name) == 1 then
      health.ok(("`%s` is installed"):format(name))
      return true
    elseif without then
      health.info(("`%s` is not installed: %s"):format(name, without))
    else
      health.error(("`%s` is not installed"):format(name))
    end
  end

  local function login(cli, repo)
    local cmd = vim.list_extend({ cli, "auth", "status" }, repo and { "--hostname", repo.host } or {})
    local ran, result = pcall(function()
      return vim.system(cmd, { timeout = 10000 }):wait()
    end)
    if ran and result.code == 0 then
      health.ok(("`%s` is logged in"):format(cli))
    else
      health.warn(("`%s` may not be logged in"):format(cli), { ("Look at `%s auth status`"):format(cli), ("Log in with `%s auth login`"):format(cli) })
    end
  end

  health.start("better-review.nvim: needed")
  if vim.fn.has("nvim-0.13") == 1 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.13 or newer is needed, this is " .. tostring(vim.version()))
  end
  program("git")
  -- Only what this project needs; outside of one, any of the two will do
  local repo = require("better-review.git").repo(vim.fn.getcwd())
  local clis = { repo and require("better-review.forge")(repo).cli }
  if not repo then
    clis = vim.tbl_filter(function(name) return vim.fn.executable(name) == 1 end, { "glab", "gh" })
    if #clis == 0 then
      health.error("Neither `glab` (for GitLab) nor `gh` (for GitHub) is installed")
    end
  end
  for _, cli in ipairs(clis) do
    if program(cli) then
      login(cli, repo)
    end
  end

  health.start("better-review.nvim: optional")
  program("wt", "go to definition only works if you have a worktree at the commit of the merge or pull request (https://worktrunk.dev)")
  program("claude", "you cannot ask Claude about selected lines, let it sort the files into chapters, or give comments to an agent")
  program("rex", "you cannot give comments to an agent, that needs the Rex terminal")
end

return M
