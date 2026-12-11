$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
$mutexPrefix = 'Local\FYLG.CampusLogin.Test.' + [guid]::NewGuid().ToString('N')
$eventSource = $mutexPrefix + '.Power'
foreach ($powerMode in 'Suspend','Resume') {
    $powerArgs = [Microsoft.Win32.PowerModeChangedEventArgs]::new($powerMode)
    New-Event -SourceIdentifier $eventSource -EventArguments @($null,$powerArgs) | Out-Null
    if ((Wait-CampusResume $eventSource) -ne ($powerMode -eq 'Resume')) { throw 'Only Windows resume should trigger a recheck' }
}
Initialize-CampusWindowsApi
$nativeResume = [FylgCampus.ResumeNotification]::new()
try {
    $callback = $nativeResume.GetType().GetMethod('OnPowerEvent',[Reflection.BindingFlags]'Instance,NonPublic')
    [void]$callback.Invoke($nativeResume,@([IntPtr]::Zero,[uint32]4,[IntPtr]::Zero))
    [void]$callback.Invoke($nativeResume,@([IntPtr]::Zero,[uint32]18,[IntPtr]::Zero))
    if (!(Wait-CampusResume $eventSource $nativeResume)) { throw 'Native resume callback did not signal the watcher' }
    [void]$callback.Invoke($nativeResume,@([IntPtr]::Zero,[uint32]7,[IntPtr]::Zero))
    if ($nativeResume.Wait(0)) { throw 'Duplicate native resume notification' }
} finally { $nativeResume.Dispose() }
$configPath = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString() + '.xml')
$network = [pscustomobject]@{ Key='campus-1';Profile='FYLG-WIFI' }
$other = [pscustomobject]@{ Key='campus-2';Profile='Dorm-WiFi' }
$frames = [Collections.Queue]::new()
$frames.Enqueue(@{ Connection=$network; Resume=$false; Time=0 })
$frames.Enqueue(@{ Connection=$network; Resume=$false; Time=5 })
$frames.Enqueue(@{ Connection=$null; Resume=$false; Time=10 })
$frames.Enqueue(@{ Connection=$network; Resume=$false; Time=15 })
$frames.Enqueue(@{ Connection=$network; Resume=$false; Time=30 })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=35 })
$frames.Enqueue(@{ Connection=$other; Resume=$true; Time=70 })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=75 })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=130; Online=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=190; Online=$true })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=250; Online=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=310; Online=$false; Reject=$true })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=370; Online=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=430; Online=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=490; Online=$true })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=550; Online=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$false; Time=610; Online=$false })
$frames.Enqueue(@{ Connection=$null; Resume=$false; Time=670 })
$frame = $frames.Dequeue()
$checks = [Collections.Generic.List[string]]::new()
$probes = [Collections.Generic.List[int]]::new()
function Get-CampusConnection { $script:frame.Connection }
function Get-CampusMonotonicSeconds { $script:frame.Time }
function Get-CampusState {
    param($Connection)
    $probes.Add($script:frame.Time)
    if ($script:frame.Online) { 'Online' } else { 'LoginNeeded' }
}
function Wait-CampusResume {
    if (!$frames.Count) { throw [OperationCanceledException]::new('Test complete') }
    $script:frame = $frames.Dequeue()
    $script:frame.Resume
}
function Invoke-CampusCheck {
    param($Attempts,$ExpectedConnection)
    $checks.Add("$ExpectedConnection@$($script:frame.Time)")
    if ($script:frame.Reject) { '认证未通过：学校拒绝认证（返回码 1）。' }
}
function New-Object {
    param([string]$TypeName)
    if ($TypeName -ne 'Windows.Forms.NotifyIcon') { throw "Unexpected object type $TypeName" }
    $icon=[pscustomobject]@{Icon=$null;Text='';Visible=$false}
    $icon | Add-Member ScriptMethod ShowBalloonTip { }
    $icon | Add-Member ScriptMethod Dispose { }
    $icon
}
try {
    [pscustomobject]@{Networks=@('FYLG-WIFI')} | Export-Clixml -LiteralPath $configPath
    try { Watch-CampusNetwork } catch [OperationCanceledException] { }
    if (($checks -join ',') -cne 'campus-1@0,campus-1@30,campus-2@35,campus-2@70,campus-2@310,campus-2@610') {
        throw ('Unexpected checks: ' + ($checks -join ','))
    }
    if (($probes -join ',') -cne '130,190,250,310,370,430,490,550,610') { throw 'Unexpected scheduled probes or probe outside campus' }
    'PASS: native resume, reconnection cooldown, and recovery after two consecutive failed Internet checks'
} finally { [IO.File]::Delete($configPath) }
