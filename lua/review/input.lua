-- A small window to write a comment in.
local api = vim.api
local M = {}

---@param opts { title: string, text: string?, save: fun(text: string) }
function M.open(opts)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "acwrite", "wipe", false
  api.nvim_buf_set_name(buf, ("review://comment/%d"):format(buf))
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.text or "", "\n", { plain = true }))
  vim.bo[buf].filetype, vim.bo[buf].modified = "markdown", false
  vim.b[buf].completion = false -- blink.cmp
  local width, height = math.min(90, vim.o.columns - 4), math.min(10, vim.o.lines - 6)
  local win = api.nvim_open_win(buf, true, {
    relative = "editor", width = width, height = height, border = "rounded", style = "minimal",
    row = math.floor((vim.o.lines - height) / 2) - 1, col = math.floor((vim.o.columns - width) / 2),
    title = " " .. opts.title .. " ", footer = " Ctrl-s save · q cancel ", footer_pos = "right",
  })
  vim.wo[win][0].wrap, vim.wo[win][0].linebreak = true, true

  local function close()
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  local function save()
    local text = vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    opts.save(text) -- an error keeps the window, with the text in it
    vim.bo[buf].modified = false
  end
  api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      save()
      vim.schedule(close) -- later: `:wq` closes it itself
    end,
  })
  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    save()
    close()
  end, { buffer = buf })
  vim.keymap.set("n", "q", function()
    if not vim.bo[buf].modified or vim.fn.confirm("Throw away this text?", "&Yes\n&No", 2) == 1 then
      close()
    end
  end, { buffer = buf, nowait = true })
  api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 })
  vim.cmd("startinsert!")
end

return M
