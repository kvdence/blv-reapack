local M = {}
M.kinds = {"Straight", "Dotted", "Triplet"}
M.notes = {}
for power = 0, 6 do
  local denominator = 2 ^ power
  local row = {}
  for k, scale in ipairs({1, 1.5, 2/3}) do
    local label = ("1/%d"):format(denominator)
    if k > 1 then label = label .. " " .. M.kinds[k]:lower() end
    row[k] = {label = label, beats = 4 / denominator * scale}
  end
  M.notes[#M.notes + 1] = row
end
M.slaps = {{"Short double",35},{"Tight pop",75},{"Classic slap",120},{"Long throw",150}}
-- Creative starting points, in ms, seconds and Hz. Early is an offset after wet onset.
-- name, pre-delay, RT60, early offset, high-pass, low-pass, low/high damping frequencies
M.rooms = {
  {"Tight ambience",5,0.8,8,100,6000,150,4500},
  {"Small room",10,1.2,12,120,6500,180,5000},
  {"Large room",15,1.8,22,150,7000,200,5500},
  {"Hall",20,2.5,35,200,8000,250,6000},
  {"Plate",10,2.0,nil,250,10000,300,7000},
  {"Cathedral / arena",40,6,55,300,9000,250,7500},
  {"Stadium",50,8,80,350,8500,300,7000},
  {"Modulated hall",25,4.5,40,200,9000,250,6500},
}
function M.period(bpm, beats) return 60000 * beats / bpm end
function M.nearest(bpm, target)
  local best, distance
  for _, row in ipairs(M.notes) do
    for _, note in ipairs(row) do
      local d = math.abs(M.period(bpm, note.beats) - target)
      if not distance or d < distance then best, distance = note, d end
    end
  end
  return best
end
function M.tail(bpm, beats, predelay, fit)
  local target = M.period(bpm, beats)
  if fit then target = target - predelay end
  if target > 0 then return target / 1000 end
end
return M
