-- Runs a program without blocking; the callback may use the whole nvim API.
---@param cmd string[]
---@param opts vim.SystemOpts
---@param cb fun(err: string?, stdout: string)
return function(cmd, opts, cb)
  local ok, err = pcall(vim.system, cmd, opts, function(result)
    vim.schedule(function()
      local failed = result.code ~= 0 or result.signal ~= 0
      local message = vim.trim(result.stderr or "")
      if message == "" then
        message = ("%s failed (%d)"):format(cmd[1], result.code)
      end
      cb(failed and message or nil, result.stdout or "")
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb(vim.fn.executable(cmd[1]) == 0 and ("`%s` is not installed"):format(cmd[1]) or tostring(err), "")
    end)
  end
end
