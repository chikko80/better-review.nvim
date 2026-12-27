-- The projects of `:Review all`: those that are open in Rex, and those in `vim.g.review_projects`.
local git = require("better-review.git")
local rex = require("better-review.rex")
local M = {}

---@param cb fun(err: string?, repos: table[]) each project once: in the order of the tabs, then in that of the setting
function M.find(cb)
  local function finish(err, folders)
    local repos, seen = {}, {}
    for _, folder in ipairs(vim.list_extend(folders, vim.tbl_map(vim.fs.normalize, vim.g.review_projects or {}))) do
      if not seen[folder] then
        seen[folder] = true
        local repo = vim.fn.isdirectory(folder) == 1 and git.repo(folder)
        if repo and not vim.iter(repos):any(function(other) return git.is_same(repo, other) end) then
          repo.root = git.main_checkout(repo.root)
          table.insert(repos, repo)
        end
      end
    end
    cb(err, repos)
  end
  if not rex.is_here() then
    return finish(nil, {})
  end
  rex.tabs(function(err, tabs)
    local folders = {}
    for _, tab in ipairs(tabs) do
      if vim.g.review_rex_tabs ~= "nvim" or tab.name == "nvim" then
        table.insert(folders, tab.cwd)
      end
    end
    finish(err, folders)
  end)
end

return M
