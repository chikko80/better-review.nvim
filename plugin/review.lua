if vim.fn.has("nvim-0.13") == 0 then -- 0.12 crashes while it draws a review
  vim.api.nvim_create_user_command("Review", function()
    vim.notify("review.nvim needs Neovim 0.13 or newer, this is " .. tostring(vim.version()), vim.log.levels.ERROR)
  end, { nargs = "?" })
  return
end

vim.api.nvim_create_user_command("Review", function(args)
  require("review").command(args.args)
end, { nargs = "?", desc = "Review a merge request on GitLab or a pull request on GitHub: the list, or give a number or link; or `local` changes; `files` goes to one of the open review" })

local loads = 0
vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = vim.api.nvim_create_augroup("review.restart", {}),
  callback = function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.startswith(vim.api.nvim_buf_get_name(buf), "review://") and vim.bo[buf].buftype == "" then
        vim.api.nvim_buf_delete(buf, { force = true }) -- the session only knows the name of the review
      end
    end
    if vim.g.ReviewOverview == 1 then
      vim.g.ReviewOverview = nil
      require("review").command("")
    end
    -- Not after a normal start: a session of last week may have a review in it
    if vim.v.startreason == "restart" and vim.g.ReviewOpen then
      require("review").close_empty_tabs() -- now, or a config opens its sidebar in there
      loads = loads + 1
      local this = loads
      -- Later, and once: a config may load a session of its own (which closes all tabs) and open a sidebar
      vim.defer_fn(function()
        if this == loads then
          require("review").reopen()
        end
      end, 200)
    end
  end,
})
