-- The projects of `:Review all`: those in `vim.g.review_projects`, and those that are open in Rex.
local git = require("review.git")
local rex = require("review.rex")
local M = {}

---@param cb fun(err: string?, repos: table[]) each project once, sorted by name
function M.find(cb)
  local function finish(err, folders)
    local repos, seen = {}, {}
    for _, folder in ipairs(vim.list_extend(vim.tbl_map(vim.fs.normalize, vim.g.review_projects or {}), folders)) do
      if not seen[folder] then
        seen[folder] = true
        local repo = vim.fn.isdirectory(folder) == 1 and git.repo(folder)
        if repo and not vim.iter(repos):any(function(other) return git.is_same(repo, other) end) then
          repo.root = git.main_checkout(repo.root)
          table.insert(repos, repo)
        end
      end
    end
    table.sort(repos, function(a, b)
      return vim.fs.basename(a.path):lower() .. a.path < vim.fs.basename(b.path):lower() .. b.path
    end)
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
