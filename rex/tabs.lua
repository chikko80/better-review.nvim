-- Run by `rex do`: the program in each pane of this session. One line each: block, window, pid, name, folder
for _, block in ipairs(rex.session.list_blocks({}).blocks) do
  local process = rex.block.call("com.superlogical.terminal", "process", { block_id = block.block_id })
  local program = process and process.foreground
  if block.window_id and program and program.cwd then
    print(table.concat({ block.block_id, block.window_id, tostring(program.pid), program.name or "", program.cwd }, "\t"))
  end
end
