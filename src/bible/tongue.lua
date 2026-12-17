--[[
The reader's language in lists that name languages in English ("German",
"Chinese, Mandarin"): which one is the user's, what to call them, and an order
with the user's language first. Shared by Quran and Bible (a copy in each).

  T.own(names)          the name in the list that is the reader's language, or nil
  T.label(name)         "Deutsch" for "German"; languages the system does not have keep their name
  T.sort(names)         the user's language, then English, then by the alphabet
]]

local T = {}

local native, me = {}, nil
for _, l in ipairs(gx.i18n.languages()) do
  native[l.english] = l.name
  if l.code == gx.i18n.code then me = l.english end
end
T.me = me or "English"

local function base(name) return (name:match("^[^,%(]+") or name):gsub("%s+$", "") end

function T.own(names)
  local second
  for _, n in ipairs(names) do
    if n == T.me then return n end
    -- "Chinese(simplified)" and "German, Standard", but not "Greek, Ancient": nobody speaks that
    if not second and base(n) == T.me and not n:find("Ancient") and not n:find("traditional") then second = n end
  end
  return second
end

function T.label(name)
  local n = native[name] or native[base(name)]
  if not n then return name end
  local more = name:match("%((.-)%)") or name:match(",%s*(.+)$")
  if more == "Standard" then more = nil end
  return more and (n .. " (" .. more .. ")") or n
end

function T.sort(names)
  local own = T.own(names)
  local function rank(n) return n == own and 0 or n == "English" and 1 or 2 end
  table.sort(names, function(a, b)
    local x, y = rank(a), rank(b)
    if x ~= y then return x < y end
    return a < b
  end)
  return names, own
end

return T
