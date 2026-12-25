vim.api.nvim_create_user_command("Review", function(args)
  require("review").command(args.args)
end, { nargs = "?", desc = "Review a GitLab merge request: pick one, or give a number or link" })

local loads = 0
vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = vim.api.nvim_create_augroup("review.restart", {}),
  callback = function()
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
