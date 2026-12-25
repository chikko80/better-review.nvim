vim.api.nvim_create_user_command("Review", function(args)
  require("review").command(args.args)
end, { nargs = "?", desc = "Review a GitLab merge request: pick one, or give a number or link" })
