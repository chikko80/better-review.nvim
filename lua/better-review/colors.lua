-- Highlight groups, mixed from the active colorscheme. `default`, so a colorscheme or config can set its own.
local M = {}

local function color(names, key, fallback)
  for _, name in ipairs(names) do
    local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
    if hl[key] then
      return hl[key]
    end
  end
  return tonumber(fallback:sub(2), 16)
end

local function mix(top, base, amount)
  local out = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local a, b = bit.band(bit.rshift(top, shift), 255), bit.band(bit.rshift(base, shift), 255)
    out = out + bit.lshift(math.floor(a * amount + b * (1 - amount) + 0.5), shift)
  end
  return out
end

function M.setup()
  local dark = vim.o.background == "dark"
  -- A transparent theme has no background to mix with
  local base = color({ "Normal" }, "bg", dark and "#1e2127" or "#fafafa")
  local text = color({ "Normal" }, "fg", dark and "#abb2bf" or "#383a42")
  -- Not `Removed` and `Changed`: many themes leave those at nvim's own pink and cyan
  local green = color({ "Added" }, "fg", "#98c379")
  local red = color({ "DiagnosticError" }, "fg", "#e06c75")
  local yellow = color({ "DiagnosticWarn" }, "fg", "#e5c07b")
  local accent = color({ "Function", "Directory" }, "fg", "#61afef")
  local muted = color({ "Comment", "LineNr" }, "fg", "#7f848e")
  local add, delete = mix(green, base, 0.15), mix(red, base, 0.16)
  local comment = mix(text, base, 0.03)
  local groups = {
    ReviewAdd = { bg = add },
    ReviewAddCursor = { bg = mix(text, add, 0.12) },
    ReviewAddWord = { bg = mix(green, base, 0.38) },
    ReviewDelete = { bg = delete },
    ReviewDeleteCursor = { bg = mix(text, delete, 0.12) },
    ReviewDeleteWord = { bg = mix(red, base, 0.40) },
    ReviewComment = { bg = comment },
    ReviewCommentCursor = { bg = mix(text, comment, 0.12) },
    ReviewCommentBorder = { fg = accent },
    ReviewCommentAuthor = { fg = mix(dark and 0xffffff or 0, text, 0.35), bold = true },
    ReviewGreen = { fg = green },
    ReviewBlue = { fg = color({ "DiagnosticInfo", "Function" }, "fg", "#61afef") },
    ReviewRed = { fg = red },
    ReviewYellow = { fg = yellow },
    ReviewWarning = { fg = mix(yellow, base, 0.75) },
    ReviewBadge = { fg = base, bg = yellow, bold = true },
    ReviewPart = { fg = base, bg = accent, bold = true },
    ReviewMuted = { fg = muted },
    ReviewUnfolded = { fg = mix(text, base, 0.6) },
    ReviewNumber = { fg = mix(muted, base, 0.8) },
    ReviewCursorNumber = { fg = text, bold = true },
    ReviewBorder = { fg = mix(muted, base, 0.6) },
    ReviewLink = { fg = accent, underline = true },
    ReviewCode = { bg = mix(text, base, 0.14) },
    ReviewPath = { fg = accent, bold = true },
    ReviewHeader = { fg = mix(dark and 0xffffff or 0, text, 0.35), bold = true },
    ReviewHeaderLine = { fg = mix(text, base, 0.85) },
    ReviewCurrent = { bg = mix(accent, base, 0.25) },
    ReviewCursorLine = { bg = mix(text, base, 0.12) },
  }
  for name, hl in pairs(groups) do
    hl.default = true
    vim.api.nvim_set_hl(0, name, hl)
  end
end

return M
