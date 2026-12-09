$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
[IO.Directory]::CreateDirectory($tempRoot) | Out-Null
$state = Join-Path $tempRoot 'account.xml'
$testScript = Join-Path $tempRoot 'TestSettings.ps1'
$trigger = '    try { return ($form.ShowDialog()'
$click = @'
    $form.Opacity = 0
    $form.Add_Shown({
        try {
            if ($saved) {
                if (($networksBox.Lines -join ',') -ne 'FYLG-WIFI,Dorm-WiFi') {throw 'Saved list did not reload'}
                $networksBox.Lines = @('Dorm-WiFi')
            } else {
                if (($networksBox.Lines -join ',') -cne 'FYLG-WIFI') {throw 'Unexpected initial list'}
                $inputs[0].Text = 'fixture'
                $inputs[1].Text = 'fixture-password'
                $inputs[2].SelectedIndex = 1
                $networksBox.Lines = @('FYLG-WIFI','Dorm-WiFi')
            }
            $save.PerformClick()
            if ($form.DialogResult -ne 'OK') {throw $hint.Text}
        } catch { $script:failure = $_.Exception.Message; $form.Close() }
    })
'@
try {
    Copy-Item (Join-Path $source 'school.json') $tempRoot
    $code = [IO.File]::ReadAllText((Join-Path $source 'CampusLogin.ps1'))
    $code = $code.Replace("Join-Path `$env:LOCALAPPDATA 'CampusLogin-DrCOM'", '$PSScriptRoot')
    $code = $code.Substring(0,$code.IndexOf("if (`$MyInvocation.InvocationName -eq '.')"))
    $code = $code.Replace($trigger,$click + [Environment]::NewLine + $trigger)
    $code += 'if (!(Show-Settings)) {throw "Settings test failed: $script:failure"}'
    [IO.File]::WriteAllText($testScript,$code,(New-Object Text.UTF8Encoding($true)))
    foreach ($expected in 'FYLG-WIFI,Dorm-WiFi','Dorm-WiFi') {
        & (Join-Path $PSHOME 'powershell.exe') -NoProfile -STA -File $testScript
        if ($LASTEXITCODE -ne 0) {throw 'Settings test failed'}
        $data = Import-Clixml $state
        if (($data.Networks -join ',') -cne $expected -or $data.Credential.GetNetworkCredential().Password -cne 'fixture-password') {throw 'Settings not preserved'}
        if ([IO.File]::ReadAllText($state).Contains('fixture-password')) {throw 'Password stored in plaintext'}
    }
    'PASS: initial default, custom Wi-Fi, saved password, edit and reload'
} finally {
    foreach ($file in $state,$testScript,(Join-Path $tempRoot 'school.json')) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($tempRoot)
}
