-- How far the user is, for the overview: it does not know the files. Kept on disk as `open`: the commit, how many files
-- with real code are not reviewed, and how many others. So it can follow the setting "only real code" without the files.
local store = require("better-review.store")
local M = {}

---Up to which commit the user has reviewed
---@param head string the newest commit
---@return string? sha
function M.last(id, head)
  local reviewed, open = store.read(id, "reviewed").head, store.read(id, "open")
  local done = open.head and open.code + (vim.g.review_real_code == true and 0 or open.rest) == 0
  if open.head == head then
    return done and head or reviewed ~= head and reviewed or nil
  end
  return reviewed or done and open.head or nil
end

---@param code integer
---@param rest integer
function M.save(id, head, code, rest)
  store.write(id, "open", { head = head, code = code, rest = rest })
end

---Counts again what is left
---@param files table[] those on the screen
---@param has_code fun(file: table): boolean, boolean? whether it has real code, and whether all of that is reviewed
---@param all boolean whether nothing else is left when these are reviewed
---@param taken boolean? whether the user has just taken a mark away. Only then there can be more left than before: who has
---reviewed only the new commits each time has no marks on the whole files, and is done all the same.
function M.count(id, head, files, has_code, all, taken)
  if #files == 0 or not (all or taken) then
    return
  end
  local code, rest, any = 0, 0, false
  for _, file in ipairs(files) do
    local real, done = has_code(file)
    any = any or real
    if not file.reviewed or file.partly then
      local is_code = real and not done
      code, rest = code + (is_code and 1 or 0), rest + (is_code and 0 or 1)
    end
  end
  if not any then -- only tests or docs: those are what there is to review
    code, rest = rest, 0
  end
  local open = store.read(id, "open")
  if open.head ~= head then
    open = store.read(id, "reviewed").head == head and { code = 0, rest = 0 } or { code = math.huge, rest = math.huge }
  end
  if taken or code <= open.code and rest <= open.rest then
    M.save(id, head, code, rest)
  end
end

return M
