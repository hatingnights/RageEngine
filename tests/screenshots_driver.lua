-- Loaded only by tests\screenshots.ps1, which copies it into the autorun folder of a throw-away copy
-- of the application. It executes the Lua chunk the script leaves in RAGE_SHOT_DIR\cmd.lua and
-- writes the outcome to RAGE_SHOT_DIR\result.txt.
local dir = os.getenv('RAGE_SHOT_DIR')
if not dir then return end

-- runs fn after the current command returned, so that a modal window cannot block the driver
function later(fn)
  local t = createTimer(nil, false)
  t.Interval = 60
  t.OnTimer = function(x) x.destroy(); fn() end
  t.Enabled = true
end

function formByClass(name)
  for i = 0, getFormCount() - 1 do
    local f = getForm(i)
    if f.ClassName == name and f.Visible then return f end
  end
  return nil
end

local driver = createTimer(nil, false)
driver.Interval = 80
driver.OnTimer = function()
  local f = io.open(dir .. '\\cmd.lua', 'r')
  if not f then return end
  local code = f:read('*a')
  f:close()
  os.remove(dir .. '\\cmd.lua')
  local ok, result = pcall(function() return assert(load(code))() end)
  local r = io.open(dir .. '\\result.tmp', 'w')
  r:write(ok and tostring(result) or ('ERR ' .. tostring(result)))
  r:close()
  os.rename(dir .. '\\result.tmp', dir .. '\\result.txt')
end
driver.Enabled = true
