$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
$mutexPrefix = 'Local\FYLG.CampusLogin.Test.' + [guid]::NewGuid().ToString('N')
$eventSource = $mutexPrefix + '.Power'
foreach ($powerMode in 'Suspend','Resume') {
    $powerArgs = [Microsoft.Win32.PowerModeChangedEventArgs]::new($powerMode)
    New-Event -SourceIdentifier $eventSource -EventArguments @($null,$powerArgs) | Out-Null
    if ((Wait-CampusResume $eventSource) -ne ($powerMode -eq 'Resume')) { throw 'Only Windows resume should trigger a recheck' }
}
$configPath = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString() + '.xml')
$network = [pscustomobject]@{ Key='campus-1' }
$other = [pscustomobject]@{ Key='campus-2' }
$frames = [Collections.Queue]::new()
$frames.Enqueue(@{ Connection=$network; Resume=$false })
$frames.Enqueue(@{ Connection=$network; Resume=$false })
$frames.Enqueue(@{ Connection=$null; Resume=$false })
$frames.Enqueue(@{ Connection=$network; Resume=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$false })
$frames.Enqueue(@{ Connection=$other; Resume=$true })
$frames.Enqueue(@{ Connection=$other; Resume=$false })
$frame = $frames.Dequeue()
$checks = [Collections.Generic.List[string]]::new()
function Get-CampusConnection { $script:frame.Connection }
function Wait-CampusResume {
    if (!$frames.Count) { throw [OperationCanceledException]::new('Test complete') }
    $script:frame = $frames.Dequeue()
    $script:frame.Resume
}
function Invoke-CampusCheck { param($Attempts,$ExpectedConnection) $checks.Add($ExpectedConnection) }
try {
    [pscustomobject]@{Networks=@('FYLG-WIFI')} | Export-Clixml -LiteralPath $configPath
    try { Watch-CampusNetwork } catch [OperationCanceledException] { }
    if (($checks -join ',') -cne 'campus-1,campus-1,campus-2,campus-2') {
        throw ('Unexpected checks: ' + ($checks -join ','))
    }
    'PASS: startup, same network skipped, hotspot to campus, campus switch, resume'
} finally { [IO.File]::Delete($configPath) }
