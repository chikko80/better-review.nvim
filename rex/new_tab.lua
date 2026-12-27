-- Run by `rex do`: a new tab of this session in the folder `cwd`, with `input` typed into its shell. Prints the session and its window
local tab, err = rex.session.new_window({
  layout = rex.layout.block({
    flavor = "com.superlogical.terminal.shell",
    options = { cwd = rex.args.cwd, initial_input = rex.args.input .. "\r" },
  }),
})
if tab == nil then
  error(err, 0)
end
print(rex.session_id, tab.window_id)
