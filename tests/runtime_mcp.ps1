# Drives the real RageEngine exe: MCP server through its menu (Win32 messages), protocol checks, the
# access dialog and every tool group against a test process, 64 and 32 bit (runtime_mcp_flows.py), the
# stdio bridge config the Manager copies, the Manager,
# dashboard and settings windows, restart, start/stop cycles, a busy port and closing the application
# while a client is talking to it. The app gets throw-away APPDATA, LOCALAPPDATA and tables folders.
# Screenshots go to %TEMP%\rageengine-shots unless -UpdateScreenshots is given.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe",
      [switch]$UpdateScreenshots, [int]$Cycles = 10, [int]$CloseRuns = 10)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"
$exePath = (Resolve-Path $Exe).Path
$temp = Join-Path $env:TEMP 'rageengine-shots'
$docs = if ($UpdateScreenshots) { Join-Path $PSScriptRoot '..\docs\screenshots' } else { $temp }
$manager = 'RageEngine | MCP Manager'
$dashboard = 'RageEngine | Dashboard'
$analyzeBox = 'analyze: allow static PE analysis of files on disk, buffer inspection, snapshot diff'
$writeBox = 'write_workspace: allow bookmarks and snapshots to be created by clients'

function Get-Workspace($server) { @((Get-Data $server 'get_status').access.workspace_levels) }
function Get-Data($server, [string]$tool, $arguments = @{}) { (Invoke-Mcp $server 'tools/call' @{ name = $tool; arguments = $arguments }).result.structuredContent }
function Test-Menu([IntPtr]$h, [string]$like) { [bool]((Get-MenuItems $h 'MCP').Keys | Where-Object { $_ -like $like }) }
function Window([string]$title) { [RageWin]::ByTitle([uint32]$app.Process.Id, $title) }
# the category tree is drawn by the LCL (UI Automation cannot see its nodes): drive it with the keyboard
function Select-Page([int]$index) {
  $tree = Get-Children (Window $manager) | Where-Object { $_.Class -eq 'Window' } | Sort-Object Width | Select-Object -First 1
  if (-not $tree) { return $false }
  [RageWin]::Press($tree.Handle, 0x24)                                   # Home
  for ($n = 0; $n -lt $index; $n++) { [RageWin]::Press($tree.Handle, 0x28) }   # Down
  Start-Sleep -Milliseconds 700
  return $true
}
function Get-Lists { @(Get-Children (Window $manager) | Where-Object { $_.Class -eq 'SysListView32' } | Sort-Object Top) }

Assert-RageIdle 18337
# the program the AI client works on, with known contents
$work = Join-Path $env:TEMP 'rageengine-mcp-live'
$work32 = Join-Path $env:TEMP 'rageengine-mcp-live32'
Remove-Item -Recurse -Force $work, $work32 -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force "$work\bin", "$work\tables", "$work32\bin", "$work32\tables" | Out-Null
foreach ($t in @(@($work, 'x86_64', 'win64'), @($work32, 'i386', 'win32'))) {
  & 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe' "-P$($t[1])" "-T$($t[2])" -Mobjfpc -Sh -B "-FE$($t[0])\bin" "-FU$($t[0])\bin" "$PSScriptRoot\target\rage_target.pas" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "rage_target ($($t[1])) does not compile" }
}
$oldTables = $env:RAGEENGINE_TABLES_DIR; $oldToken = $env:RAGEENGINE_MCP_TOKEN
$env:RAGEENGINE_TABLES_DIR = "$work\tables"; $env:RAGEENGINE_MCP_TOKEN = $null
function SessionFile([string]$appData) { Join-Path $appData 'local\RageEngine\mcp-session.json' }
$registry = Backup-RageRegistry
$app = $null; $blocker = $null; $poller = $null; $idle = $null
try {
  # Isolated APPDATA: tests never read or write the user's settings; grant prompts are off so clicks do not block.
  $data = New-TestAppData 'rage-appdata-runtime' '{"format":"rageengine-settings","schema_version":2,"values":{"security.confirm_grants":false,"general.show_dashboard":true}}'
  $app = Start-Rage $exePath $data
  $session = SessionFile $data
  $h = $app.Window
  Start-Sleep -Seconds 2
  Check 'the dashboard opens at startup' (Wait-Until { (Window $dashboard) -ne [IntPtr]::Zero })
  Save-WindowShot $h (Join-Path $docs 'main-window.png')

  # ---- protocol, read-only ---------------------------------------------------------------------
  Invoke-Menu $h 'MCP' 'Start MCP*'
  Check 'server listens after the menu start' (Wait-Until { Test-PortListening 18337 })
  $server = Get-McpConfig $app
  Check 'session file written for the bridge' ((Wait-Until { Test-Path $session } 3) -and
    ("Bearer $((Get-Content $session -Raw | ConvertFrom-Json).token)" -eq $server.headers.Authorization))
  & python -I "$PSScriptRoot\runtime_mcp_check.py" $session
  Check 'protocol checks' ($LASTEXITCODE -eq 0)

  # ---- access dialog, every tool group, revocation ----------------------------------------------
  & python -I "$PSScriptRoot\runtime_mcp_flows.py" $session $app.Process.Id "$work\bin\rage_target.exe" $work
  Check 'access and tool flows' ($LASTEXITCODE -eq 0)
  Check 'the application still answers' (-not $app.Process.HasExited -and [RageWin]::Responds($h, 3000))

  # ---- permissions through the Manager checkboxes ----------------------------------------------
  Invoke-Menu $h 'MCP' 'MCP Manager*'
  Check 'Manager window opens' (Wait-Until { (Window $manager) -ne [IntPtr]::Zero })
  Check 'analyze checkbox clicked' (Invoke-AppButton $app.Process.Id $analyzeBox)
  Check 'write_workspace checkbox clicked' (Invoke-AppButton $app.Process.Id $writeBox)
  Check 'grants applied' (Wait-Until { (Get-Workspace $server).Count -eq 2 })
  Save-WindowShot (Window $manager) (Join-Path $docs 'mcp-manager-server.png')

  # ---- the stdio bridge as the Manager configures a client -------------------------------------
  $saved = Get-ClipboardSnapshot
  $text = ''
  try {
    try { [System.Windows.Forms.Clipboard]::Clear() } catch { }
    Check 'bridge config button clicked' (Invoke-AppButton $app.Process.Id 'Copy stdio bridge config')
    for ($i = 0; $i -lt 50 -and $text -notlike '*mcpServers*'; $i++) { Start-Sleep -Milliseconds 200; $text = [System.Windows.Forms.Clipboard]::GetText() }
  } finally { Set-ClipboardSnapshot $saved }
  $bridge = if ($text -like '*mcpServers*') { ($text | ConvertFrom-Json).mcpServers.'rage-engine' }
  $native = Join-Path (Split-Path $exePath) 'rageengine-mcp-bridge.exe'
  Check 'it names the native bridge beside the program' ($bridge.command -eq $native -and (Test-Path $native)) $bridge.command
  if ($bridge.command -eq $native) {
    $lines = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}',
      '{"jsonrpc":"2.0","method":"notifications/initialized"}',
      '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_status","arguments":{}}}',
      '{"jsonrpc":"2.0","id":3,"method":"tools/list"}'
    $oldLocal = $env:LOCALAPPDATA; $env:LOCALAPPDATA = Join-Path $data 'local'
    try { $replies = @($lines | & $bridge.command @($bridge.args) | ForEach-Object { $_ | ConvertFrom-Json }) }
    finally { $env:LOCALAPPDATA = $oldLocal }
    $status = ($replies | Where-Object { $_.id -eq 2 }).result.structuredContent
    Check 'the copied config reaches the running server through the bridge' ($status.server.port -eq 18337 -and
      ($replies | Where-Object { $_.id -eq 1 }).result.protocolVersion -eq '2025-06-18') ($replies | ConvertTo-Json -Depth 4 -Compress)
    $tools = @(($replies | Where-Object { $_.id -eq 3 }).result.tools)
    Check 'with every tool listed' ($tools.Count -eq 69) "($($tools.Count) tools)"
  }
  & python -I "$PSScriptRoot\runtime_mcp_perm_check.py" $session
  Check 'permission checks' ($LASTEXITCODE -eq 0)

  Check 'access page' (Select-Page 3)
  # @(): a single list comes back as one object, which Windows PowerShell 5.1 gives no Count
  Check 'AI changes listed on it' (Wait-Until { $l = @(Get-Lists); $l.Count -eq 1 -and [RageWin]::ListCount($l[0].Handle) -gt 0 } 5)
  Save-WindowShot (Window $manager) (Join-Path $temp 'mcp-manager-access.png')

  # ---- dashboard and settings ------------------------------------------------------------------
  Check 'dashboard window present' ((Window $dashboard) -ne [IntPtr]::Zero)
  if ((Window $dashboard) -ne [IntPtr]::Zero) { Save-WindowShot (Window $dashboard) (Join-Path $docs 'dashboard.png') }
  Invoke-Menu $h 'RageEngine' 'RageEngine settings*'
  $seen = Wait-Until { (Window 'RageEngine settings') -ne [IntPtr]::Zero }
  Check 'settings window present' $seen
  if ($seen) {
    Save-WindowShot (Window 'RageEngine settings') (Join-Path $docs 'settings.png')
    [void][RageWin]::PostMessage((Window 'RageEngine settings'), 0x10, [IntPtr]::Zero, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 500
  }

  # ---- lists keep the selection while they refresh ---------------------------------------------
  foreach ($n in 1..105) { $null = Get-Data $server 'add_bookmark' @{ name = "bulk$n"; address = ('0x{0:X}' -f (4096 + $n)) } }
  Check 'workspace page' (Select-Page 2)
  Check 'bookmark and snapshot lists shown' (Wait-Until { (Get-Lists).Count -eq 2 })
  $total = (Get-Data $server 'list_bookmarks').total
  Check 'the list shows every bookmark, not the first 100' ($total -gt 100 -and [RageWin]::ListCount((Get-Lists)[0].Handle) -eq $total) "($([RageWin]::ListCount((Get-Lists)[0].Handle)) of $total)"
  Check 'the analysis export has them all' (@((Get-Data $server 'export_analysis').bookmarks.items).Count -eq $total)
  $list = (Get-Lists)[-1].Handle        # snapshots are below the bookmarks
  $count = [RageWin]::ListCount($list)
  Check 'snapshots are listed' ($count -ge 2) "($count)"
  [RageWin]::Press($list, 0x24); [RageWin]::Press($list, 0x28)   # Home, Down: the second row
  Check 'second snapshot selected' (Wait-Until { [RageWin]::ListSelected($list) -eq 1 } 3)
  # change both the log and the workspace while the row is selected
  $null = Get-Data $server 'save_snapshot' @{ name = 'late'; hex = 'aabbcc' }
  $null = Get-Data $server 'add_bookmark' @{ name = 'late'; address = '0x10' }
  Start-Sleep -Seconds 5
  Check 'new snapshot shown' ([RageWin]::ListCount($list) -eq $count + 1)
  Check 'selection survives 5 s of refreshes' ([RageWin]::ListSelected($list) -eq 1) "($([RageWin]::ListSelected($list)))"
  Check 'export button' (Invoke-AppButton $app.Process.Id 'Export snapshot')
  $dialog = Wait-Until { [bool](([RageWin]::Windows([uint32]$app.Process.Id)) -match '\|#32770\|Export snapshot') } 8
  Check 'the selected snapshot can be exported (save dialog)' $dialog (([RageWin]::Windows([uint32]$app.Process.Id)) -join '; ')
  $null = Close-AppDialogs $app.Process.Id $h @($manager, $dashboard)
  Start-Sleep -Milliseconds 800

  # ---- restart: new token, read-only again, log and workspace kept ------------------------------
  Check 'server page' (Select-Page 0)
  $before = Get-Data $server 'export_analysis'
  Check 'restart button' (Invoke-AppButton $app.Process.Id 'Restart (new token)')
  Start-Sleep -Seconds 1
  Check 'listening after restart' (Wait-Until { Test-PortListening 18337 })
  $old = $server.headers.Authorization
  $server = Get-McpConfig $app
  Check 'restart issues a new token' ($server.headers.Authorization -ne $old)
  Check 'restart is read-only' ((Get-Workspace $server).Count -eq 0) ((Get-Workspace $server) -join ',')
  $after = Get-Data $server 'export_analysis'
  Check 'bookmarks and snapshots survive the restart' (($after.bookmarks.total -eq $before.bookmarks.total) -and ($after.snapshots.snapshots.Count -eq $before.snapshots.snapshots.Count) -and $after.bookmarks.total -ge 2)
  $history = (Get-Data $server 'get_tool_history' @{ limit = 100 }).items
  Check 'audit log survives the restart' ([bool]($history | Where-Object { $_.tool -eq 'save_snapshot' }))

  # ---- stop / start cycles ----------------------------------------------------------------------
  $slow = 0
  for ($i = 1; $i -le $Cycles; $i++) {
    if ($i % 3 -eq 0) { $idle = New-Object System.Net.Sockets.TcpClient; $idle.Connect('127.0.0.1', 18337) }   # a silent client
    Invoke-Menu $h 'MCP' 'Stop MCP*'
    # the caption changes only after the stop returned and the queued command was processed
    if (-not (Wait-Until { (Test-Menu $h 'Start MCP*') -and -not (Test-PortListening 18337) } 3)) { $slow++ }
    if ($idle) { $idle.Close(); $idle = $null }
    if (-not [RageWin]::Responds($h, 2000)) { $slow++ }
    Invoke-Menu $h 'MCP' 'Start MCP*'
    if (-not (Wait-Until { (Test-Menu $h 'Stop MCP*') -and (Test-PortListening 18337) } 3)) { $slow++ }
    if ($i % 4 -eq 0) {
      $null = Invoke-AppButton $app.Process.Id 'Restart (new token)'
      Start-Sleep -Milliseconds 700
      if (-not (Wait-Until { Test-PortListening 18337 } 3)) { $slow++ }
    }
  }
  Check "$Cycles stop/start cycles: window responsive, port released each time" ($slow -eq 0) "($slow failures)"

  # ---- busy port: reported everywhere, and start works afterwards -------------------------------
  Invoke-Menu $h 'MCP' 'Stop MCP*'
  $null = Wait-Until { -not (Test-PortListening 18337) } 5
  $blocker = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 18337)
  $blocker.ExclusiveAddressUse = $true; $blocker.Start()
  $windows = { @([RageWin]::Windows([uint32]$app.Process.Id)).Count }
  $count = & $windows
  Invoke-Menu $h 'MCP' 'Start MCP*'
  Check 'menu start on a busy port shows an error box' (Wait-Until { (& $windows) -gt $count } 8)
  $closed = Close-AppDialogs $app.Process.Id $h @($manager, $dashboard)
  Check 'error box closed' ($closed.Count -ge 1) ($closed -join ';')
  Check 'menu still offers Start' (Wait-Until { Test-Menu $h 'Start MCP*' } 3)
  $null = Invoke-AppButton $app.Process.Id 'Start'
  Start-Sleep -Seconds 1
  Save-WindowShot (Window $manager) (Join-Path $temp 'busy-port-manager.png')
  $null = Invoke-AppButton $app.Process.Id 'Start MCP server'
  Start-Sleep -Seconds 1
  Save-WindowShot (Window $dashboard) (Join-Path $temp 'busy-port-dashboard.png')
  Check 'Manager and dashboard did not report a running server' (Test-Menu $h 'Start MCP*')
  $blocker.Stop(); $blocker = $null
  Invoke-Menu $h 'MCP' 'Start MCP*'
  Check 'start works once the port is free' (Wait-Until { (Test-Menu $h 'Stop MCP*') -and (Test-PortListening 18337) })
  $server = Get-McpConfig $app
  Check 'and answers' ((Get-Data $server 'get_status').server.port -eq 18337)
  Invoke-Menu $h 'MCP' 'Stop MCP*'
  Check 'stop removes the session file' (Wait-Until { -not (Test-Path $session) } 5)
  Stop-Rage $app.Process

  # ---- the same access and tool flows on a 32 bit process ----------------------------------------
  $data = New-TestAppData 'rage-appdata-32' '{"format":"rageengine-settings","schema_version":2,"values":{"security.confirm_grants":false,"general.show_dashboard":false,"mcp.autostart":true}}'
  $env:RAGEENGINE_TABLES_DIR = "$work32\tables"
  $app = Start-Rage $exePath $data
  $session = SessionFile $data
  Check 'server started' (Wait-Until { Test-Path $session } 20)
  & python -I "$PSScriptRoot\runtime_mcp_flows.py" $session $app.Process.Id "$work32\bin\rage_target.exe" $work32 x86
  Check 'access and tool flows, 32 bit target' ($LASTEXITCODE -eq 0)
  Stop-Rage $app.Process
  $env:RAGEENGINE_TABLES_DIR = "$work\tables"

  # ---- opt-in auto-approval: off by default, the warnings, script, revoke, the indicator ----------
  $data = New-TestAppData 'rage-appdata-auto' '{"values":{"mcp.autostart":true,"general.show_dashboard":false}}'
  $app = Start-Rage $exePath $data
  $session = SessionFile $data
  Check 'server started' (Wait-Until { Test-Path $session } 20)
  & python -I "$PSScriptRoot\runtime_mcp_flows.py" $session $app.Process.Id "$work\bin\rage_target.exe" $work auto
  Check 'auto-approval' ($LASTEXITCODE -eq 0)
  Stop-Rage $app.Process

  # ---- closing the application while the client holds a grant ------------------------------------
  $data = New-TestAppData 'rage-appdata-grant' '{"values":{"mcp.autostart":true,"general.show_dashboard":false}}'
  $app = Start-Rage $exePath $data
  $session = SessionFile $data
  Check 'server started' (Wait-Until { Test-Path $session } 20)
  & python -I "$PSScriptRoot\runtime_mcp_flows.py" $session $app.Process.Id "$work\bin\rage_target.exe" $work closing
  Check 'closing with a grant, watch and freeze' ($LASTEXITCODE -eq 0)
  Check 'the application ended cleanly' ($app.Process.WaitForExit(30000) -and $app.Process.ExitCode -eq 0)
  Stop-Rage $app.Process

  # ---- closing the application while a client is talking to the server --------------------------
  $data = New-TestAppData 'rage-appdata-close' '{"values":{"mcp.autostart":true}}'
  $session = SessionFile $data
  # The window must be gone within 5 s. The process itself is given 30 s: on a busy machine Windows can
  # take several seconds to tear a process of this size down, also without the server; the slowest is shown.
  $bad = @()
  $total = 0; $slowest = 0; $over5 = 0
  for ($i = 1; $i -le $CloseRuns; $i++) {
    $app = Start-Rage $exePath $data
    if (-not (Wait-Until { Test-PortListening 18337 })) { $bad += "run $i`: server not started"; Stop-Rage $app.Process; continue }
    $server = Get-McpConfig $app
    $env:RAGE_TEST_TOKEN = $server.headers.Authorization -replace '^Bearer ', ''
    if ($i % 2 -eq 0) { Invoke-Menu $app.Window 'MCP' 'MCP Manager*' }
    $out = Join-Path $data "poll-$i.txt"
    $talking = Join-Path $data "talking-$i"
    $poller = Start-Process python -ArgumentList '-I', "`"$PSScriptRoot\runtime_poll.py`"", $server.url, "`"$talking`"" -PassThru -NoNewWindow -RedirectStandardOutput $out
    # the load is counted from the client's first answer: on a busy machine Python alone can take seconds
    # to start, and the application was closed before the client had said anything
    if (-not (Wait-Until { Test-Path $talking } 30)) { $bad += "run $i`: the client got no answer in 30 s" }
    Start-Sleep -Milliseconds 1500
    $clock = [Diagnostics.Stopwatch]::StartNew()
    [void][RageWin]::PostMessage($app.Window, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_CLOSE
    if (-not (Wait-Until { $app.Process.HasExited -or ([RageWin]::Windows([uint32]$app.Process.Id)).Count -eq 0 } 5)) {
      $bad += "run $i`: windows still open after 5 s: $(([RageWin]::Windows([uint32]$app.Process.Id)) -join '; ')"
    }
    if (-not $app.Process.WaitForExit(30000)) {
      $bad += "run $i`: process still running after 30 s"
      Stop-Rage $app.Process
    } elseif ($app.Process.ExitCode -ne 0) { $bad += "run $i`: exit code $($app.Process.ExitCode)" }
    $slowest = [Math]::Max($slowest, $clock.ElapsedMilliseconds)
    if ($clock.ElapsedMilliseconds -gt 5000) { $over5++ }
    if (-not $poller.WaitForExit(30000)) { Stop-Process -Id $poller.Id -Force }
    $answered = 0; [void][int]::TryParse((Get-Content $out -Raw).Trim(), [ref]$answered)
    if ($answered -eq 0) { $bad += "run $i`: the client got no answer" }
    $total += $answered
    $poller = $null
    if (Test-Path $session) { $bad += "run $i`: session file left behind" }
  }
  Check "$CloseRuns closes under load: no error, clean exit ($total requests answered)" ($bad.Count -eq 0) ($bad -join ' | ')
  Write-Host "     slowest process exit $slowest ms; over 5 s: $over5 of $CloseRuns"
} finally {
  if ($blocker) { $blocker.Stop() }
  if ($idle) { $idle.Close() }
  if ($poller -and -not $poller.HasExited) { Stop-Process -Id $poller.Id -Force }
  if ($app) { Stop-Rage $app.Process }
  Get-Process -Name 'rage_target' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$work\*" -or $_.Path -like "$work32\*" } | Stop-Process -Force
  $env:RAGEENGINE_TABLES_DIR = $oldTables; $env:RAGEENGINE_MCP_TOKEN = $oldToken
  Restore-RageRegistry $registry
}
Write-Host $(if ($script:RageFails) { "runtime_mcp: $script:RageFails FAILED" } else { 'runtime_mcp: ALL PASS' })
exit $script:RageFails
