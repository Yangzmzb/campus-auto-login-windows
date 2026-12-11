$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
$stateDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$configPath = Join-Path $stateDir 'account.xml'
$driver = {
    param($form)
    try {
        $form.Opacity = 0
        $list = $form.Controls['Networks']
        if (($list.Lines -join ',') -cne $before) { throw 'Previously saved Wi-Fi names did not reload' }
        $form.Controls['Account'].Text = 'fixture'
        $form.Controls['Password'].Text = $password
        $form.Controls['Provider'].SelectedIndex = $providerIndex
        $list.Lines = [string[]]($after.Split(','))
        $form.AcceptButton.PerformClick()
        if ($form.DialogResult -ne 'OK') { throw $form.Controls['Status'].Text }
    } catch {
        $script:failure = $_.Exception.Message
        $form.Close()
    }
}
$cases = @(
    @{Before='FYLG-WIFI'; After='FYLG-WIFI,Dorm-WiFi'; Input='fixture-password'; Password='fixture-password'; Provider=1}
    @{Before='FYLG-WIFI,Dorm-WiFi'; After='Dorm-WiFi'; Input=''; Password='fixture-password'; Provider=2}
    @{Before='Dorm-WiFi'; After='FYLG-WIFI'; Input='fixture-new-password'; Password='fixture-new-password'; Provider=3}
)
try {
    foreach ($case in $cases) {
        $before=$case.Before
        $after=$case.After
        $password=$case.Input
        $providerIndex=$case.Provider
        if (!(Show-Settings -OnShown $driver)) {throw "Settings failed: $script:failure"}
        $data = Import-Clixml -LiteralPath $configPath
        if (($data.Networks -join ',') -cne $after -or $data.Provider -ne @($providers.Keys)[$providerIndex] -or
            $data.Credential.GetNetworkCredential().Password -cne $case.Password) {throw 'Configuration did not round-trip'}
        if ([IO.File]::ReadAllText($configPath).Contains($case.Password)) {throw 'Password stored in plaintext'}
    }
    $oldHash = (Get-FileHash -LiteralPath $configPath).Hash
    $handle = [IO.File]::Open($configPath,'Open','Read','Read')
    try {
        $before='FYLG-WIFI'
        $after='Blocked-WiFi'
        $password=''
        if ((Show-Settings -OnShown $driver) -or $script:failure -notlike '*无法更新设置文件*') {
            throw 'A locked setting file should report save failure'
        }
    } finally { $handle.Dispose() }
    if ((Get-FileHash -LiteralPath $configPath).Hash -ne $oldHash -or (Get-ChildItem -LiteralPath $stateDir -Filter '*.tmp')) {
        throw 'Failed save changed the old file or left an encrypted staging file'
    }
    'PASS: exact production form, first save, existing settings, new password, locked-file recovery'
} finally {
    [IO.File]::Delete($configPath)
    if ([IO.Directory]::Exists($stateDir)) { [IO.Directory]::Delete($stateDir) }
}
