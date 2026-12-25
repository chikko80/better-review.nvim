-- A small window to write a comment in. It stays in insert mode: Enter saves, Esc closes it.
local api = vim.api
local M = {}
local current ---@type integer? the open window

---@param opts { title: string, text: string?, enter: string?, save: fun(text: string) }
function M.open(opts)
  if current and api.nvim_win_is_valid(current) then -- not over a comment that is being written
    return vim.defer_fn(function()
      M.open(opts)
    end, 200)
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.text or "", "\n", { plain = true }))
  vim.bo[buf].filetype = "markdown"
  vim.b[buf].completion = false -- blink.cmp
  local width, height = math.min(90, vim.o.columns - 4), math.min(10, vim.o.lines - 6)
  local win = api.nvim_open_win(buf, true, {
    relative = "editor", width = width, height = height, border = "rounded", style = "minimal",
    row = math.floor((vim.o.lines - height) / 2) - 1, col = math.floor((vim.o.columns - width) / 2),
    title = " " .. opts.title .. " ", footer = (" Enter %s · Shift-Enter new line · Esc cancel "):format(opts.enter or "save"), footer_pos = "right",
  })
  current = win
  vim.wo[win][0].wrap, vim.wo[win][0].linebreak = true, true

  local function close()
    vim.cmd.stopinsert()
    api.nvim_win_close(win, true)
  end
  local function key(lhs, action)
    vim.keymap.set({ "n", "i" }, lhs, action, { buffer = buf, nowait = true })
  end
  key("<Esc>", close)
  key("<CR>", function()
    opts.save(vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))) -- an error keeps the window
    close()
  end)
  vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf })
  api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 })
  vim.cmd("startinsert!")
end

return M
