-- Pure functions for showing only some commits of a merge request.
--
-- Commits are listed newest first. `picked` is { first, last } in that list, always without gaps, or nil for all of them.
local M = {}

local function normal(first, last, count)
  if first > 1 or last < count then
    return { first, last }
  end
end

---Enter on a commit, or Space on selected ones (from either end)
function M.only(from, to, count)
  return normal(math.min(from, to), math.max(from, to), count)
end

---Space on a commit
---@return { [1]: integer, [2]: integer }? picked
function M.toggle(picked, i, count)
  if not picked then
    return normal(i, i, count)
  end
  local first, last = picked[1], picked[2]
  if i < first or i > last then
    return normal(math.min(first, i), math.max(last, i), count)
  elseif first == last then
    return nil -- none would show nothing
  elseif i == first then
    return { first + 1, last }
  end
  return { first, i - 1 } -- the older ones go too: there are no gaps
end

---The next single commit, from the oldest to the newest; after the last one comes all again
---@param by 1|-1 1 is newer
function M.step(picked, by, count)
  local i
  if by == 1 then
    i = (picked and picked[1] or count + 1) - 1
  else
    i = (picked and picked[2] or 0) + 1
  end
  if i >= 1 and i <= count then
    return normal(i, i, count)
  end
end

---The version that shows only the picked commits
---@param mr review.Mr
---@param commits { sha: string, parent: string }[]
function M.version(mr, commits, picked)
  if not picked then
    return mr
  end
  local base = commits[picked[2]].parent
  return { base = base, start = base, head = commits[picked[1]].sha, picked = picked }
end

---@return integer? where a commit is in the list
function M.index(commits, sha)
  for i, commit in ipairs(commits) do
    if commit.sha == sha then
      return i
    end
  end
end

---The same commits as before in a list with newer ones. If the newest was picked, the new ones are too.
---@param picked { [1]: integer, [2]: integer }?
---@param list { sha: string }[] the new list
---@param newest string the first one of the old list
---@return { [1]: integer, [2]: integer }? picked
---@return integer? count how many are new, nil if the old ones are gone (a rebase)
function M.keep(picked, list, newest)
  local at = M.index(list, newest)
  local count = at and at - 1
  if not picked or not at or picked[2] + count > #list then
    return nil, count
  end
  return M.only(picked[1] == 1 and 1 or picked[1] + count, picked[2] + count, #list), count
end

---The commits of local changes, so that what came after an agent was told can be shown alone. If not all was
---committed then, its commits have the user's changes in them too, so all that came after is one entry.
---@param list { sha: string, parent: string, short: string, title: string }[]
---@param mr { base: string, head: string } what is there now, and it is not the same
---@param told { base: string, commit: string, head: string } what was there then, see git.snapshot
---@return table[]? list nil if that cannot be told apart any more
---@return integer? seen where in the list that is what was there then
function M.since(list, mr, told)
  local at = M.index(list, told.head)
  if at or told.head == mr.base then
    return list, at
  end
  at = M.index(list, told.commit)
  if not at and told.base ~= mr.base then
    return nil
  end
  local out = {
    { sha = mr.head, parent = told.head, short = "new", title = "since you told an agent" },
    -- Its commit may be gone (amended): then there is one entry for all before
    { sha = told.head, parent = at and told.commit or mr.base, short = "old", title = "what was there before" .. (at and ", not committed" or "") },
  }
  return vim.list_extend(out, list, at or #list + 1), 2
end

---The newest commit the user has reviewed, after they did something while `shown` was on screen. With only some
---commits shown that needs those before them to be reviewed already: what was skipped would look reviewed too.
---@param reviewed string? the newest one until now
---@param shown table see M.version
---@return string? sha nil if it stays as it is
function M.reviewed(commits, reviewed, shown)
  local first = M.index(commits, shown.head)
  if not first then
    return
  end
  local last = shown.picked and first + shown.picked[2] - shown.picked[1] or #commits
  local before = M.index(commits, reviewed) or #commits + 1
  if first < before and last >= before - 1 then
    return shown.head
  end
end

---Where the lines of one text are in another one
---@param from string[]
---@param to string[]
---@return fun(line: integer): integer? nil if that line is not in there
function M.map(from, to)
  local function text(lines)
    return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
  end
  local hunks = vim.text.diff(text(from), text(to), { result_type = "indices" })
  return function(line)
    local ahead = 0
    for _, h in ipairs(hunks) do
      local start = h[2] == 0 and h[1] + 1 or h[1] -- for nothing it names the line before
      if line < start then
        break
      elseif line < start + h[2] then
        return nil
      end
      ahead = (h[4] == 0 and h[3] + 1 or h[3]) + h[4] - start - h[2]
    end
    return line + ahead
  end
end

local function find_file(files, path)
  return vim.iter(files):find(function(file)
    return file.path == path
  end)
end

---Notes in a new comment, written while only some commits are shown, where it is when all are shown
---@param draft table see drafts.lua
---@param file table the file it was written in
---@param full table[] the files of the whole merge request
---@param head string the newest commit
function M.note_place(draft, file, full, head)
  local lines = draft.side .. "_lines"
  local whole = find_file(full, draft.path)
  local map = whole and M.map(file[lines], whole[lines])
  local line, from = map and map(draft.line), map and map(draft.from)
  draft.part = { line = line, exact = not draft.first and line and from and line - from == draft.line - draft.from and head or nil }
end

---The threads that belong to the picked commits, on the lines they have there
---@param threads table[] placed for the whole merge request
---@param full table[] its files
---@param files table[] the files shown
---@param version table see M.version
---@return table[] threads
---@return integer elsewhere how many are left out
function M.place(threads, full, files, version)
  local out, elsewhere, maps = {}, 0, {}
  local function map_of(path, lines)
    local key = lines .. path
    if maps[key] == nil then
      local a, b = find_file(full, path), find_file(files, path)
      maps[key] = a and b and M.map(a[lines], b[lines]) or false
    end
    return maps[key]
  end
  for _, thread in ipairs(threads) do
    local side = thread.side or "new"
    local origin, sha = thread.origin or {}, side == "new" and "head" or "base"
    local line, from, first
    local draft, file = version.new and thread.notes and thread.notes[1].draft, thread.outdated and side == "new" and find_file(files, thread.path)
    -- Its line was changed since an agent was told about it: then that is on the left
    local gone = draft and draft.text and file and require("better-review.lsp").find_line(file.old_lines, origin.line, draft.text)
    if gone then
      line, from, side = gone, origin.from and gone + origin.from - origin.line, "old"
    elseif not thread.path or not thread.line then
      line = not thread.path or find_file(files, thread.path) ~= nil
    elseif origin[sha] == version[sha] then
      line, from = find_file(files, thread.path) and origin.line, origin.from
      first = origin.base == version.base and origin.head == version.head and origin.first or nil
    elseif not thread.outdated then
      local map = map_of(thread.path, side .. "_lines")
      line = map and map(thread.line)
      from = line and thread.from and map(thread.from)
    end
    if line then
      local copy = vim.tbl_extend("force", thread, { outdated = false, side = thread.side and side })
      copy.line, copy.from, copy.first = line ~= true and line or nil, from or nil, first
      out[#out + 1] = copy
    else
      elsewhere = elsewhere + 1
    end
  end
  return out, elsewhere
end

return M
