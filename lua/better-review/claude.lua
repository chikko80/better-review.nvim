-- Runs Claude Code for one answer. It can only read, and only in the folder of the review.
local M = {}
local MAX = 200000 -- characters of changes in one question

---@param file table
---@return string
function M.changes(file)
  return vim.text.diff(table.concat(file.old_lines, "\n") .. "\n", table.concat(file.new_lines, "\n") .. "\n") --[[@as string]]
end

---The parts of a question with the description and the changes of these files
---@param files table[]
---@param description string?
---@return string[]
function M.about(files, description)
  local out = {}
  if (description or "") ~= "" then
    table.insert(out, "Its description:\n\n" .. description)
  end
  local size, left_out = 0, {}
  for _, file in ipairs(files) do
    local name = file.path .. (file.old_path and file.old_path ~= file.path and " (before: " .. file.old_path .. ")" or "")
    local diff = not file.binary and not require("better-review.diff").is_generated(file) and M.changes(file)
    if diff and size + #diff <= MAX then
      size = size + #diff
      table.insert(out, ("Changes of %s:\n\n```diff\n%s```"):format(name, diff))
    else
      table.insert(left_out, "- " .. name)
    end
  end
  if #left_out > 0 then
    table.insert(out, "Also changed, but too long, generated or no text, so not shown here:\n\n" .. table.concat(left_out, "\n"))
  end
  return out
end

---@param folder string
---@param prompt string
---@param schema table? JSON schema: the answer is a table like that, not text
---@param cb fun(err: string?, answer: string|table|nil, session: string?)
---@param chat { session: string? }? the answer can be asked about again: with its `session`, which `cb` gets
---@return vim.SystemObj? process nil if it could not be started, `cb` is told
function M.run(folder, prompt, schema, cb, chat)
  -- The folder may be somebody else's code: none of its settings and hooks are used (--safe-mode), and nothing outside is read (--restricted)
  local cmd = { "claude", "-p", "--safe-mode", "--restricted", "--tools", "Read,Grep,Glob", "--strict-mcp-config", "--permission-mode", "dontAsk" }
  vim.list_extend(cmd, not chat and { "--no-session-persistence" } or chat.session and { "--resume", chat.session } or {})
  for name, value in pairs({ ["--model"] = vim.g.review_claude_model, ["--effort"] = vim.g.review_claude_effort }) do
    vim.list_extend(cmd, { name, value })
  end
  if schema then
    vim.list_extend(cmd, { "--output-format", "json", "--json-schema", vim.json.encode(schema) })
  elseif chat then
    vim.list_extend(cmd, { "--output-format", "json" })
  end
  local config = vim.g.review_claude_config
  local ok, process = pcall(vim.system, cmd, { cwd = folder, stdin = prompt, env = config and { CLAUDE_CONFIG_DIR = vim.fs.normalize(config) } or nil }, vim.schedule_wrap(function(result)
    local answer, problem = vim.trim(result.stdout or ""), vim.trim(result.stderr or "")
    local fine, data = pcall(vim.json.decode, answer, { luanil = { object = true, array = true } })
    data = (schema or chat) and fine and type(data) == "table" and data or nil
    if data and chat then
      local text = type(data.result) == "string" and vim.trim(data.result) or ""
      if data.is_error or text == "" then
        return cb(text ~= "" and text or "Claude gave no answer")
      end
      return cb(nil, text, data.session_id)
    end
    if data and (data.is_error or type(data.structured_output) ~= "table") then
      return cb(type(data.result) == "string" and data.result ~= "" and data.result or "Claude gave no list")
    elseif result.code ~= 0 or answer == "" or (schema or chat) and not data then
      return cb(problem ~= "" and problem or answer ~= "" and answer or ("claude failed (%d)"):format(result.code))
    end
    cb(nil, data and data.structured_output or answer)
  end))
  if not ok then
    return cb("`claude` could not be started. Is it installed?")
  end
  return process
end

return M
