-- Tells how a change on GitLab or GitHub goes: one notification that says what is being done, and then how it went.
local M = {}

---@param id string the same one replaces the notification
---@param group string? highlight group of the frame, instead of the one of the level
---@param title string
---@param stay boolean? until it is replaced
local function show(id, message, level, group, title, stay)
  local snacks = rawget(_G, "Snacks")
  if snacks and snacks.config.notifier.enabled then -- directly: noice.nvim would make two out of it
    local opts = { id = id, title = title, hl = group and { title = group, icon = group, border = group, footer = group } }
    if stay then
      opts.timeout = false
    end
    snacks.notifier.notify(message, level, opts)
  else
    vim.notify(message, level)
  end
end

---@param doing string
---@param title string "GitLab"
---@return fun(message: string, level: integer?) finish
function M.start(doing, title)
  local id = "review-" .. vim.uv.hrtime()
  show(id, doing, vim.log.levels.INFO, "ReviewBlue", title, true)
  return function(message, level)
    show(id, message, level or vim.log.levels.INFO, not level and "ReviewGreen" or nil, title)
  end
end

return M
