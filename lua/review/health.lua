-- :checkhealth review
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

  health.start("review.nvim: needed")
  if vim.fn.has("nvim-0.13") == 1 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.13 or newer is needed, this is " .. tostring(vim.version()))
  end
  program("git")
  if program("glab") then
    local ran, result = pcall(function()
      return vim.system({ "glab", "auth", "status" }, { timeout = 10000 }):wait()
    end)
    if ran and result.code == 0 then
      health.ok("`glab` is logged in")
    else
      health.warn("`glab` may not be logged in", { "Look at `glab auth status`", "Log in with `glab auth login`" })
    end
  end

  health.start("review.nvim: optional")
  program("wt", "go to definition only works if you have a worktree at the commit of the merge request (https://worktrunk.dev)")
  program("claude", "you cannot ask Claude about selected lines, or give comments to an agent")
  program("rex", "you cannot give comments to an agent, that needs the Rex terminal")
end

return M
