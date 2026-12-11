$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
$stateDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$configPath = Join-Path $stateDir 'account.xml'
$driver = {
    param($form)
    try {
        $form.Opacity = 0
        $list = $form.Controls.Find('Networks',$true)[0]
        if (($list.Lines -join ',') -cne $before) { throw 'Previously saved Wi-Fi names did not reload' }
        $form.Controls.Find('Account',$true)[0].Text = 'fixture'
        $form.Controls.Find('Password',$true)[0].Text = $password
        $form.Controls.Find('Provider',$true)[0].SelectedIndex = $providerIndex
        $list.Lines = [string[]]($after.Split(','))
        $form.AcceptButton.PerformClick()
        if ($form.DialogResult -ne 'OK') { throw $form.Controls.Find('Status',$true)[0].Text }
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

    $layoutDriver = {
        param($form)
        $font = $null
        try {
            $form.Opacity = 0
            $font = [Drawing.Font]::new($form.Font.FontFamily,[single](10 * $scale))
            $form.Font = $font
            $hint = $form.Controls.Find('Status',$true)[0]
            $hint.Text = '无法更新设置文件。请关闭占用文件的程序，或确认当前用户可以修改设置目录。'
            $form.PerformLayout()
            $hint.Parent.PerformLayout()
            $client = $form.RectangleToScreen($form.ClientRectangle)
            $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
            foreach ($name in 'Account','Password','Provider','Networks','Status') {
                $control = $form.Controls.Find($name,$true)[0]
                if (!$client.Contains($control.Parent.RectangleToScreen($control.Bounds))) { throw "$name is outside the window" }
            }
            $save = $form.AcceptButton
            $caption = [Windows.Forms.TextRenderer]::MeasureText($save.Text,$save.Font)
            $hintSize = $hint.GetPreferredSize([Drawing.Size]::new($hint.Width,0))
            if ($save.Width -lt $caption.Width -or $save.Height -lt $caption.Height -or $hint.Height -lt $hintSize.Height) {
                throw 'Button caption or error message is clipped'
            }
            if (!$area.Contains($save.Parent.RectangleToScreen($save.Bounds))) { throw 'Save button is outside the working area' }
        } catch { $script:layoutFailure = $_.Exception.Message }
        finally {
            $form.Close()
            if ($font) { $font.Dispose() }
        }
    }
    foreach ($scale in 1,1.25,1.5) {
        $script:layoutFailure = $null
        $null = Show-Settings -OnShown $layoutDriver
        if ($script:layoutFailure) { throw "Scaled layout at $scale failed: $script:layoutFailure" }
    }
    'PASS: settings controls and long error text fit at native DPI and with 125% and 150% test fonts'
} finally {
    [IO.File]::Delete($configPath)
    if ([IO.Directory]::Exists($stateDir)) { [IO.Directory]::Delete($stateDir) }
}
