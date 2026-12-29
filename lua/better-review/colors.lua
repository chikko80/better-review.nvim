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

---How well a color can be read on another one: 1 not at all, 21 black on white (WCAG)
local function contrast(a, b)
  local function light(value)
    local sum = 0
    for shift, share in pairs({ [16] = 0.2126, [8] = 0.7152, [0] = 0.0722 }) do
      local part = bit.band(bit.rshift(value, shift), 255) / 255
      sum = sum + share * (part <= 0.03928 and part / 12.92 or ((part + 0.055) / 1.055) ^ 2.4)
    end
    return sum + 0.05
  end
  a, b = light(a), light(b)
  return math.max(a, b) / math.min(a, b)
end

---Many light themes have a yellow or cyan that is too pale for text: closer to the color of the text, until it can be read
local function readable(value, base, text)
  local out = value
  for part = 9, 0, -1 do
    if contrast(out, base) >= 3.5 then
      break
    end
    out = mix(value, text, part / 10)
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
  local add_word, delete_word = mix(green, base, 0.38), mix(red, base, 0.40)
  local current = mix(accent, base, 0.25)
  local comment = mix(text, base, 0.03)
  -- From here on they are for text
  green, red, yellow, accent = readable(green, base, text), readable(red, base, text), readable(yellow, base, text), readable(accent, base, text)
  local groups = {
    ReviewAdd = { bg = add },
    ReviewAddCursor = { bg = mix(text, add, 0.12) },
    ReviewAddWord = { bg = add_word },
    ReviewDelete = { bg = delete },
    ReviewDeleteCursor = { bg = mix(text, delete, 0.12) },
    ReviewDeleteWord = { bg = delete_word },
    ReviewComment = { bg = comment },
    ReviewCommentCursor = { bg = mix(text, comment, 0.12) },
    ReviewCommentBorder = { fg = accent },
    ReviewCommentAuthor = { fg = mix(dark and 0xffffff or 0, text, 0.35), bold = true },
    ReviewGreen = { fg = green },
    ReviewBlue = { fg = readable(color({ "DiagnosticInfo", "Function" }, "fg", "#61afef"), base, text) },
    ReviewRed = { fg = red },
    ReviewYellow = { fg = yellow },
    ReviewWarning = { fg = readable(mix(yellow, base, 0.75), base, text) },
    ReviewBadge = { fg = base, bg = yellow, bold = true },
    ReviewDone = { fg = base, bg = green, bold = true },
    ReviewClosed = { fg = base, bg = red, bold = true },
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
    ReviewCurrent = { bg = current },
    ReviewCursorLine = { bg = mix(text, base, 0.12) },
  }
  for name, hl in pairs(groups) do
    hl.default = true
    vim.api.nvim_set_hl(0, name, hl)
  end
end

return M
