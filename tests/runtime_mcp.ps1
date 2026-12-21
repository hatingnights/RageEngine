# Drives the real RageEngine exe: starts the MCP server through its menu (Win32 messages),
# reads the token via the Copy Config menu item, then runs the protocol checks in runtime_mcp_check.py.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe")
$ErrorActionPreference = 'Stop'
Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern IntPtr GetMenu(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr m);
  [DllImport("user32.dll")] public static extern IntPtr GetSubMenu(IntPtr m, int i);
  [DllImport("user32.dll")] public static extern uint GetMenuItemID(IntPtr m, int i);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetMenuString(IntPtr m, uint i, StringBuilder s, int n, uint f);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  public delegate bool CB(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(CB cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static IntPtr FindMenuWindow(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { uint x; GetWindowThreadProcessId(h, out x); if (x == pid && GetMenu(h) != IntPtr.Zero) { found = h; return false; } return true; }, IntPtr.Zero);
    return found;
  }
}
'@
Add-Type -AssemblyName System.Windows.Forms
$exePath = (Resolve-Path $Exe).Path
$p = Start-Process -FilePath $exePath -WorkingDirectory (Split-Path $exePath) -PassThru
try {
  $h = [IntPtr]::Zero
  for ($i = 0; $i -lt 60 -and $h -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 500; $p.Refresh(); $h = $p.MainWindowHandle }
  if ($h -eq [IntPtr]::Zero) { throw 'main window not found' }
  for ($i = 0; $i -lt 40; $i++) { $m = [W]::FindMenuWindow([uint32]$p.Id); if ($m -ne [IntPtr]::Zero) { $h = $m; break }; Start-Sleep -Milliseconds 500 }
  Start-Sleep -Seconds 1
  $menu = [W]::GetMenu($h)
  $items = @{}
  for ($i = 0; $i -lt [W]::GetMenuItemCount($menu); $i++) {
    $sb = New-Object System.Text.StringBuilder 128
    [void][W]::GetMenuString($menu, $i, $sb, 128, 0x400)
    if ($sb.ToString() -match 'MCP') {
      $sub = [W]::GetSubMenu($menu, $i)
      for ($j = 0; $j -lt [W]::GetMenuItemCount($sub); $j++) {
        $s2 = New-Object System.Text.StringBuilder 128
        [void][W]::GetMenuString($sub, $j, $s2, 128, 0x400)
        $items[$s2.ToString()] = [W]::GetMenuItemID($sub, $j)
      }
    }
  }
  $start = ($items.Keys | Where-Object { $_ -like 'Start MCP*' } | Select-Object -First 1)
  $copy = ($items.Keys | Where-Object { $_ -like 'Copy MCP Config*' } | Select-Object -First 1)
  if (-not $start -or -not $copy) { throw "menu items missing: $($items.Keys -join ', ')" }
  Add-Type -AssemblyName System.Drawing
  function Save-WindowShot([IntPtr]$hw, [string]$path) {
    $rc = New-Object W+RECT; [void][W]::GetWindowRect($hw, [ref]$rc)
    $bmp = New-Object System.Drawing.Bitmap ($rc.Right - $rc.Left), ($rc.Bottom - $rc.Top)
    $g = [System.Drawing.Graphics]::FromImage($bmp); $hdc = $g.GetHdc()
    [void][W]::PrintWindow($hw, $hdc, 2); $g.ReleaseHdc($hdc)
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose()
  }
  Save-WindowShot $h (Join-Path $PSScriptRoot '..\docs\screenshots\main-window.png')
  [void][W]::PostMessage($h, 0x111, [IntPtr]$items[$start], [IntPtr]::Zero)
  Start-Sleep -Seconds 2
  [void][W]::PostMessage($h, 0x111, [IntPtr]$items[$copy], [IntPtr]::Zero)
  Start-Sleep -Seconds 2
  $cfg = [System.Windows.Forms.Clipboard]::GetText()
  $tok = ($cfg | ConvertFrom-Json).mcpServers.'rage-engine'.headers.Authorization -replace '^Bearer ', ''
  $env:RAGE_TEST_TOKEN = $tok
  & python -I "$PSScriptRoot\runtime_mcp_check.py"
  $code = $LASTEXITCODE

  # Phase 2: open the MCP Manager, grant permissions through its checkboxes (UI Automation), re-check.
  Add-Type -AssemblyName UIAutomationClient
  Add-Type -AssemblyName System.Drawing
  Add-Type -AssemblyName UIAutomationClient
  $rootEl = [System.Windows.Automation.AutomationElement]::RootElement
  foreach ($w in $rootEl.FindAll('Children', [System.Windows.Automation.Condition]::TrueCondition)) {
    if ($w.Current.ProcessId -eq $p.Id -and $w.Current.ClassName -eq '#32770') {
      [void][W]::PostMessage([IntPtr]$w.Current.NativeWindowHandle, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)  # close the 'config copied' box
    }
  }
  Start-Sleep -Seconds 1
  $mgr = ($items.Keys | Where-Object { $_ -like 'MCP Manager*' } | Select-Object -First 1)
  [void][W]::PostMessage($h, 0x111, [IntPtr]$items[$mgr], [IntPtr]::Zero)
  $root = [System.Windows.Automation.AutomationElement]::RootElement
  $nameCond = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), 'RageEngine | MCP Manager'
  $win = $null
  for ($i = 0; $i -lt 40 -and -not $win; $i++) { Start-Sleep -Milliseconds 500; $win = $root.FindFirst('Children', $nameCond) }
  if (-not $win) { throw 'MCP Manager window not found' }
  $all = $win.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition)
  $boxes = @()
  foreach ($e in $all) { if ($e.Current.Name -like 'analyze:*' -or $e.Current.Name -like 'write_workspace:*') { $boxes += $e } }
  if ($boxes.Count -ne 2) {
    foreach ($e in $all) { Write-Host ("UIA {0} '{1}'" -f $e.Current.ControlType.ProgrammaticName, $e.Current.Name) }
    throw "permission checkboxes not found ($($boxes.Count))"
  }
  foreach ($b in $boxes) {
    $bh = [IntPtr]$b.Current.NativeWindowHandle
    if ($bh -eq [IntPtr]::Zero) { throw "no native handle for '$($b.Current.Name)'" }
    [void][W]::PostMessage($bh, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero)  # BM_CLICK
  }
  Start-Sleep -Milliseconds 800
  # PrintWindow renders only the target window, never other windows on screen.
  $hw = [IntPtr]$win.Current.NativeWindowHandle
  $r = $win.Current.BoundingRectangle
  $bmp = New-Object System.Drawing.Bitmap ([int]$r.Width), ([int]$r.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  [void][W]::PrintWindow($hw, $hdc, 2)
  $g.ReleaseHdc($hdc)
  $shot = Join-Path $PSScriptRoot '..\docs\screenshots\mcp-manager-server.png'
  $bmp.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose()
  Write-Host "boxes toggled: $($boxes.Count)"
  & python -I "$PSScriptRoot\runtime_mcp_perm_check.py"
  if ($LASTEXITCODE -ne 0) { $code = $LASTEXITCODE }
} finally {
  if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force }
}
exit $code
