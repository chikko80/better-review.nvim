-- GitLab names a line by the SHA-1 of its file's path, and nvim only has sha256().
local bit = require("bit")
local band, bor, bxor, rol, tobit = bit.band, bit.bor, bit.bxor, bit.rol, bit.tobit

---@param text string shorter than 512 MB
---@return string
return function(text)
  local h = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0 }
  local bits = #text * 8
  local data = text .. "\128" .. ("\0"):rep((55 - #text) % 64) .. "\0\0\0\0"
    .. string.char(bit.rshift(bits, 24), band(bit.rshift(bits, 16), 255), band(bit.rshift(bits, 8), 255), band(bits, 255))
  for chunk = 1, #data, 64 do
    local w = {}
    for i = 0, 15 do
      local a, b, c, d = data:byte(chunk + i * 4, chunk + i * 4 + 3)
      w[i] = bor(bit.lshift(a, 24), bit.lshift(b, 16), bit.lshift(c, 8), d)
    end
    for i = 16, 79 do
      w[i] = rol(bxor(w[i - 3], w[i - 8], w[i - 14], w[i - 16]), 1)
    end
    local a, b, c, d, e = unpack(h)
    for i = 0, 79 do
      local f, k
      if i < 20 then
        f, k = bor(band(b, c), band(bit.bnot(b), d)), 0x5a827999
      elseif i < 40 then
        f, k = bxor(b, c, d), 0x6ed9eba1
      elseif i < 60 then
        f, k = bor(band(b, c), band(b, d), band(c, d)), 0x8f1bbcdc
      else
        f, k = bxor(b, c, d), 0xca62c1d6
      end
      a, b, c, d, e = tobit(rol(a, 5) + f + e + k + w[i]), a, rol(b, 30), c, d
    end
    for i, value in ipairs({ a, b, c, d, e }) do
      h[i] = tobit(h[i] + value)
    end
  end
  return (bit.tohex(h[1]) .. bit.tohex(h[2]) .. bit.tohex(h[3]) .. bit.tohex(h[4]) .. bit.tohex(h[5]))
end
