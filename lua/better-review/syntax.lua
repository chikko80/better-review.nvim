-- Treesitter colors for file contents that are in no buffer. Parsed in the background, in blocks of lines.
local M = {}
local BLOCK = 200

---@return vim.treesitter.LanguageTree? parser nil: there is none for this kind of file
---@return string? source
function M.parser_for(path, lines)
  local filetype = vim.filetype.match({ filename = path, contents = lines })
  local lang = filetype and vim.treesitter.language.get_lang(filetype)
  if lang and vim.treesitter.language.add(lang) then
    local source = table.concat(lines, "\n") .. "\n"
    return vim.treesitter.get_string_parser(source, lang), source
  end
end

---Colors of the lines [first, last) (0-based): line -> { from, to, group, priority }[]
local function collect(parser, source, lines, first, last)
  local out = {}
  parser:for_each_tree(function(tree, ltree)
    local root = tree:root()
    local query = vim.treesitter.query.get(ltree:lang(), "highlights")
    local root_first, _, root_last = root:range()
    if not query or root_first >= last or root_last < first then
      return
    end
    for id, node, metadata in query:iter_captures(root, source, first, last) do
      local name = query.captures[id]
      if not (name:find("^_") or name == "spell" or name == "nospell" or name == "conceal") then
        local range = vim.treesitter.get_range(node, source, metadata[id])
        local group = ("@%s.%s"):format(name, ltree:lang())
        local priority = tonumber(metadata.priority or metadata[id] and metadata[id].priority) or 100
        for line = math.max(range[1], first), math.min(range[4], last - 1) do
          local from = line == range[1] and range[2] or 0
          local to = line == range[4] and range[5] or #(lines[line + 1] or "")
          if to > from then
            out[line] = out[line] or {}
            table.insert(out[line], { from, to, group, priority })
          end
        end
      end
    end
  end)
  return out
end

---Colors of one line, or nil while they are being worked out; `ready` is called once they are.
---@param file table caches the parser and the colors
---@param side "old"|"new"
---@param line integer 1-based
function M.line(file, side, line, ready)
  file.syntax = file.syntax or {}
  local state = file.syntax[side]
  if not state then
    state = { blocks = {} }
    file.syntax[side] = state
  end
  local index = math.floor((line - 1) / BLOCK)
  local block = state.blocks[index]
  if block then
    return block[line - 1]
  elseif block == nil then
    state.blocks[index] = false -- asked for
    vim.schedule(function()
      local lines = file[side .. "_lines"]
      if not state.source then
        state.parser, state.source = M.parser_for(side == "old" and file.old_path or file.path, lines)
        state.source = state.source or ""
      end
      if not state.parser then
        state.blocks[index] = {}
        return
      end
      local first, last = index * BLOCK, (index + 1) * BLOCK
      state.parser:parse({ first, 0, last, 0 }, function(err)
        state.blocks[index] = err and {} or collect(state.parser, state.source, lines, first, last)
        ready()
      end)
    end)
  end
end

return M
