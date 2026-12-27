-- Stacks: open merge requests that build on each other. Each goes into the branch of the one below it.
local M = {}

---@class review.Stack
---@field name string
---@field tag string? what all titles have in [ ]
---@field mrs table[] in the order to review them, what the others build on comes first

---@class review.Place
---@field stack review.Stack
---@field at integer
---@field below table? the merge request it builds on
---@field depth integer how often several built on the same one on the way up to it

---What all titles have in [ ]
local function tag_of(mrs)
  for tag in mrs[1].title:gmatch("%[([^%]]+)%]") do
    if vim.iter(mrs):all(function(mr) return mr.title:find("[" .. tag .. "]", 1, true) ~= nil end) then
      return tag
    end
  end
end

---@param mrs table[] the open ones of one project, see forge.open_mrs
---@return table<integer, review.Place> by number, without those that are alone
function M.of(mrs)
  mrs = vim.list_slice(mrs)
  table.sort(mrs, function(a, b) return a.iid < b.iid end)
  local by_branch, above, places = {}, {}, {}
  for _, mr in ipairs(mrs) do
    if mr.source and not by_branch[mr.source] then
      by_branch[mr.source], above[mr] = mr, {}
    end
  end
  for _, mr in ipairs(mrs) do
    local below = by_branch[mr.target]
    if below then
      table.insert(above[below], mr)
    end
  end
  local function add(stack, mr, below, depth)
    table.insert(stack.mrs, mr)
    places[mr.iid] = { stack = stack, at = #stack.mrs, below = below, depth = depth }
    local next_ones = above[mr] or {}
    for _, other in ipairs(next_ones) do
      add(stack, other, mr, depth + (#next_ones > 1 and 1 or 0))
    end
  end
  for _, mr in ipairs(mrs) do
    if above[mr] and #above[mr] > 0 and not by_branch[mr.target] then
      local stack = { mrs = {} }
      add(stack, mr, nil, 0)
      stack.tag = tag_of(stack.mrs)
      stack.name = stack.tag or vim.fs.basename(mr.source) -- GitLab and GitHub have no name for a stack
    end
  end
  return places
end

return M
