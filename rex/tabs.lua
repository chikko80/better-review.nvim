-- Run by `rex do`: the program in each pane of this session, in the order of the tabs. One line each: block, window, pid, name, folder
-- (rex.session.list_blocks has them in another order)
for _, window in ipairs(rex.session.view({}).windows or {}) do
  for _, layer in ipairs(window.layers or {}) do
    for _, block in ipairs(layer.blocks or {}) do
      local process = rex.block.call("com.superlogical.terminal", "process", { block_id = block.block_id })
      local program = process and process.foreground
      if program and program.cwd then
        print(table.concat({ block.block_id, window.window_id, tostring(program.pid), program.name or "", program.cwd }, "\t"))
      end
    end
  end
end
