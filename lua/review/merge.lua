-- What still keeps a merge request from being merged, for the lines above the file list.
local M = {}

-- GitLab names only the first problem it finds. Those not here have a line of their own below, or their name is shown.
local STATUS = {
  not_approved = "approval missing",
  requested_changes = "changes requested",
  need_rebase = "needs a rebase",
  ci_must_pass = "pipeline must pass",
  ci_still_running = "pipeline running",
  merge_request_blocked = "blocked by another one",
}
local OWN_LINE = { mergeable = true, draft_status = true, conflict = true, discussions_not_resolved = true, not_open = true }
local CHECKING = { unchecked = true, checking = true, preparing = true, approvals_syncing = true }
local PIPELINE = {
  failed = { "✗ pipeline failed", "ReviewRed" },
  canceled = { "✗ pipeline canceled", "ReviewRed" },
  running = { "● pipeline running", "ReviewYellow" },
  pending = { "● pipeline running", "ReviewYellow" },
  created = { "● pipeline running", "ReviewYellow" },
  checks_failed = { "✗ checks failed", "ReviewRed" }, -- of GitHub, like the next one
  checks_running = { "● checks running", "ReviewYellow" },
}

---GitLab or GitHub looks at it in the background after it was asked
function M.is_checking(state)
  return state.state == "opened" and CHECKING[state.status] == true
end

---@param state { state: string, draft: boolean, conflicts: boolean, status: string?, pipeline: string?, by: string? }
---@param open integer open threads
---@return { [1]: string, [2]: string }[] text and highlight group
function M.lines(state, open)
  if state.state ~= "opened" then
    return { { "◌ " .. state.state, "ReviewMuted" } } -- merged, closed
  end
  local out = {}
  local function add(text, group)
    out[#out + 1] = { text, group or "ReviewYellow" }
  end
  if state.draft then
    add("◌ draft", "ReviewMuted")
  end
  if state.conflicts then
    add("✗ conflicts", "ReviewRed")
  end
  local pipeline, status = PIPELINE[state.pipeline], state.status
  if pipeline then
    add(pipeline[1], pipeline[2])
  end
  if CHECKING[status] then
    add(("◌ %s is checking…"):format(state.by or "GitLab"), "ReviewMuted")
  elseif status and not OWN_LINE[status] and not (pipeline and vim.startswith(status, "ci_")) then
    add("● " .. (STATUS[status] or status:gsub("_", " ")))
  end
  if open > 0 then
    add(("◆ %d thread%s"):format(open, open == 1 and "" or "s"))
  end
  return #out > 0 and out or { { "✓ ready", "ReviewGreen" } }
end

---@return boolean
---@return { [1]: string, [2]: string }[] lines why not
function M.is_ready(state, open)
  local lines = M.lines(state, open)
  return state.status == "mergeable" and #lines == 1 and lines[1][2] == "ReviewGreen", lines
end

return M
