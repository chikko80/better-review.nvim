-- A floating window over the review, for code in files that the merge request does not change.
-- It shows a copy of the file: that has its own keys, cannot be edited, and is in no list of files.
local api = vim.api
local keys = require("better-review.keys")
local Peek = {}
Peek.__index = Peek

local M = {}

---@class review.Spot
---@field path string
---@field line integer 1-based
---@field col integer 0-based, bytes
---@field lines string[] the whole file
---@field client integer? the language server that found it

---@param actions { title: fun(path: string): string; definition: fun(peek: table); edit: fun(spot: review.Spot) }
function M.new(actions)
  local self = setmetatable({ spots = {}, actions = actions }, Peek)
  self.buf = api.nvim_create_buf(false, true)
  vim.bo[self.buf].bufhidden, vim.bo[self.buf].modifiable = "wipe", false
  local width, height = math.floor(vim.o.columns * 0.95), math.floor(vim.o.lines * 0.9)
  self.win = api.nvim_open_win(self.buf, true, {
    relative = "editor", width = width, height = height, border = "rounded", style = "minimal",
    row = math.floor((vim.o.lines - height) / 2) - 1, col = math.floor((vim.o.columns - width) / 2),
    footer = (" %s definition · %s back · Enter open as a file · %s close "):format(keys.show("definition"), keys.show("back"), keys.show("close")), footer_pos = "right",
  })
  vim.wo[self.win][0].number, vim.wo[self.win][0].cursorline, vim.wo[self.win][0].wrap = true, true, false
  local function key(lhs, action)
    vim.keymap.set("n", lhs, action, { buffer = self.buf, nowait = true })
  end
  keys.closes(self.buf, { "close" })
  for _, lhs in ipairs(keys.of("definition")) do
    key(lhs, function() actions.definition(self) end)
  end
  for _, lhs in ipairs(keys.of("back")) do
    key(lhs, function() self:back() end)
  end
  key("<CR>", function()
    local spot = self:spot()
    self:close()
    actions.edit(spot)
  end)
  api.nvim_create_autocmd("WinLeave", {
    buffer = self.buf,
    callback = function()
      vim.schedule(function() -- a list to pick from is a floating window too: then it stays
        if api.nvim_win_get_config(0).relative == "" then
          self:close()
        end
      end)
    end,
  })
  return self
end

function Peek:is_open()
  return api.nvim_win_is_valid(self.win)
end

function Peek:close()
  if self:is_open() then
    api.nvim_win_close(self.win, true)
  end
end

---Where the cursor is
---@return review.Spot
function Peek:spot()
  local spot = self.spots[#self.spots]
  spot.line, spot.col = unpack(api.nvim_win_get_cursor(self.win))
  return spot
end

function Peek:draw()
  local spot, buf = self.spots[#self.spots], self.buf
  vim.treesitter.stop(buf)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, spot.lines)
  vim.bo[buf].modifiable = false
  local filetype = vim.filetype.match({ filename = spot.path, contents = spot.lines })
  pcall(vim.treesitter.start, buf, filetype and vim.treesitter.language.get_lang(filetype)) -- no parser: no colors
  api.nvim_win_set_config(self.win, { title = " " .. self.actions.title(spot.path) .. " " })
  api.nvim_win_set_cursor(self.win, { spot.line, spot.col })
  api.nvim_win_call(self.win, function()
    vim.cmd("normal! zz")
  end)
end

---@param spot review.Spot
function Peek:show(spot)
  if #self.spots > 0 then
    self:spot() -- to come back to
  end
  table.insert(self.spots, spot)
  self:draw()
end

function Peek:back()
  table.remove(self.spots)
  if #self.spots == 0 then
    return self:close()
  end
  self:draw()
end

return M
