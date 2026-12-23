# Launches the real exe with a throw-away APPDATA holding a settings file, and checks that the settings
# are obeyed, that a broken or locked file falls back to defaults, the grant prompt, where main.lua is
# loaded from, the command palette, the DPI option, the menus and trainer mode.
param([string]$Exe = "$PSScriptRoot\..\RageEngine\bin\RageEngine-x86_64.exe")
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\runtime_common.ps1"
$exePath = (Resolve-Path $Exe).Path
$manager = 'RageEngine | MCP Manager'
$dashboard = 'RageEngine | Dashboard'
$analyzeBox = 'analyze: allow static PE analysis of files on disk, buffer inspection, snapshot diff'

function Window([string]$title) { [RageWin]::ByTitle([uint32]$app.Process.Id, $title) }
function WindowList { ([RageWin]::Windows([uint32]$app.Process.Id)) -join '; ' }
function Run-App([string]$json, [scriptblock]$body, [string]$workDir) {
  $data = New-TestAppData 'rage-appdata-test' $json
  $script:app = Start-Rage $exePath $data $workDir
  try { Start-Sleep -Seconds 3; & $body } finally { Stop-Rage $script:app.Process }
}

Assert-RageIdle 18337, 19555, 19556
$registry = Backup-RageRegistry
$app = $null; $lock = $null; $trainer = $null
try {
  # 1) valid file: autostart on port 19555, dashboard off
  Run-App '{"format":"rageengine-settings","schema_version":2,"values":{"mcp.port":19555,"mcp.autostart":true,"general.show_dashboard":false}}' {
    Check 'dashboard suppressed by setting' ((Window $dashboard) -eq [IntPtr]::Zero)
    $srv = Get-McpConfig $app
    Check 'autostart used the configured port' ($srv.url -eq 'http://127.0.0.1:19555/mcp')
    $r = (Invoke-Mcp $srv 'tools/call' @{ name = 'get_status'; arguments = @{} }).result.structuredContent
    Check 'server answers on 19555' ($r.server.port -eq 19555)
    Invoke-Menu $app.Window 'MCP' 'MCP Manager*'
    Check 'the Manager shows the configured port' ([bool](Find-AppElement $app.Process.Id '19555'))
    # an entry for each tutorial that is beside the exe (scripts\build.ps1), none for the others
    $help = Get-MenuItems $app.Window 'Help'
    $expected = @{ 'Tutorial-x86_64.exe' = 'RageEngine Tutorial (x86_64)*'; 'Tutorial-i386.exe' = 'RageEngine Tutorial'
      'gtutorial-x86_64.exe' = 'RageEngine Tutorial Games*' }
    $wrong = foreach ($file in $expected.Keys) {
      $there = Test-Path (Join-Path (Split-Path $exePath) $file)
      if ($there -ne [bool](@($help.Keys) -like $expected[$file])) { "$file there=$there" }
    }
    Check 'the Help menu offers the tutorials that are there' ($help.Count -gt 0 -and -not $wrong) "$($wrong -join ', ') / $($help.Keys -join ' | ')"
  }

  # 2) legacy v1 nested file is migrated
  Run-App '{"schema_version":1,"mcp":{"port":19556,"autostart":true},"show_dashboard":false}' {
    $srv = Get-McpConfig $app
    Check 'v1 settings migrated (port 19556)' ($srv.url -eq 'http://127.0.0.1:19556/mcp')
  }

  # 3) corrupt file: app still starts, defaults apply (no dashboard, server stopped, default port)
  Run-App '{"values": {' {
    Check 'corrupt file: app alive' (-not $app.Process.HasExited)
    Check 'corrupt file: defaults (no dashboard, server stopped)' (((Window $dashboard) -eq [IntPtr]::Zero) -and -not (Test-PortListening 18337))
    Invoke-Menu $app.Window 'MCP' 'Start MCP*'
    Check 'corrupt file: default port' (Wait-Until { Test-PortListening 18337 })
  }

  # 4) a settings file held open by another program: same, no crash
  $data = New-TestAppData 'rage-appdata-locked' '{"values":{"mcp.autostart":true,"mcp.port":19555,"general.show_dashboard":true}}'
  $lock = [IO.File]::Open("$data\RageEngine\settings.json", 'Open', 'Read', 'None')
  $app = Start-Rage $exePath $data
  Start-Sleep -Seconds 3
  Check 'locked settings file: app starts with defaults' ([RageWin]::Responds($app.Window, 3000) -and
    ((Window $dashboard) -eq [IntPtr]::Zero) -and -not (Test-PortListening 19555))
  Stop-Rage $app.Process
  $lock.Close(); $lock = $null

  # 5) default confirm_grants=true: the Manager asks before granting; No keeps it off, Yes grants
  Run-App '{"values":{"mcp.autostart":true,"general.show_dashboard":false}}' {
    $srv = Get-McpConfig $app
    # every tool is always listed; the grant decides whether a call is allowed
    function AnalyzeAllowed { -not (Invoke-Mcp $srv 'tools/call' @{ name = 'inspect_buffer'; arguments = @{ hex = '00' } }).result.isError }
    Invoke-Menu $app.Window 'MCP' 'MCP Manager*'
    Check 'Manager window opens' (Wait-Until { (Window $manager) -ne [IntPtr]::Zero })
    Check 'analyze tools refused before any grant' (-not (AnalyzeAllowed))
    Check 'analyze checkbox found' (Invoke-AppButton $app.Process.Id $analyzeBox)
    Start-Sleep -Seconds 1
    Check 'confirmation prompt shown' (Invoke-AppButton $app.Process.Id 'No')
    Start-Sleep -Seconds 1
    Check 'answering No keeps the permission off' (-not (AnalyzeAllowed))
    Check 'second click found' (Invoke-AppButton $app.Process.Id $analyzeBox)
    Start-Sleep -Seconds 1
    Check 'second prompt shown' (Invoke-AppButton $app.Process.Id 'Yes')
    Check 'answering Yes grants it' (Wait-Until { AnalyzeAllowed })
  }

  # 6) main.lua comes from the program folder only; starting elsewhere shows no error
  $cwd = New-TestAppData 'rage-cwd-test' $null
  $marker = Join-Path $cwd 'planted-ran.txt'
  Set-Content "$cwd\main.lua" "local f=io.open([[$marker]],'w') f:write('main') f:close()"
  Set-Content "$cwd\defines.lua" "local f=io.open([[$marker]],'w') f:write('defines') f:close()"
  Run-App '{"values":{"general.show_dashboard":false}}' {
    Check 'planted main.lua / defines.lua not executed' (-not (Test-Path $marker))
    Check 'started from another folder without error boxes' (@([RageWin]::Windows([uint32]$app.Process.Id)).Count -eq 1) (WindowList)
  } $cwd

  # 7) the command palette is gone before its command runs
  Run-App '{"values":{"general.show_dashboard":false}}' {
    Invoke-Menu $app.Window 'RageEngine' 'Command palette*'
    Check 'palette opens' (Wait-Until { (Window 'Command palette') -ne [IntPtr]::Zero })
    $edit = Get-Children (Window 'Command palette') | Where-Object { $_.Class -eq 'Edit' } | Select-Object -First 1
    foreach ($c in 'rageengine settings'.ToCharArray()) { [void][RageWin]::PostMessage($edit.Handle, 0x102, [IntPtr][int]$c, [IntPtr]1) }
    Start-Sleep -Milliseconds 700
    [RageWin]::Key($edit.Handle, 0x0D)
    Check 'the chosen command runs' (Wait-Until { (Window 'RageEngine settings') -ne [IntPtr]::Zero })
    Check 'with the palette already closed' ((Window 'Command palette') -eq [IntPtr]::Zero) (WindowList)
  }

  # 8) "DPI Aware" from RageEngine's own registry key is obeyed
  New-Item -Path 'HKCU:\Software\RageEngine' -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'DPI Aware' -Value 0 -Type DWord
  Run-App '{"values":{"general.show_dashboard":false}}' {
    Check 'DPI option off: main window not DPI aware' ([RageWin]::DpiAwareness($app.Window) -eq 0)
  }
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'DPI Aware' -Value 1 -Type DWord
  Run-App '{"values":{"general.show_dashboard":false}}' {
    Check 'DPI option on: main window DPI aware' ([RageWin]::DpiAwareness($app.Window) -eq 1)
  }

  # 9) exe trainer generator: the standalone size needs a stage that is not shipped
  New-Item -Path 'HKCU:\Software\RageEngine' -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\RageEngine' -Name 'LuaScriptAction' -Value 0 -Type DWord   # run the table script unasked
  $data = New-TestAppData 'rage-appdata-generator' '{"values":{"general.show_dashboard":false}}'
  Set-Content "$data\gen.CT" '<?xml version="1.0" encoding="utf-8"?><CheatTable><LuaScript>createTimer(1500, function() saveTable(os.getenv(''APPDATA'')..''\\out.EXE'') end)</LuaScript></CheatTable>'
  $app = Start-Rage $exePath $data $data "`"$data\gen.CT`""
  $gigantic = Find-AppElement $app.Process.Id 'Gigantic (component not included)' 20
  Check 'trainer generator: standalone size disabled and explained' ($gigantic -and -not $gigantic.Current.IsEnabled) (WindowList)
  Stop-Rage $app.Process

  # 10) a trainer starts neither the server nor the dashboard
  $data = New-TestAppData 'rage-appdata-trainer' '{"values":{"mcp.autostart":true,"general.show_dashboard":true}}'
  Set-Content "$data\t.CETRAINER" '<?xml version="1.0" encoding="utf-8"?><CheatTable><LuaScript>f=createForm() f.Caption=''trainer-test''</LuaScript></CheatTable>'
  $old = $env:APPDATA; $env:APPDATA = $data
  try { $trainer = Start-Process $exePath -WorkingDirectory $data -ArgumentList "`"$data\t.CETRAINER`"" -PassThru } finally { $env:APPDATA = $old }
  Start-Sleep -Seconds 7
  Check 'trainer is running' (-not $trainer.HasExited)
  Check 'trainer: no MCP server' (-not (Test-PortListening 18337))
  Check 'trainer: no dashboard' ([RageWin]::ByTitle([uint32]$trainer.Id, $dashboard) -eq [IntPtr]::Zero)
  Stop-Rage $trainer
} finally {
  if ($lock) { $lock.Close() }
  if ($trainer) { Stop-Rage $trainer }
  if ($app) { Stop-Rage $app.Process }
  Restore-RageRegistry $registry
}
Write-Host $(if ($script:RageFails) { "runtime_settings: $script:RageFails FAILED" } else { 'runtime_settings: ALL PASS' })
exit $script:RageFails
