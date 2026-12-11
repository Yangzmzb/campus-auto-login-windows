$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
$stateDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$statusPath = Join-Path $stateDir 'status.txt'
$mutexPrefix = 'Local\FYLG.CampusLogin.Test.' + [guid]::NewGuid().ToString('N')
$expected = '认证未通过：学校认证服务器连接超时。'
function Invoke-CampusLogin { $expected }
[IO.Directory]::CreateDirectory($stateDir) | Out-Null
try {
    [IO.Directory]::CreateDirectory($statusPath) | Out-Null
    try {
        if ((Invoke-CampusCheck 1) -cne $expected) { throw 'Logging error replaced the authentication result' }
    } finally { [IO.Directory]::Delete($statusPath) }
    if ((Invoke-CampusCheck 1) -cne $expected) { throw 'Unexpected authentication result' }
    if ((Get-Content -Raw -LiteralPath $statusPath) -notlike "*$expected") { throw 'Windows PowerShell cannot read the status text using default encoding' }
    'PASS: log write failure preserves the authentication result, and status text is readable by Windows PowerShell'
} finally {
    [IO.File]::Delete($statusPath)
    [IO.Directory]::Delete($stateDir)
}
