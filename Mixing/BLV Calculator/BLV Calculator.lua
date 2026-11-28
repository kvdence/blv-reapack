-- @description BLV Calculator
-- @author BLV
-- @version 0.4.2
-- @about Dockable delay, vocal slap, reverb and modulation reference. Requires ReaImGui 0.10.
-- @provides
--   [nomain] fxtime/timing.lua
--   [nomain] fxtime/theme.lua
--   [nomain] fxtime/grain.png
local R = reaper
local title = "BLV Calculator"
local dir = debug.getinfo(1,"S").source:sub(2):match("^(.*)[/\\]")
local ok, I = pcall(function() return dofile(R.ImGui_GetBuiltinPath().."/imgui.lua")("0.10") end)
if not ok then return R.MB("Install ReaImGui 0.10 or newer from ReaPack, then restart REAPER.",title,0) end
local model = dofile(dir.."/fxtime/timing.lua")
local theme = dofile(dir.."/fxtime/theme.lua")
local ctx = I.CreateContext(title)
I.SetConfigVar(ctx,I.ConfigVar_Flags,I.GetConfigVar(ctx,I.ConfigVar_Flags) | I.ConfigFlags_NavEnableKeyboard)
theme.init(I,ctx,dir.."/fxtime/grain.png")
theme.GRAIN_ALPHA=0.022
local c = theme.colors
local kind, room = 1, 4
local manual, draft, bpm = false, "120", 120
local fixedPre, preIndex, fit, targetBeats = false, 3, false, nil
local preNotes = {{"1/128",1/32},{"1/64 triplet",1/24},{"1/64",1/16},{"1/64 dotted",3/32},
                  {"1/32 triplet",1/12},{"1/32",1/8},{"1/16 triplet",1/6},{"1/16",1/4},{"1/8",1/2}}
local copied, copiedUntil = "", 0
local function number(v, places)
  local s = string.format("%."..(places or 3).."f",v)
  return (s:gsub("(%..-)0+$","%1"):gsub("%.$",""))
end
local function copy(text, label)
  I.SetClipboardText(ctx,text)
  copied, copiedUntil = "Copied "..label, R.time_precise()+2.3
end
local function font(name,size,text,color)
  theme.push_font(ctx,name,size)
  I.TextColored(ctx,color or c.ink,text)
  theme.pop_font(ctx)
end
local function hint(text)
  if I.IsItemHovered(ctx,I.HoveredFlags_ForTooltip) then I.SetTooltip(ctx,text) end
end
-- Keep the empty box visible and the checked state recognizable without color.
local function checkbox(label,checked)
  I.PushStyleVar(ctx,I.StyleVar_FrameBorderSize,1)
  I.PushStyleVar(ctx,I.StyleVar_FrameRounding,4)
  I.PushStyleColor(ctx,I.Col_Border,checked and c.teal or 0xA0AAB5FF)
  I.PushStyleColor(ctx,I.Col_CheckMark,0xECFFFFFF)
  I.PushStyleColor(ctx,I.Col_FrameBg,checked and 0x28625EFF or 0x262B32FF)
  I.PushStyleVar(ctx,I.StyleVar_FramePadding,4,1)
  local changed,nextValue=I.Checkbox(ctx,label,checked)
  I.PopStyleColor(ctx,3)
  I.PopStyleVar(ctx,3)
  return changed,nextValue
end
local function value(v, unit, label)
  local s = number(v)
  theme.push_font(ctx,"mono",14)
  I.PushStyleColor(ctx,I.Col_Text,c.teal)
  if I.SmallButton(ctx,s.." "..unit.."##"..label) then copy(s,label.." · "..s.." "..unit) end
  I.PopStyleColor(ctx)
  theme.pop_font(ctx)
  hint("Click to copy "..s.." without the unit.")
end
-- Wrap choices at the edge of the dock, keeping the selected choice readable.
local function choices(id,labels,selected,nav)
  I.PushID(ctx,id)
  local start=I.GetCursorPosX(ctx)
  local width=I.GetContentRegionAvail(ctx)
  local used=0
  for i,label in ipairs(labels) do
    local w=I.CalcTextSize(ctx,label)+22
    if used>0 and used+8+w<=width then I.SameLine(ctx,start+used+8); used=used+8
    else used=0 end
    local active=i==selected
    I.PushStyleColor(ctx,I.Col_Button,nav and 0 or (active and c.selected or c.tile))
    I.PushStyleColor(ctx,I.Col_Text,active and c.teal or c.nav)
    I.PushStyleColor(ctx,I.Col_ButtonHovered,theme.with_alpha(c.teal,0.15))
    if I.Button(ctx,label,w,28) then selected=i end
    if active then
      local x,y=I.GetItemRectMin(ctx)
      local right,bottom=I.GetItemRectMax(ctx)
      I.DrawList_AddLine(I.GetWindowDrawList(ctx),x+8,bottom-1,right-8,bottom-1,c.teal,nav and 2.5 or 1)
    end
    I.PopStyleColor(ctx,3)
    used=used+w
  end
  I.PopID(ctx)
  return selected
end

local function section(name)
  I.Spacing(ctx)
  font("brand",18,name)
end

-- A large readout also acts as a numeric clipboard button.
local function readout(label,v,unit,width,color)
  local x,y=I.GetCursorScreenPos(ctx)
  local dl=I.GetWindowDrawList(ctx)
  local digits=number(v,unit=="Hz" and 5 or 3)
  local w=math.max(1,width)
  I.PushStyleColor(ctx,I.Col_Button,c.tile)
  I.PushStyleColor(ctx,I.Col_ButtonHovered,c.selected)
  if I.Button(ctx,"##"..label,w,63) then copy(digits,digits.." "..unit) end
  I.PopStyleColor(ctx,2)
  I.DrawList_AddRectFilled(dl,x+1,y+10,x+4,y+53,color,2)
  I.DrawList_AddText(dl,x+13,y+6,c.sub,label)
  theme.push_font(ctx,"mono",21)
  I.DrawList_AddText(dl,x+13,y+29,color,digits.." "..unit)
  theme.pop_font(ctx)
  hint("Click to copy "..digits.." without the unit.")
end

local musicLength,musicKind,pitch,octave,tuning=6,1,10,4,440
local lengths={"8 whole","4 whole","2 whole","Whole","Half","Quarter","1/8","1/16","1/32","1/64","1/128"}
local pitches={"C","C♯/D♭","D","D♯/E♭","E","F","F♯/G♭","G","G♯/A♭","A","A♯/B♭","B"}
local whiteKeys={1,3,5,6,8,10,12}
local blackKeys={2,4,0,7,9,11}
local function piano(width)
  local x,y=I.GetCursorScreenPos(ctx)
  local keyWidth=width/7
  local dl=I.GetWindowDrawList(ctx)
  local pressed=I.InvisibleButton(ctx,"##piano",width,77)
  local hovered=I.IsItemHovered(ctx)
  local key
  if hovered then
    local mx,my=I.GetMousePos(ctx)
    key=whiteKeys[math.min(7,math.max(1,math.floor((mx-x)/keyWidth)+1))]
    for k,n in ipairs(blackKeys) do
      if n>0 and my<y+46 and math.abs(mx-x-k*keyWidth)<keyWidth*0.30 then key=n end
    end
    if pressed and key then pitch=key end
    I.SetTooltip(ctx,pitches[key].." · octave "..octave)
  end
  if I.IsItemFocused(ctx) then
    if I.IsKeyPressed(ctx,I.Key_LeftArrow) then pitch=math.max(1,pitch-1) end
    if I.IsKeyPressed(ctx,I.Key_RightArrow) then pitch=math.min(12,pitch+1) end
  end
  local function drawKey(n,left,right,h,black)
    local bg=black and 0x262A31FF or 0xDFE3E4FF
    if n==pitch then bg=c.teal elseif n==key then bg=0x9CC4C8FF end
    I.DrawList_AddRectFilled(dl,left,y,right,y+h,bg,4)
    local label=pitches[n]:match("^[^/]+")
    local tw=I.CalcTextSize(ctx,label)
    I.DrawList_AddText(dl,(left+right-tw)/2,y+h-20,(black and n~=pitch and n~=key) and c.ink or c.button_text,label)
  end
  for k,n in ipairs(whiteKeys) do drawKey(n,x+(k-1)*keyWidth,x+k*keyWidth-2,77,false) end
  for k,n in ipairs(blackKeys) do
    if n>0 then drawKey(n,x+(k-0.30)*keyWidth,x+(k+0.30)*keyWidth,46,true) end
  end
end

local function noteTiming()
  local width=I.GetContentRegionAvail(ctx)
  local w=width>=360 and (width-12)/2 or width
  local beats=2^(6-musicLength)*({1,1.5,2/3})[musicKind]
  local ms=model.period(bpm,beats)
  local rhythm=musicKind==1 and "" or " · "..model.kinds[musicKind]
  section(lengths[musicLength].." note"..rhythm)
  readout("Time for one note",ms,"ms",w,c.teal)
  if width>=360 then I.SameLine(ctx) end
  readout("Repeats per second",1000/ms,"Hz",w,c.teal)
  font("ui_bold",13,"Note length",c.sub)
  musicLength=choices("duration",lengths,musicLength)
  font("ui_bold",13,"Rhythm",c.sub)
  musicKind=choices("rhythm",model.kinds,musicKind)
end

local function pitchFrequency()
  local width=I.GetContentRegionAvail(ctx)
  I.Spacing(ctx)
  local frequency=tuning*2^((pitch-10)/12+octave-4)
  local pianoWidth=width>=520 and (width*0.60) or width
  piano(pianoWidth)
  if width>=520 then I.SameLine(ctx) end
  local label=pitches[pitch]:gsub("/",tostring(octave).." / ")..octave
  readout(label.." frequency",frequency,"Hz",width>=520 and width-pianoWidth-12 or width,c.teal)
  I.SetNextItemWidth(ctx,112)
  local changed,v=I.InputInt(ctx,"Octave",octave,1,1)
  if changed then octave=math.max(0,math.min(8,v)) end
  hint("Middle C is C4. One octave higher doubles the frequency.")
  if width>=450 then I.SameLine(ctx) end
  I.SetNextItemWidth(ctx,122)
  changed,v=I.InputDouble(ctx,"A4 tuning (Hz)",tuning,2,2,"%.2f")
  if changed and v>0 and v<=20000 then tuning=v end
  hint("440 Hz is standard. Use the tuning of your instrument or recording.")

end
local musicMode=1
local function musicMath()
  musicMode=choices("math-mode",{"Note timing","Pitch frequency"},musicMode)
  if musicMode==1 then noteTiming() else pitchFrequency() end
end

local columnHelp = {
  ["Delay (ms)"]="Set your delay to this many milliseconds for one repeat per note.",
  ["Rate (Hz)"]="Set a chorus, flanger or tremolo to this rate for one cycle per note.",
  ["Fixed (ms)"]="A vocal delay starting point that stays the same at any tempo.",
  ["Nearest note"]="The straight, dotted or triplet note closest to the fixed delay.",
  ["Synced (ms)"]="Delay time for the nearest note at the displayed BPM.",
  ["Change (ms)"]="Synced delay minus fixed delay. A positive number means a later repeat.",
  ["Profile"]="Starting values for the selected space.",
  ["Tempo target"]="Values for the selected pre-delay and beat target."
}
-- Reserve space for the longest supported value in each column (1–1000 BPM).
-- When the dock is narrower, keep the same fields as labeled rows.
local tableSamples={
  delay={"1/16 dotted","360000.000","400.000"},
  slap={"Classic slap","150.000","2500.000","1/16 dotted","+2500.000"},
  reverb={"First reflection","16000.000 ms","99999999.999 ms"}
}
local compactHeaders,compactColumn
local function tableStart(id,headers)
  local widths,total={},0
  for i,header in ipairs(headers) do
    local heading=I.CalcTextSize(ctx,header)
    local sample=tableSamples[id][i]
    local text=I.CalcTextSize(ctx,sample)
    theme.push_font(ctx,"mono",14)
    text=math.max(text,I.CalcTextSize(ctx,sample)+24)
    theme.pop_font(ctx)
    widths[i]=math.max(heading+6,text)+8
    total=total+widths[i]+10
  end
  if I.GetContentRegionAvail(ctx)<total then
    compactHeaders=headers
    return true
  end
  compactHeaders=nil
  if not I.BeginTable(ctx,id,#headers,I.TableFlags_BordersInnerH) then return false end
  for i,h in ipairs(headers) do I.TableSetupColumn(ctx,h,I.TableColumnFlags_WidthStretch,widths[i]) end
  I.TableNextRow(ctx,I.TableRowFlags_Headers)
  for _,h in ipairs(headers) do
    I.TableNextColumn(ctx)
    I.TableHeader(ctx,h)
    if columnHelp[h] then hint(columnHelp[h]) end
  end
  return true
end
local function cell()
  if not compactHeaders then I.TableNextColumn(ctx); return end
  compactColumn=compactColumn+1
  I.TextColored(ctx,c.sub,compactHeaders[compactColumn])
  if columnHelp[compactHeaders[compactColumn]] then hint(columnHelp[compactHeaders[compactColumn]]) end
  I.SameLine(ctx,112)
end
local function row()
  if compactHeaders then compactColumn=1; I.Spacing(ctx); I.Separator(ctx)
  else I.TableNextRow(ctx,0,34); I.TableNextColumn(ctx) end
end
local function endResults()
  if not compactHeaders then I.EndTable(ctx) end
  compactHeaders=nil
end
local function tempo()
  local playing = R.GetPlayStateEx(0) & 1 ~= 0
  local pos = playing and R.GetPlayPositionEx(0) or R.GetCursorPositionEx(0)
  local _,_,projectBpm = R.TimeMap_GetTimeSigAtTime(0,pos)
  local valid = projectBpm and projectBpm > 0
  if not manual and valid then bpm = projectBpm end
  local changed, flag = checkbox("Manual BPM",manual)
  hint("Enter a different BPM for the calculator. Your project tempo stays the same.")
  if changed then manual=flag; draft=number(bpm) end
  I.SameLine(ctx)
  if manual then
    I.SetNextItemWidth(ctx,90)
    local edited, text = I.InputText(ctx,"##manual-tempo",draft)
    hint("Enter a tempo from 1 to 1000 BPM. Decimals are supported.")
    if edited then draft=text end
    local v=tonumber(draft)
    if v and v>=1 and v<=1000 then bpm=v
    else I.SameLine(ctx); I.TextColored(ctx,c.warn,"Enter 1–1000 BPM") end
  else
    font("mono",17,number(bpm).." BPM",c.teal)
    if not valid then I.SameLine(ctx); I.TextColored(ctx,c.warn,"Tempo unavailable") end
  end

end
local function tableNumber(v,unit,label,signed)
  theme.push_font(ctx,"mono",14)
  local digits=string.format(signed and "%+.3f" or "%.3f",v)
  local textWidth=I.CalcTextSize(ctx,digits)
  local available=I.GetContentRegionAvail(ctx)
  I.SetCursorPosX(ctx,I.GetCursorPosX(ctx)+math.max(0,available-textWidth-26))
  I.PushStyleColor(ctx,I.Col_Button,0)
  I.PushStyleColor(ctx,I.Col_Text,c.teal)
  if I.SmallButton(ctx,digits.."##"..label) then copy(number(v),number(v).." "..unit) end
  I.PopStyleColor(ctx,2)
  theme.pop_font(ctx)
  hint("Copy "..number(v).." "..unit)
end

local function delay()
  section("Delay time and repeat rate")
  kind=choices("subdivision",model.kinds,kind)
  if tableStart("delay",{"Note","Delay (ms)","Rate (Hz)"}) then
    for _,notes in ipairs(model.notes) do
      local n=notes[kind]
      local ms=model.period(bpm,n.beats)
      row(); I.Text(ctx,n.label); cell(); tableNumber(ms,"ms",n.label.." delay"); cell()
      tableNumber(1000/ms,"Hz",n.label.." LFO")
    end
    endResults()
  end
end
local function slap()
  section("Vocal delays")
  if tableStart("slap",{"Sound","Fixed (ms)","Synced (ms)","Nearest note","Change (ms)"}) then
    for _,s in ipairs(model.slaps) do
      local n=model.nearest(bpm,s[2])
      local ms=model.period(bpm,n.beats)
      row(); I.Text(ctx,s[1]); cell(); tableNumber(s[2],"ms",s[1].." reference")
      cell(); tableNumber(ms,"ms",s[1].." synced"); cell(); I.Text(ctx,n.label)
      cell(); tableNumber(ms-s[2],"ms",s[1].." difference",true)
    end
    endResults()
  end
end
-- One stable value between two large targets. Wrap at either end.
local function stepRow(label,options,index,tip)
  I.PushID(ctx,label)
  I.AlignTextToFramePadding(ctx)
  I.Text(ctx,label)
  hint(tip)
  I.SameLine(ctx,84)
  if I.ArrowButton(ctx,"previous",I.Dir_Left) then index=(index-2)%#options+1 end
  hint("Previous "..label:lower())
  I.SameLine(ctx)
  local available=I.GetContentRegionAvail(ctx)
  I.SetNextItemWidth(ctx,math.max(60,math.min(180,available-I.GetFrameHeight(ctx)-12)))
  local moved,newIndex=I.DragInt(ctx,"##selection",index,0.13,1,#options,options[index],I.SliderFlags_NoInput)
  if moved then index=newIndex end
  hint(tip.." Drag left or right to change.")
  I.SameLine(ctx)
  if I.ArrowButton(ctx,"next",I.Dir_Right) then index=index%#options+1 end
  hint("Next "..label:lower())
  I.PopID(ctx)
  return index
end

local roomNames,waitNames={},{"Preset"}
for i,r in ipairs(model.rooms) do roomNames[i]=r[1] end
for _,n in ipairs(preNotes) do waitNames[#waitNames+1]=n[1].." note" end
local function resultNumber(v,unit,label)
  local digits=number(v)
  theme.push_font(ctx,"mono",21)
  I.PushStyleColor(ctx,I.Col_Button,0)
  I.PushStyleColor(ctx,I.Col_Text,c.teal)
  if I.SmallButton(ctx,digits.." "..unit.."##"..label) then copy(digits,digits.." "..unit) end
  I.PopStyleColor(ctx,2)
  theme.pop_font(ctx)
  hint("Copy "..label:lower())
  I.SameLine(ctx)
  I.TextColored(ctx,c.sub,label)
end

local showDetails=false
local function reverb()
  I.Spacing(ctx)
  local choice=stepRow("Space",roomNames,room,"Choose the room or effect to start from.")
  if choice~=room then room=choice; targetBeats=nil; fit=false end
  local r=model.rooms[room]
  waitNames[1]="Preset · "..number(r[2]).." ms"
  local wait=stepRow("Pre-delay",waitNames,fixedPre and 1 or preIndex+1,
    "How long the reverb waits before it starts. Choose a note to follow the tempo.")
  fixedPre=wait==1
  if not fixedPre then preIndex=wait-1 end
  local pre=fixedPre and r[2] or model.period(bpm,preNotes[preIndex][2])
  local nearest=math.max(0.5,math.floor(r[3]*1000/model.period(bpm,1)*2+0.5)/2)
  local mode=stepRow("Decay",{"Auto","Count decay beats","Fit total to beats"},
    targetBeats and (fit and 3 or 2) or 1,"Auto uses the nearest half-beat to the preset decay. The other choices let you set a beat count.")
  fit=mode==3
  if mode==1 then targetBeats=nil
  else
    targetBeats=targetBeats or nearest
    I.SetNextItemWidth(ctx,135)
    local changed,v=I.InputDouble(ctx,fit and "Beats including wait" or "Beats after wait",targetBeats,0.5,1,"%.2f")
    if changed and v>0 and v<=1024 then targetBeats=v end
  end
  local tail=model.tail(bpm,targetBeats or nearest,pre,fit)
  I.Spacing(ctx); I.Separator(ctx); I.Spacing(ctx)
  if tail then
    local width=I.GetContentRegionAvail(ctx)
    resultNumber(pre,"ms","Pre-delay")
    if width>=455 then I.SameLine(ctx) end
    resultNumber(tail,"s","Decay")
    local total=pre/1000+tail
    I.TextColored(ctx,c.sub,number(total).." seconds total · "..number(total*bpm/60).." beats")
  else
    I.TextWrapped(ctx,"The wait fills the whole beat count. Shorten the pre-delay or add beats.")
  end
  I.Spacing(ctx)
  local _,details=checkbox("Show details",showDetails)
  showDetails=details
  if not details then return end
  section("Preset comparison")
  if tableStart("reverb",{"Setting","Profile","Tempo target"}) then
    row(); I.Text(ctx,"Pre-delay"); cell(); value(r[2],"ms","profile pre-delay"); cell(); value(pre,"ms","target pre-delay")
    row(); I.Text(ctx,"Decay (RT60)"); hint("Time for the reverb to decay by 60 dB."); cell(); value(r[3],"s","profile decay"); cell()
    if tail then value(tail,"s","target decay") else I.TextColored(ctx,c.warn,"Increase beat target") end
    if r[4] then
      row(); I.Text(ctx,"First reflection"); hint("Suggested arrival from the dry hit. From the start of the reverb, the offset is "..r[4].." ms."); cell(); value(r[2]+r[4],"ms","profile arrival"); cell(); value(pre+r[4],"ms","target arrival")
    end
    endResults()
  end
  section("Suggested filter settings")
  do
    for i,label in ipairs({"Low cut","High cut","Low damping frequency","High damping frequency"}) do
      I.Text(ctx,label); I.SameLine(ctx); value(r[i+4],"Hz",label)
    end
  end

end
local function help()
  local sections={
    {"How long is a note at this tempo?","Open Note timing and choose a length and rhythm to see its duration in milliseconds and repeats per second in Hz. For pitch, open Pitch frequency and choose a note, octave and A4 tuning. At 120 BPM a quarter note repeats at 2 Hz. A4 tuned to 440 Hz vibrates 440 times per second."},
    {"Which tempo am I using?","Project mode reads the tempo at the playhead during playback and at the edit cursor when stopped. On a tempo ramp the display uses the local tempo at that instant. Manual BPM changes this calculator only."},
    {"How do I sync an echo or modulation?","Choose a note and subdivision. A quarter note is 60,000 ÷ BPM milliseconds. Dotted notes last 1.5 times as long; triplets last two thirds as long. Hz gives one modulation cycle per displayed interval."},
    {"Which delay works for a vocal double?","Short double adds a close second voice. Tight pop adds a short echo; classic slap and long throw leave more space. Fixed delay is a creative starting point. Difference shows how much the nearest note shifts that repeat. Nearest searches the displayed divisions from whole through 1/64."},
    {"What do the reverb times mean?","Pre-delay is the wait before wet sound begins. RT60 is the time for a 60 dB decay. Early arrivals depend on geometry. The listed offsets are voicing suggestions. Plate omits a wall reflection. Profile values stay fixed as tempo changes."},
    {"How do I fit a reverb into four beats?","Auto rounds the space’s decay to the nearest half beat. Count decay beats gives the tail the full number of beats. Fit total to beats includes the wait in that length. Four beats at 120 BPM lasts 2 s. With a 50 ms wait, that leaves 1.95 s for the decay."},
    {"How do I use these values in a plugin?","Cut frequencies trim low or high content. Damping frequencies suggest where a reverb’s decay changes with frequency; amounts depend on the plugin. Click a highlighted value for its number, ready to paste into a plugin."}
  }
  for _,s in ipairs(sections) do
    font("ui_bold",16,s[1])
    I.TextWrapped(ctx,s[2])
    I.Spacing(ctx); I.Separator(ctx)
  end
end
local page=1
local tabs={"Music Math","Delay & modulation","Vocal slap","Reverb","Guide"}
local views={musicMath,delay,slap,reverb,help}
local firstFrame,restoreWidth=true,nil
local function frame()
  theme.push(ctx)
  I.PushStyleVar(ctx,I.StyleVar_WindowPadding,18,14)
  I.SetNextWindowSize(ctx,restoreWidth or 795,570,restoreWidth and I.Cond_Always or I.Cond_FirstUseEver)
  restoreWidth=nil
  I.SetNextWindowSizeConstraints(ctx,300,240,10000,10000)
  I.SetNextWindowCollapsed(ctx,false,I.Cond_Always)
  local visible,open=I.Begin(ctx,title,true,I.WindowFlags_NoCollapse)
  if visible then
    local x,y=I.GetWindowPos(ctx)
    local w,h=I.GetWindowSize(ctx)
    if firstFrame and h<=240 and not I.IsWindowDocked(ctx) then restoreWidth=w end
    firstFrame=false
    theme.draw_glass(ctx,I.GetWindowDrawList(ctx),x,y,w,h)
    theme.push_font(ctx,"ui",14)
    tempo()
    I.Separator(ctx)
    page=choices("pages",tabs,page,true)
    I.Separator(ctx)
    if I.BeginChild(ctx,"page-"..page,0,-25) then
      views[page]()
      I.EndChild(ctx)
    end
    if R.time_precise()<copiedUntil then I.TextColored(ctx,c.teal,copied) end
    theme.pop_font(ctx)
    I.End(ctx)
  end
  I.PopStyleVar(ctx)
  theme.pop(ctx)
  if open then R.defer(frame) end
end
if R.set_action_options then R.set_action_options(1) end
R.defer(frame)
