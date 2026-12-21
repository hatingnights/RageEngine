# Launches the real exe with a throw-away APPDATA holding a settings file, and checks the settings are obeyed:
# autostart + custom port + no dashboard, then a corrupt file falls back to defaults without crashing.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe")
$ErrorActionPreference = 'Stop'
Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices;
public class S {
  [DllImport("user32.dll")] public static extern IntPtr GetMenu(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr m);
  [DllImport("user32.dll")] public static extern IntPtr GetSubMenu(IntPtr m, int i);
  [DllImport("user32.dll")] public static extern uint GetMenuItemID(IntPtr m, int i);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetMenuString(IntPtr m, uint i, StringBuilder s, int n, uint f);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(CB cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  public delegate bool CB(IntPtr h, IntPtr l);
  public static IntPtr MenuWindow(uint pid) { IntPtr f = IntPtr.Zero;
    EnumWindows((h, l) => { uint x; GetWindowThreadProcessId(h, out x); if (x == pid && GetMenu(h) != IntPtr.Zero && IsWindowVisible(h)) { f = h; return false; } return true; }, IntPtr.Zero); return f; }
  public static bool HasVisible(uint pid, string title) { bool f = false;
    EnumWindows((h, l) => { uint x; GetWindowThreadProcessId(h, out x); if (x == pid && IsWindowVisible(h)) { var t = new StringBuilder(200); GetWindowText(h, t, 200); if (t.ToString() == title) { f = true; return false; } } return true; }, IntPtr.Zero); return f; }
}
'@
Add-Type -AssemblyName System.Windows.Forms
$exePath = (Resolve-Path $Exe).Path
$fake = Join-Path $env:TEMP 'rage-appdata-test'
Remove-Item -Recurse -Force $fake -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force "$fake\RageEngine" | Out-Null
$fails = 0
function Wait-Until([scriptblock]$cond, [int]$seconds = 10) {
  for ($i = 0; $i -lt $seconds * 4; $i++) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 250 }
  return $false
}
function Check($name, $cond) { if ($cond) { Write-Host "ok   $name" } else { Write-Host "FAIL $name"; $script:fails++ } }

function Run-App([string]$json, [scriptblock]$body) {
  Set-Content "$fake\RageEngine\settings.json" $json
  $old = $env:APPDATA; $env:APPDATA = $fake
  $p = Start-Process $exePath -WorkingDirectory (Split-Path $exePath) -PassThru
  $env:APPDATA = $old
  try {
    $h = [IntPtr]::Zero
    for ($i = 0; $i -lt 60 -and $h -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 500; $h = [S]::MenuWindow([uint32]$p.Id) }
    if ($h -eq [IntPtr]::Zero) { throw 'main window not found' }
    Start-Sleep -Seconds 3
    & $body $p $h
  } finally { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } }
}

function Copy-Token([IntPtr]$h) {
  $menu = [S]::GetMenu($h)
  for ($i = 0; $i -lt [S]::GetMenuItemCount($menu); $i++) {
    $sb = New-Object System.Text.StringBuilder 128; [void][S]::GetMenuString($menu, $i, $sb, 128, 0x400)
    if ($sb.ToString() -eq 'MCP') {
      $sub = [S]::GetSubMenu($menu, $i)
      for ($j = 0; $j -lt [S]::GetMenuItemCount($sub); $j++) {
        $s2 = New-Object System.Text.StringBuilder 128; [void][S]::GetMenuString($sub, $j, $s2, 128, 0x400)
        if ($s2.ToString() -like 'Copy MCP Config*') { [void][S]::PostMessage($h, 0x111, [IntPtr][S]::GetMenuItemID($sub, $j), [IntPtr]::Zero) }
      }
    }
  }
  Start-Sleep -Seconds 2
  $cfg = [System.Windows.Forms.Clipboard]::GetText() | ConvertFrom-Json
  return $cfg.mcpServers.'rage-engine'
}

# 1) valid file: autostart on port 19555, dashboard off, status bar off
Run-App '{"format":"rageengine-settings","schema_version":2,"values":{"mcp.port":19555,"mcp.autostart":true,"general.show_dashboard":false}}' {
  param($p, $h)
  Start-Sleep -Seconds 2
  Check 'dashboard suppressed by setting' (-not [S]::HasVisible([uint32]$p.Id, 'RageEngine | Dashboard'))
  $srv = Copy-Token $h
  Check 'autostart used the configured port' ($srv.url -eq 'http://127.0.0.1:19555/mcp')
  $tok = $srv.headers.Authorization
  $r = Invoke-RestMethod -Uri $srv.url -Method Post -Headers @{ Authorization = $tok } -ContentType 'application/json' `
        -Body '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_engine_status","arguments":{}}}'
  Check 'server answers on 19555' ($r.result.structuredContent.port -eq 19555 -and $r.result.structuredContent.running)
}

# 2) legacy v1 nested file is migrated
Run-App '{"schema_version":1,"mcp":{"port":19556,"autostart":true},"show_dashboard":false}' {
  param($p, $h)
  $srv = Copy-Token $h
  Check 'v1 settings migrated (port 19556)' ($srv.url -eq 'http://127.0.0.1:19556/mcp')
}

# 3) corrupt file: app still starts, defaults apply (dashboard shown, server stopped)
Run-App '{"values": {' {
  param($p, $h)
  Check 'corrupt file: app alive' (-not $p.HasExited)
  Check 'corrupt file: defaults (dashboard shown)' (Wait-Until { [S]::HasVisible([uint32]$p.Id, 'RageEngine | Dashboard') })
}
# 4) default confirm_grants=true: the Manager asks before granting; No keeps it off, Yes grants
Add-Type -AssemblyName UIAutomationClient
Run-App '{"values":{"mcp.autostart":true,"general.show_dashboard":false}}' {
  param($p, $h)
  $srv = Copy-Token $h
  # close the 'config copied' box
  $root = [System.Windows.Automation.AutomationElement]::RootElement
  for ($try = 0; $try -lt 10; $try++) {   # slower (Debug) builds need a moment before the box exists
    $closed = $false
    foreach ($w in $root.FindAll('Children', [System.Windows.Automation.Condition]::TrueCondition)) {
      if ($w.Current.ProcessId -eq $p.Id -and $w.Current.ClassName -eq '#32770') { [void][S]::PostMessage([IntPtr]$w.Current.NativeWindowHandle, 0x10, [IntPtr]::Zero, [IntPtr]::Zero); $closed = $true }
    }
    if ($closed) { break }
    Start-Sleep -Milliseconds 500
  }
  Start-Sleep -Seconds 2
  function Tools { (Invoke-RestMethod -Uri $srv.url -Method Post -Headers @{ Authorization = $srv.headers.Authorization } -ContentType 'application/json' -Body '{"jsonrpc":"2.0","id":1,"method":"tools/list"}').result.tools.name }
  function Click-Named([string]$name) {
    $c = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), $name
    for ($i = 0; $i -lt 20; $i++) { $e = $root.FindFirst('Descendants', $c); if ($e) { [void][S]::PostMessage([IntPtr]$e.Current.NativeWindowHandle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero); return $true }; Start-Sleep -Milliseconds 300 }
    return $false
  }
  # open the Manager through the MCP menu
  $menu = [S]::GetMenu($h)
  for ($i = 0; $i -lt [S]::GetMenuItemCount($menu); $i++) {
    $sb = New-Object System.Text.StringBuilder 128; [void][S]::GetMenuString($menu, $i, $sb, 128, 0x400)
    if ($sb.ToString() -eq 'MCP') { $sub = [S]::GetSubMenu($menu, $i)
      for ($j = 0; $j -lt [S]::GetMenuItemCount($sub); $j++) { $s2 = New-Object System.Text.StringBuilder 128; [void][S]::GetMenuString($sub, $j, $s2, 128, 0x400)
        if ($s2.ToString() -like 'MCP Manager*') { [void][S]::PostMessage($h, 0x111, [IntPtr][S]::GetMenuItemID($sub, $j), [IntPtr]::Zero) } } }
  }
  Start-Sleep -Seconds 4
  Check 'analyze tools hidden before any grant' (-not ((Tools) -contains 'inspect_buffer'))
  $clicked = Click-Named 'analyze: allow static PE analysis of files on disk, buffer inspection, snapshot diff'
  Check 'analyze checkbox found' $clicked
  Start-Sleep -Seconds 1
  Check 'confirmation prompt shown' (Click-Named 'No')
  Start-Sleep -Seconds 1
  Check 'answering No keeps the permission off' (-not ((Tools) -contains 'inspect_buffer'))
  Check 'second click found' (Click-Named 'analyze: allow static PE analysis of files on disk, buffer inspection, snapshot diff')
  Start-Sleep -Seconds 1
  Check 'second prompt shown' (Click-Named 'Yes')
  Start-Sleep -Seconds 1
  Check 'answering Yes grants it' (Wait-Until { (Tools) -contains 'inspect_buffer' })
}
Write-Host $(if ($fails) { 'FAILED' } else { 'ALL PASS' })
exit $fails
