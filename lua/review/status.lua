-- Tells how a change on GitLab goes: one notification that says what is being done, and then how it went.
local M = {}

---@param id string the same one replaces the notification
---@param group string? highlight group of the frame, instead of the one of the level
---@param title string
---@param stay boolean? until it is replaced
local function show(on, id, message, level, group, title, stay)
  local snacks = on and rawget(_G, "Snacks")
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
---@param always boolean? also if `vim.g.review_notify` is false
---@param title string? "GitLab"
---@return fun(message: string, level: integer?, always: boolean?) finish errors and warnings are shown in any case
function M.start(doing, always, title)
  title = title or "GitLab"
  local on, id = vim.g.review_notify ~= false, "review-" .. vim.uv.hrtime()
  if on or always then
    show(on, id, doing, vim.log.levels.INFO, "ReviewBlue", title, true)
  end
  return function(message, level, always_too)
    if on or level or always_too then
      show(on, id, message, level or vim.log.levels.INFO, not level and "ReviewGreen" or nil, title)
    end
  end
end

return M
