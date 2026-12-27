-- Where a project is. gitlab.lua and github.lua have the same functions, and the words for what they talk about.

---@param repo { host: string? }? none for local changes: nothing is asked then
return function(repo)
  local host = repo and repo.host or ""
  local github = vim.startswith(host, "github.") or vim.endswith(host, ".ghe.com")
  return require(github and "better-review.github" or "better-review.gitlab")
end
