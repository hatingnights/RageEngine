# Shared by the live-exe tests (dot-source it). Those tests drive a real window on the desktop, so they
# refuse to run beside another instance or on a busy port, only ever touch windows of the process they
# started, and put the clipboard and the registry keys back as they found them.
# Must run under both Windows PowerShell 5.1 and pwsh.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class RageWin {
  delegate bool CB(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(CB cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetMenu(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr m);
  [DllImport("user32.dll")] public static extern IntPtr GetSubMenu(IntPtr m, int i);
  [DllImport("user32.dll")] public static extern uint GetMenuItemID(IntPtr m, int i);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetMenuString(IntPtr m, uint i, StringBuilder s, int n, uint f);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr res);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  static string Title(IntPtr h) { var s = new StringBuilder(256); GetWindowText(h, s, 256); return s.ToString(); }
  static string Class(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  static List<IntPtr> Visible(uint pid) {
    var found = new List<IntPtr>();
    // zero-sized windows are skipped: the LCL application window is one, and closing it ends the app
    EnumWindows(delegate(IntPtr h, IntPtr l) { uint x; GetWindowThreadProcessId(h, out x); RECT r; if (x == pid && IsWindowVisible(h) && GetWindowRect(h, out r) && r.Right > r.Left && r.Bottom > r.Top) found.Add(h); return true; }, IntPtr.Zero);
    return found;
  }
  // "handle|class|title" of each visible top-level window of one process
  public static string[] Windows(uint pid) {
    var r = new List<string>();
    foreach (var h in Visible(pid)) r.Add(h.ToInt64() + "|" + Class(h) + "|" + Title(h));
    return r.ToArray();
  }
  public static IntPtr MenuWindow(uint pid) { foreach (var h in Visible(pid)) if (GetMenu(h) != IntPtr.Zero) return h; return IntPtr.Zero; }
  public static IntPtr ByTitle(uint pid, string title) { foreach (var h in Visible(pid)) if (Title(h) == title) return h; return IntPtr.Zero; }
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, CB cb, IntPtr l);
  [DllImport("user32.dll", EntryPoint="SendMessageW")] public static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  // "handle|class|left|top|width|height" of each visible child, at any depth
  public static string[] Children(IntPtr parent) {
    var r = new List<string>();
    EnumChildWindows(parent, delegate(IntPtr h, IntPtr l) { if (IsWindowVisible(h)) { RECT c; GetWindowRect(h, out c); r.Add(h.ToInt64() + "|" + Class(h) + "|" + c.Left + "|" + c.Top + "|" + (c.Right - c.Left) + "|" + (c.Bottom - c.Top)); } return true; }, IntPtr.Zero);
    return r.ToArray();
  }
  public static void Key(IntPtr h, int vk) { PostMessage(h, 0x100, (IntPtr)vk, (IntPtr)1); PostMessage(h, 0x101, (IntPtr)vk, (IntPtr)unchecked((int)0xC0000001)); }
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
  [DllImport("user32.dll")] static extern bool SetKeyboardState(byte[] state);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  // A key for a control, independent of what the person at the desktop is doing. A posted key (Key above)
  // waits in the input queue: an open menu or a window being moved in that program eats it, and Ctrl or
  // the Windows key held on the real keyboard changes it. This one is handed to the control itself, with
  // no modifier down in its thread. Use Key only where the queue is the point (menus).
  public static void Press(IntPtr h, int vk) {
    uint pid; uint other = GetWindowThreadProcessId(h, out pid), mine = GetCurrentThreadId();
    bool attached = AttachThreadInput(mine, other, true);
    if (attached) SetKeyboardState(new byte[256]);
    IntPtr r;
    SendMessageTimeout(h, 0x100, (IntPtr)vk, (IntPtr)1, 2 /* SMTO_ABORTIFHUNG */, 5000, out r);
    SendMessageTimeout(h, 0x101, (IntPtr)vk, (IntPtr)unchecked((int)0xC0000001), 2, 5000, out r);
    if (attached) AttachThreadInput(mine, other, false);
  }
  public static string TextOf(IntPtr h) { return Title(h); }
  // report list views; these messages take no pointers, so they work across processes
  public static int ListCount(IntPtr h) { return (int)SendMessage(h, 0x1004 /* LVM_GETITEMCOUNT */, IntPtr.Zero, IntPtr.Zero); }
  public static int ListSelected(IntPtr h) { return (int)SendMessage(h, 0x100C /* LVM_GETNEXTITEM */, (IntPtr)(-1), (IntPtr)2 /* LVNI_SELECTED */); }
  [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr h);
  [DllImport("user32.dll")] static extern int GetAwarenessFromDpiAwarenessContext(IntPtr c);
  // 0 unaware, 1 system aware, 2 per monitor
  public static int DpiAwareness(IntPtr h) { return GetAwarenessFromDpiAwarenessContext(GetWindowDpiAwarenessContext(h)); }
  // true when the window's thread answers a message within the timeout
  public static bool Responds(IntPtr h, uint ms) { IntPtr r; return SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 2 /* SMTO_ABORTIFHUNG */, ms, out r) != IntPtr.Zero; }
}
'@

$script:RageFails = 0
function Check([string]$name, $cond, $extra = '') {
  if ($cond) { Write-Host "ok   $name" } else { Write-Host "FAIL $name $extra"; $script:RageFails++ }
}
function Wait-Until([scriptblock]$cond, [double]$seconds = 10) {
  $until = [DateTime]::Now.AddSeconds($seconds)
  do { if (& $cond) { return $true }; Start-Sleep -Milliseconds 200 } while ([DateTime]::Now -lt $until)
  return $false
}

# ---- preconditions ----------------------------------------------------------------------------
function Test-PortListening([int]$port) {
  [bool]([System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq $port })
}
function Assert-RageIdle([int[]]$Ports) {
  $others = @(Get-Process -Name 'RageEngine*' -ErrorAction SilentlyContinue)
  if ($others.Count) { throw "RageEngine is already running (PID $(($others | ForEach-Object Id) -join ', ')): close it before running the tests" }
  foreach ($port in $Ports) { if (Test-PortListening $port) { throw "port $port is already in use: the tests would talk to another program" } }
}

# ---- registry ---------------------------------------------------------------------------------
$script:RageKeys = 'HKCU\Software\RageEngine', 'HKCU\Software\Cheat Engine'
function ConvertTo-RegPath([string]$key) { 'Registry::' + ($key -replace '^HKCU', 'HKEY_CURRENT_USER') }
function Backup-RageRegistry {
  $dir = Join-Path $env:TEMP ('rageengine-reg-' + [guid]::NewGuid().ToString('n'))
  New-Item -ItemType Directory -Force $dir | Out-Null
  $i = 0
  foreach ($key in $script:RageKeys) {
    $file = Join-Path $dir "$i.reg"; $i++
    $existed = Test-Path (ConvertTo-RegPath $key)
    if ($existed) { & reg.exe export $key $file /y | Out-Null; if ($LASTEXITCODE -ne 0) { throw "cannot back up $key" } }
    [pscustomobject]@{ Key = $key; File = $file; Existed = $existed; Dir = $dir }
  }
}
function Restore-RageRegistry($backup) {
  if (-not $backup) { return }
  $ok = $true
  foreach ($e in $backup) {
    $exists = Test-Path (ConvertTo-RegPath $e.Key)
    if ($e.Existed) {
      if ($exists) {
        & reg.exe export $e.Key "$($e.File).after" /y | Out-Null
        if ((Get-FileHash "$($e.File).after").Hash -eq (Get-FileHash $e.File).Hash) { continue }
        & reg.exe delete $e.Key /f | Out-Null
      }
      & { $ErrorActionPreference = 'Continue'; & reg.exe import $e.File 2>&1 } | Out-Null   # reports success on stderr
      if ($LASTEXITCODE -ne 0) { $ok = $false; Write-Warning "could not restore $($e.Key); the backup is kept in $($e.File)" }
    } elseif ($exists) { & reg.exe delete $e.Key /f | Out-Null }
  }
  if ($ok) { Remove-Item -Recurse -Force @($backup)[0].Dir -ErrorAction SilentlyContinue }
}

# ---- clipboard --------------------------------------------------------------------------------
function Get-ClipboardSnapshot {
  $snap = @{}
  try {
    $data = [System.Windows.Forms.Clipboard]::GetDataObject()
    if ($data) {
      foreach ($f in $data.GetFormats($false)) {
        try { $v = $data.GetData($f, $false); if ($null -ne $v) { $snap[$f] = $v } } catch { }
      }
    }
  } catch { }
  return $snap
}
function Set-ClipboardSnapshot($snap) {
  try {
    if (-not $snap.Count) { [System.Windows.Forms.Clipboard]::Clear(); return }
    $obj = New-Object System.Windows.Forms.DataObject
    foreach ($f in $snap.Keys) { $obj.SetData($f, $false, $snap[$f]) }
    [System.Windows.Forms.Clipboard]::SetDataObject($obj, $true, 10, 100)
  } catch { Write-Warning "could not restore the clipboard: $($_.Exception.Message)" }
}

# ---- the application --------------------------------------------------------------------------
function New-TestAppData([string]$name, [string]$settingsJson) {
  $dir = Join-Path $env:TEMP $name
  Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force (Join-Path $dir 'RageEngine') | Out-Null
  if ($settingsJson) { Set-Content (Join-Path $dir 'RageEngine\settings.json') $settingsJson }
  return $dir
}
# Starts the exe with a throw-away APPDATA and LOCALAPPDATA (the MCP session file goes there);
# returns @{ Process; Window }. The working directory
# defaults to that throw-away folder, so the log the app writes there never lands in the repository.
function Start-Rage([string]$exe, [string]$appData, [string]$workDir, [string[]]$arguments) {
  if (-not $workDir) { $workDir = $appData }
  $old = $env:APPDATA; $env:APPDATA = $appData
  $oldLocal = $env:LOCALAPPDATA; $env:LOCALAPPDATA = Join-Path $appData 'local'
  try {
    $args_ = @{ FilePath = $exe; WorkingDirectory = $workDir; PassThru = $true }
    if ($arguments) { $args_.ArgumentList = $arguments }
    $p = Start-Process @args_
  } finally { $env:APPDATA = $old; $env:LOCALAPPDATA = $oldLocal }
  $null = $p.Handle   # keeps ExitCode readable after the process ends
  $h = [IntPtr]::Zero
  for ($i = 0; $i -lt 90 -and $h -eq [IntPtr]::Zero -and -not $p.HasExited; $i++) { Start-Sleep -Milliseconds 500; $h = [RageWin]::MenuWindow([uint32]$p.Id) }
  if ($h -eq [IntPtr]::Zero) {
    $seen = if ($p.HasExited) { "process exited with $($p.ExitCode)" } else {
      # with the text of a message box, which usually says why
      @(foreach ($line in [RageWin]::Windows([uint32]$p.Id)) {
        $handle, $class, $title = $line -split '\|', 3
        if ($class -eq '#32770') { "$line " + (@(Get-Children ([IntPtr][long]$handle) | ForEach-Object { [RageWin]::TextOf($_.Handle) }) -join ' ') } else { $line }
      }) -join '; '
    }
    Stop-Rage $p
    throw "main window not found ($seen)"
  }
  [pscustomobject]@{ Process = $p; Window = $h }
}
function Stop-Rage($process) {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue; $null = $process.WaitForExit(5000) }
}

# Ids of the items of one top-level menu, by caption.
function Get-MenuItems([IntPtr]$h, [string]$menuName) {
  $items = @{}
  $menu = [RageWin]::GetMenu($h)
  for ($i = 0; $i -lt [RageWin]::GetMenuItemCount($menu); $i++) {
    $sb = New-Object System.Text.StringBuilder 128
    [void][RageWin]::GetMenuString($menu, $i, $sb, 128, 0x400)
    if (($sb.ToString() -replace '&', '') -eq $menuName) {
      $sub = [RageWin]::GetSubMenu($menu, $i)
      for ($j = 0; $j -lt [RageWin]::GetMenuItemCount($sub); $j++) {
        $s2 = New-Object System.Text.StringBuilder 128
        [void][RageWin]::GetMenuString($sub, $j, $s2, 128, 0x400)
        $items[$s2.ToString()] = [RageWin]::GetMenuItemID($sub, $j)
      }
    }
  }
  return $items
}
function Invoke-Menu([IntPtr]$h, [string]$menuName, [string]$itemLike) {
  $items = Get-MenuItems $h $menuName
  $key = $items.Keys | Where-Object { $_ -like $itemLike } | Select-Object -First 1
  if (-not $key) { throw "menu item '$menuName > $itemLike' not found (have: $($items.Keys -join ', '))" }
  [void][RageWin]::PostMessage($h, 0x111, [IntPtr][int]$items[$key], [IntPtr]::Zero)   # WM_COMMAND
}

# UI Automation, restricted to one process: elements of other programs can never match.
function Find-AppElement([int]$processId, [string]$name, [double]$seconds = 8) {
  $root = [System.Windows.Automation.AutomationElement]::RootElement
  $byPid = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ProcessIdProperty), $processId
  $byName = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), $name
  $both = New-Object System.Windows.Automation.AndCondition ([System.Windows.Automation.Condition[]]@($byPid, $byName))
  $until = [DateTime]::Now.AddSeconds($seconds)
  do {
    foreach ($w in $root.FindAll('Children', $byPid)) { $e = $w.FindFirst('Subtree', $both); if ($e) { return $e } }
    Start-Sleep -Milliseconds 300
  } while ([DateTime]::Now -lt $until)
  return $null
}
function Invoke-AppButton([int]$processId, [string]$name, [double]$seconds = 8) {
  $e = Find-AppElement $processId $name $seconds
  if (-not $e -or $e.Current.NativeWindowHandle -eq 0) { return $false }
  [void][RageWin]::PostMessage([IntPtr]$e.Current.NativeWindowHandle, 0xF5, [IntPtr]::Zero, [IntPtr]::Zero)   # BM_CLICK
  return $true
}
# Closes message boxes of the process: every visible window that is neither the main window nor a named tool window.
function Close-AppDialogs([int]$processId, [IntPtr]$mainWindow, [string[]]$keep) {
  $closed = @()
  foreach ($line in [RageWin]::Windows([uint32]$processId)) {
    $handle, $class, $title = $line -split '\|', 3
    if ([IntPtr][long]$handle -eq $mainWindow -or ($keep -contains $title) -or $class -like 'tooltips*' -or $class -like '*hint*') { continue }
    [void][RageWin]::PostMessage([IntPtr][long]$handle, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_CLOSE
    $closed += "$class '$title'"
  }
  return $closed
}

# Asks the app to copy its MCP config, returns the server entry and puts the user's clipboard back at once.
function Get-McpConfig($app) {
  $saved = Get-ClipboardSnapshot
  $text = ''
  try {
    try { [System.Windows.Forms.Clipboard]::Clear() } catch { }
    Invoke-Menu $app.Window 'MCP' 'Copy MCP Config*'
    for ($i = 0; $i -lt 50 -and $text -notlike '*mcpServers*'; $i++) { Start-Sleep -Milliseconds 200; $text = [System.Windows.Forms.Clipboard]::GetText() }
  } finally { Set-ClipboardSnapshot $saved }
  if ($text -notlike '*mcpServers*') {
    # what is on screen says why: with the clipboard held by another program the app shows an error instead.
    # The clipboard itself is not printed: it may hold something of the person's
    $seen = foreach ($line in [RageWin]::Windows([uint32]$app.Process.Id)) {
      $handle, $class, $title = $line -split '\|', 3
      $texts = if ($class -eq '#32770') { (Get-Children ([IntPtr][long]$handle) | ForEach-Object { [RageWin]::TextOf($_.Handle) }) -join ' ' }
      "$class '$title' $texts"
    }
    throw "the app did not copy its MCP config (clipboard text: $($text.Length) characters; windows: $($seen -join '; '))"
  }
  # the "copied" message box
  Start-Sleep -Milliseconds 500
  $null = Close-AppDialogs $app.Process.Id $app.Window @('RageEngine | MCP Manager', 'RageEngine | Dashboard')
  return ($text | ConvertFrom-Json).mcpServers.'rage-engine'
}
function Invoke-Mcp($server, [string]$method, $params = @{}) {
  $body = @{ jsonrpc = '2.0'; id = 1; method = $method; params = $params } | ConvertTo-Json -Depth 8 -Compress
  Invoke-RestMethod -Uri $server.url -Method Post -Headers @{ Authorization = $server.headers.Authorization } -ContentType 'application/json' -Body $body -TimeoutSec 10
}

# Visible children of a window as objects, for the controls UI Automation does not describe.
function Get-Children([IntPtr]$parent) {
  foreach ($line in [RageWin]::Children($parent)) {
    $v = $line -split '\|'
    [pscustomobject]@{ Handle = [IntPtr][long]$v[0]; Class = $v[1]; Left = [int]$v[2]; Top = [int]$v[3]; Width = [int]$v[4]; Height = [int]$v[5] }
  }
}

# PrintWindow renders only the target window, never other windows on screen.
function Save-WindowShot([IntPtr]$hw, [string]$path) {
  if ($hw -eq [IntPtr]::Zero) {
    # say what is on screen: a person at the desktop may have minimized or closed the windows
    $state = if ($app -and -not $app.Process.HasExited) { "main window minimized: $([RageWin]::IsIconic($app.Window)); visible: $(([RageWin]::Windows([uint32]$app.Process.Id)) -join '; ')" }
    Check "a window to picture as $(Split-Path $path -Leaf)" $false "(it is not there; $state)"
    return
  }
  $rc = New-Object RageWin+RECT; [void][RageWin]::GetWindowRect($hw, [ref]$rc)
  New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
  $bmp = New-Object System.Drawing.Bitmap ($rc.Right - $rc.Left), ($rc.Bottom - $rc.Top)
  $g = [System.Drawing.Graphics]::FromImage($bmp); $hdc = $g.GetHdc()
  [void][RageWin]::PrintWindow($hw, $hdc, 2); $g.ReleaseHdc($hdc)
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose()
}
