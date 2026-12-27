if vim.fn.has("nvim-0.13") == 0 then -- 0.12 crashes while it draws a review
  vim.api.nvim_create_user_command("Review", function()
    vim.notify("better-review.nvim needs Neovim 0.13 or newer, this is " .. tostring(vim.version()), vim.log.levels.ERROR)
  end, { nargs = "?" })
  return
end

local at_start ---@type string? nvim was started with this :Review
vim.api.nvim_create_user_command("Review", function(args)
  if vim.v.vim_did_enter == 0 and not args.bang then
    at_start = args.args
    -- shortcut: a session loaded later than that is not part of the start. Raise it if a config loads its session later
    vim.defer_fn(function() at_start = nil end, 3000)
  end
  require("better-review").command(args.args, args.bang)
end, { nargs = "?", bang = true, desc = "Review a merge request on GitLab or a pull request on GitHub: the list, or give a number or link; `all` is the list of all projects (with ! nvim closes with it); or `local` changes; `files` goes to one of the open review" })

local loads = 0
vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = vim.api.nvim_create_augroup("better-review.restart", {}),
  callback = function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.startswith(vim.api.nvim_buf_get_name(buf), "review://") and vim.bo[buf].buftype == "" then
        vim.api.nvim_buf_delete(buf, { force = true }) -- the session only knows the name of the review
      end
    end
    if vim.g.ReviewOverview then
      local all = vim.g.ReviewOverview == 2
      vim.g.ReviewOverview = nil
      require("better-review").command(all and "all" or "")
    end
    if at_start then -- the session has just closed it
      local arg = at_start
      at_start = nil
      vim.schedule(function() -- only then the plugin knows that it is closed
        require("better-review").command(arg)
      end)
    end
    -- Not after a normal start: a session of last week may have a review in it
    if vim.v.startreason == "restart" and vim.g.ReviewOpen then
      require("better-review").close_empty_tabs() -- now, or a config opens its sidebar in there
      loads = loads + 1
      local this = loads
      -- Later, and once: a config may load a session of its own (which closes all tabs) and open a sidebar
      vim.defer_fn(function()
        if this == loads then
          require("better-review").reopen()
        end
      end, 200)
    end
  end,
})
