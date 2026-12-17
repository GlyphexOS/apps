--[[
Manga Downloads: looking things up in a web page.

  local page = dom.parse(html)
  dom.all(page, "div.item h3 a")      every match, in order (tag, .class, #id, [attr], a b, "x, y")
  dom.one(page, sel), dom.text(node), dom.attr(node, name), dom.image(node)
]]

local D = {}

function D.parse(html) return gx.xml.parse(html or "") end

local function parse_step(s)
  local st = { classes = {}, attrs = {} }
  st.tag = s:match("^([%w%-]+)")
  for c in s:gmatch("%.([%w_%-]+)") do st.classes[#st.classes + 1] = c end
  st.id = s:match("#([%w_%-]+)")
  for a, op, v in s:gmatch("%[([%w%-]+)([%*%^~]?=?)[\"']?([^%]\"']*)[\"']?%]") do st.attrs[#st.attrs + 1] = { a, op, v } end
  return st
end
local cache = {}
local function parse(sel)
  if cache[sel] then return cache[sel] end
  local alts = {}
  for alt in (sel .. ","):gmatch("%s*(.-)%s*,") do
    if alt ~= "" then
      local steps = {}
      for s in alt:gmatch("%S+") do steps[#steps + 1] = parse_step(s) end
      alts[#alts + 1] = steps
    end
  end
  cache[sel] = alts
  return alts
end
local function fits(n, st)
  local a = n.attr or {}
  if st.tag and n.tag ~= st.tag then return false end
  if st.id and a.id ~= st.id then return false end
  if #st.classes > 0 then
    local c = " " .. (a.class or "") .. " "
    c = c:gsub("%s", " ")
    for _, k in ipairs(st.classes) do if not c:find(" " .. k .. " ", 1, true) then return false end end
  end
  for _, x in ipairs(st.attrs) do
    local v = a[x[1]]
    if not v then return false end
    if x[2] == "=" and v ~= x[3] then return false end
    if x[2] == "*=" and not v:find(x[3], 1, true) then return false end
    if x[2] == "^=" and v:sub(1, #x[3]) ~= x[3] then return false end
  end
  return true
end

function D.all(root, sel)
  local out, seen = {}, {}
  local alts = parse(sel)
  -- at[i]: how many steps of alternative i the ancestors have matched
  local function walk(n, at)
    for _, c in ipairs(n) do
      if type(c) == "table" then
        local next_at = {}
        for i, steps in ipairs(alts) do
          local k = at[i]
          if fits(c, steps[k + 1]) then
            if k + 1 == #steps then
              if not seen[c] then seen[c] = true; out[#out + 1] = c end
              next_at[i] = k
            else next_at[i] = k + 1 end
          else next_at[i] = k end
        end
        walk(c, next_at)
      end
    end
  end
  local at = {}
  for i = 1, #alts do at[i] = 0 end
  if root then walk(root, at) end
  return out
end
function D.one(root, sel) return D.all(root, sel)[1] end

function D.text(n)
  if not n then return nil end
  local o = {}
  local function w(x) for _, c in ipairs(x) do if type(c) == "string" then o[#o + 1] = c elseif c.tag ~= "style" then w(c); if c.tag == "br" or c.tag == "p" or c.tag == "div" then o[#o + 1] = "\n" elseif c.tag ~= "b" and c.tag ~= "i" and c.tag ~= "em" and c.tag ~= "strong" and c.tag ~= "sup" then o[#o + 1] = " " end end end end
  w(n)
  local s = table.concat(o):gsub("[ \t\r]+", " "):gsub(" ?\n[ \n]*", "\n"):gsub("^%s+", ""):gsub("%s+$", "")
  return s ~= "" and s or nil
end
function D.line(n) local t = D.text(n); return t and (t:gsub("%s+", " ")) end
function D.attr(n, k) return n and n.attr and n.attr[k] end

--- the address of a picture: lazy loaders keep it in many places
function D.image(n)
  if not n then return nil end
  local a = n.attr or {}
  for _, k in ipairs({ "data-src", "data-lazy-src", "data-cfsrc", "data-original", "data-url", "data-aload", "data-pagespeed-lazy-src", "src" }) do
    local v = a[k]
    if v and v:match("%S") and not v:match("^data:") then
      -- resized by the site's own service (Next.js): the original is better
      local inner = v:match("/_next/image%?url=([^&]+)")
      if inner then v = inner:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end) end
      return (v:gsub("^%s+", ""):gsub("%s+$", ""))
    end
  end
  local set = a["data-srcset"] or a.srcset
  return set and set:match("^%s*(%S+)") or nil
end

return D
