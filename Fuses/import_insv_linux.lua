local ui = fu.UIManager
local disp = bmd.UIDispatcher(ui)

local win = disp:AddWindow({
  ID = "InsvWin", WindowTitle = "Import Insta360 .insv",
  Geometry = {300, 300, 640, 230},
  ui:VGroup{
    ui:HGroup{
      ui:LineEdit{ID = "Path", PlaceholderText = "/path/to/VID_xxxx.insv"},
      ui:Button{ID = "Browse", Text = "Browse...", Weight = 0},
    },
    ui:HGroup{
      ui:CheckBox{ID = "MakeProx", Text = "Create proxies and link them", Checked = true},
      ui:Label{Text = "Proxy width:", Weight = 0},
      ui:ComboBox{ID = "Size", Weight = 0},
    },
    ui:Button{ID = "Run", Text = "Split, proxy and import", Weight = 0},
    ui:Slider{ID = "Bar", Minimum = 0, Maximum = 100, Value = 0, Enabled = false, Weight = 0},
    ui:Label{ID = "Status", Text = "Idle", Weight = 0},
  },
})
local itm = win:GetItems()
for _, s in ipairs({"1280", "960", "1920", "640"}) do itm.Size:AddItem(s) end

local function step(pct, msg)
  itm.Bar.Value = pct
  itm.Status.Text = msg
  print(math.floor(pct) .. "% " .. msg)
  bmd.wait(0.05)
end

local ENV = "env -u LD_LIBRARY_PATH "

local function sh(cmd)
  local ok = os.execute(ENV .. cmd)
  return ok == true or ok == 0
end

local function duration(file)
  local p = io.popen(ENV .. 'ffprobe -v error -show_entries format=duration -of csv=p=0 "' .. file .. '" 2>/dev/null')
  local d = p and tonumber(p:read("*l")) or nil
  if p then p:close() end
  return d
end

local function ff(args, dur, lo, hi, msg)
  local p = io.popen(ENV .. "ffmpeg -y -nostats -loglevel error -progress pipe:1 " .. args .. " 2>&1")
  if not p then return false end
  for line in p:lines() do
    local us = line:match("out_time_us=(%d+)")
    if us and dur and dur > 0 then
      local f = math.min(1, tonumber(us) / 1e6 / dur)
      step(lo + (hi - lo) * f, msg .. " " .. math.floor(f * 100) .. "%")
    elseif line:match("[Ee]rror") then
      print(line)
    end
  end
  local ok = p:close()
  step(hi, msg .. " done")
  return ok ~= false
end

local function work(src, makeProx, width)
  local dir  = src:match("^(.*)/[^/]+$") or "."
  local base = src:match("([^/]+)%.[iI][nN][sS][vV]$")
  if not base then step(0, "Not an .insv file") return end
  local out  = dir .. "/insta_reframe"
  local pdir = out .. "/proxy"
  local back  = out .. "/" .. base .. "_lens0.mp4"
  local front = out .. "/" .. base .. "_lens1.mp4"
  local pback  = pdir .. "/" .. base .. "_lens0.mov"
  local pfront = pdir .. "/" .. base .. "_lens1.mov"

  local w = makeProx and {split0 = 0, split1 = 12, prox0 = 24, prox1 = 50, imp = 76, link = 86, tl = 94}
                      or {split0 = 0, split1 = 35, imp = 70, tl = 90}
  local splitEnd = makeProx and 12 or 35

  step(1, "Creating folders")
  sh('mkdir -p "' .. pdir .. '"')

  local total = duration(src)
  if not ff('-i "' .. src .. '" -map 0:0 -c copy "' .. back .. '"', total, 2, w.split1, "Splitting back lens") then
    step(0, "ffmpeg split failed (lens0)") return end
  if not ff('-i "' .. src .. '" -map 0:1 -c copy "' .. front .. '"', total, w.split1, makeProx and w.prox0 or w.imp, "Splitting front lens") then
    step(0, "ffmpeg split failed (lens1)") return end

  if makeProx then
    local vf = '-vf scale=' .. width .. ':-2 -c:v prores_ks -profile:v 0 -an '
    local d0 = duration(back) or total
    if not ff('-i "' .. back .. '" ' .. vf .. '"' .. pback .. '"', d0, w.prox0, w.prox1, "Proxy: back lens") then
      step(0, "proxy failed (lens0)") return end
    local d1 = duration(front) or total
    if not ff('-i "' .. front .. '" ' .. vf .. '"' .. pfront .. '"', d1, w.prox1, w.imp, "Proxy: front lens") then
      step(0, "proxy failed (lens1)") return end
  end

  step(w.imp, "Importing into Media Pool...")
  local resolve = Resolve()
  local project = resolve:GetProjectManager():GetCurrentProject()
  local pool = project:GetMediaPool()
  local items = pool:ImportMedia({back, front})
  if not items or #items < 2 then step(0, "Import failed: " .. back) return end

  local itBack, itFront = items[1], items[2]
  for _, it in ipairs(items) do
    local p = it:GetClipProperty("File Path") or ""
    if p == back then itBack = it elseif p == front then itFront = it end
  end

  if makeProx then
    step(w.link, "Linking proxies...")
    local ok0 = itBack:LinkProxyMedia(pback)
    local ok1 = itFront:LinkProxyMedia(pfront)
    print("LinkProxyMedia back=" .. tostring(ok0) .. " front=" .. tostring(ok1))
    if not (ok0 and ok1) then
      itm.Status.Text = "Proxy link failed, see Console (continuing)"
    end
  end

  step(w.tl, "Adding to timeline...")
  if not project:GetCurrentTimeline() then pool:CreateEmptyTimeline("X6 reframe") end
  pool:AppendToTimeline({
    {mediaPoolItem = itBack,  trackIndex = 1},
    {mediaPoolItem = itFront, trackIndex = 2},
  })
  step(100, "Done: lens0 on V1, lens1 on V2. Close this window.")
end

function win.On.Browse.Clicked(ev)
  local ok, f = pcall(function() return fu:RequestFile("", "", {FReqS_Title = "Select .insv"}) end)
  if ok and f then itm.Path.Text = tostring(f) end
end
function win.On.Run.Clicked(ev)
  local src = itm.Path.Text
  if not src or src == "" then step(0, "Enter or browse to an .insv file") return end
  work(src, itm.MakeProx.Checked, itm.Size.CurrentText)
end
function win.On.InsvWin.Close(ev) disp:ExitLoop() end

win:Show()
disp:RunLoop()
win:Hide()
