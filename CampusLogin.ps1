param([ValidateSet('Run','Setup','Check','Watch')][string]$Mode = 'Setup')
$ErrorActionPreference = 'Stop'
# A launcher may pass module paths from a different PowerShell edition.
$env:PSModulePath = [IO.Path]::Combine($PSHOME,'Modules') + ';' + $env:PSModulePath
$school = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $PSScriptRoot 'school.json') | ConvertFrom-Json
$portal = $school.portal
$campusProfiles = @($school.networks)
$stateDir = Join-Path $env:LOCALAPPDATA 'CampusLogin-DrCOM'
$configPath = Join-Path $stateDir 'account.xml'
$mutexPrefix = 'Local\FYLG.CampusLogin'
$providers = [ordered]@{}
foreach ($item in $school.providers.PSObject.Properties) { $providers[$item.Name] = [string]$item.Value }

function Get-CampusConnection {
    $route = @(Find-NetRoute -RemoteIPAddress ([uri]$portal).Host -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress } | Select-Object -First 1)
    if (!$route.Count) { return }
    $index = $route[0].InterfaceIndex
    $profile = Get-NetConnectionProfile -InterfaceIndex $index -ErrorAction SilentlyContinue
    if ($profile.Name -cnotin $campusProfiles) { return }
    $ip = $route[0].IPAddress
    $mac = (Get-NetAdapter -InterfaceIndex $index).MacAddress -replace '[-:]',''
    if ($mac -match '^[0-9A-Fa-f]{12}$') {
        [pscustomobject]@{ IP=$ip; Mac=$mac; Profile=$profile.Name; Key="$index/$ip/$mac/$($profile.Name)" }
    }
}

function Get-CampusAdapter {
    $connection = Get-CampusConnection
    if (!$connection) { return }
    $encodedIP = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($connection.IP))
    $config = Get-PortalResult ':801/eportal/portal/page/loadConfig' @{
        wlan_user_ip=$encodedIP; wlan_vlan_id=0; wlan_ac_ip=''
    }
    if ($config.data.program_index -cne $school.programIndex -or [string]$config.data.login_method -ne '1') {
        throw [NotSupportedException]::new('Campus portal profile mismatch')
    }
    $connection
}

function Read-Direct([string]$Address) {
    $request = [Net.HttpWebRequest]::Create($Address)
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Timeout = 5000
    $request.ReadWriteTimeout = 5000
    $response = $request.GetResponse()
    try {
        if ([int]$response.StatusCode -ne 200) { throw '响应状态异常' }
        $reader = New-Object IO.StreamReader($response.GetResponseStream())
        try { $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $response.Dispose() }
}

function Get-PortalResult([string]$Path, [System.Collections.IDictionary]$Fields) {
    $query = foreach ($key in $Fields.Keys) {
        $key + '=' + [uri]::EscapeDataString([string]$Fields[$key])
    }
    $raw = Read-Direct ($portal + $Path + '?callback=dr1003&' + ($query -join '&') + '&v=' + [DateTime]::UtcNow.Ticks)
    if ($raw -notmatch '(?s)^\s*dr1003\s*\(\s*(\{.*\})\s*\)\s*;?\s*$') { throw '无法识别学校认证响应' }
    $Matches[1] | ConvertFrom-Json
}

function Get-CampusState {
    $state = Get-PortalResult '/drcom/chkstatus' @{}
    if ([string]$state.result -eq '1') { return 'Online' }
    if ([string]$state.result -ne '0') { throw '无法确认认证状态' }
    try {
        if ((Read-Direct 'https://www.msftconnecttest.com/connecttest.txt').Trim() -eq 'Microsoft Connect Test') { return 'Online' }
    } catch { }
    try {
        if ((Read-Direct 'https://www.baidu.com/') -match '(?i)<html\b') { return 'Online' }
    } catch { }
    'LoginNeeded'
}

function Get-ConnectivityRedirect {
    $probe = [Net.HttpWebRequest]::Create('http://www.msftconnecttest.com/connecttest.txt')
    $probe.Proxy = $null
    $probe.AllowAutoRedirect = $false
    $probe.Timeout = 4000
    try {
        $response = $probe.GetResponse()
        try { $response.Headers['Location'] } finally { $response.Dispose() }
    } catch [Net.WebException] { }
}

function Get-AccessController($Adapter) {
    # Controller parameters are sent by the school portal in its redirect.
    $controller = @{IP=''; Name=''}
    if ($Adapter.Profile -ceq $school.controller.network) {
        $controller = @{IP=$school.controller.ip; Name=$school.controller.name}
    }
    $url = $null
    $location = Get-ConnectivityRedirect
    if ([uri]::TryCreate([string]$location,[UriKind]::Absolute,[ref]$url) -and
        $url.GetLeftPart([UriPartial]::Authority) -eq $portal -and $url.AbsolutePath -eq '/a79.htm') {
        Add-Type -AssemblyName System.Web
        $query = [Web.HttpUtility]::ParseQueryString($url.Query)
        if (!$query['wlanuserip'] -or $query['wlanuserip'] -eq $Adapter.IP) {
            $controller = @{IP=[string]$query['wlanacip']; Name=[string]$query['wlanacname']}
        }
    }
    return $controller
}

function Get-LoginFields($Settings, $Adapter, $Controller) {
    $suffix = $providers[[string]$Settings.Provider]
    if ($null -eq $suffix) { throw '运营商配置无效' }
    $account = $Settings.Credential.UserName
    if ($suffix -and !$account.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { $account += $suffix }
    [ordered]@{
        login_method=1; user_account=$account; user_password=$Settings.Credential.GetNetworkCredential().Password
        wlan_user_ip=$Adapter.IP; wlan_user_ipv6=''; wlan_user_mac=$Adapter.Mac
        wlan_ac_ip=$Controller.IP; wlan_ac_name=$Controller.Name; jsVersion='4.2'; terminal_type=1; lang='zh'
    }
}

function Get-PortalFailureDetail([Exception]$Exception) {
    while ($Exception -and $Exception -isnot [Net.WebException]) {
        if ($Exception -is [NotSupportedException] -and $Exception.Message -ceq 'Campus portal profile mismatch') {
            return '学校认证门户标识或登录方式与预期不符，请打开校园网认证页确认。'
        }
        $Exception = $Exception.InnerException
    }
    if (!$Exception) { return '学校认证服务器返回了无法识别的响应。' }
    if ($Exception.Status -eq [Net.WebExceptionStatus]::Timeout) { return '学校认证服务器连接超时。' }
    if ($Exception.Response -is [Net.HttpWebResponse]) {
        return '学校认证服务器返回 HTTP ' + [int]$Exception.Response.StatusCode + '。'
    }
    '连接学校认证服务器失败（' + $Exception.Status + '）。'
}

function Invoke-CampusLogin([int]$Attempts, [string]$ExpectedConnection) {
    if (!(Test-Path -LiteralPath $configPath)) { return '等待首次设置账号。' }
    $portalFailure = $null
    for ($i = 0; $i -lt $Attempts; $i++) {
        $portalFailure = $null
        try {
            $nic = Get-CampusAdapter
            if ($nic) {
                if ($ExpectedConnection -and $nic.Key -cne $ExpectedConnection) { return '检测到切网，已跳过本次认证。' }
                if ((Get-CampusState) -eq 'Online') { return '已联网，已跳过登录。' }
                # During sign-in Windows may acquire an address before Internet access settles.
                Start-Sleep -Seconds 4
                $nic = Get-CampusAdapter
                if ($nic) {
                    if ($ExpectedConnection -and $nic.Key -cne $ExpectedConnection) { return '检测到切网，已跳过本次认证。' }
                    if ((Get-CampusState) -eq 'Online') { return '已联网，已跳过登录。' }
                    break
                }
            }
        } catch {
            $nic = $null
            $portalFailure = Get-PortalFailureDetail $_.Exception
        }
        if ($i + 1 -lt $Attempts) { Start-Sleep -Seconds 4 }
    }
    if (!$nic) {
        $connection = Get-CampusConnection
        if ($connection -and (!$ExpectedConnection -or $connection.Key -ceq $ExpectedConnection)) {
            if (!$portalFailure) { $portalFailure = '无法确认学校认证页面。' }
            return '认证未通过：' + $portalFailure
        }
        return '未检测到目标校园网。'
    }
    $settings = Import-Clixml -LiteralPath $configPath
    $controller = Get-AccessController $nic
    if ((Get-CampusConnection).Key -cne $nic.Key) { return '检测到切网，已跳过本次认证。' }
    $fields = Get-LoginFields $settings $nic $controller
    try {
        $answer = Get-PortalResult ':801/eportal/portal/login' $fields
    } catch { return '认证未通过：' + (Get-PortalFailureDetail $_.Exception) }
    if ([string]$answer.result -in '1','ok') { return '校园网认证成功。' }
    if ([string]$answer.ret_code -eq '2') { return '学校认证系统提示：终端 IP 已经在线。' }
    $code = [string]$answer.ret_code
    if ($code -notmatch '^\d{1,8}$') { $code = '未知' }
    $reason = switch ($code) {
        { $_ -in '1','4' } { '学校拒绝认证，请核对账号、密码和运营商，或打开认证页查看详细提示' }
        '3' { '学校认证系统繁忙' }
        '5' { '认证服务器发起身份验证失败' }
        '6' { '认证服务器发起身份验证超时' }
        '7' { '学校 RADIUS 认证失败' }
        '8' { '学校 RADIUS 认证超时' }
        '9' { '学校 RADIUS 下线失败' }
        '10' { '学校 RADIUS 下线超时' }
        '11' { '学校认证系统发生其他错误' }
        '998' { '学校认证服务器提示登录参数不完整' }
        default { '学校认证服务器返回错误，请打开认证页查看' }
    }
    "认证未通过：$reason（返回码 $code）。"
}

function Invoke-CampusCheck([int]$Attempts, [string]$ExpectedConnection) {
    $mutex = [Threading.Mutex]::new($false,$mutexPrefix + '.Check')
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { return '另一处校园网检查正在进行，本次已跳过。' }
        try { $message = Invoke-CampusLogin $Attempts $ExpectedConnection }
        catch { $message = '认证未通过：读取本机配置或认证状态失败，请重新打开设置。' }
        if ([IO.Directory]::Exists($stateDir) -and (Test-Path -LiteralPath $PSCommandPath)) {
            try {
                $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $message
                [IO.File]::WriteAllText((Join-Path $stateDir 'status.txt'), $line, [Text.UTF8Encoding]::new($true))
            } catch { Write-Verbose 'Could not write the campus network status file.' }
        }
        $message
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Wait-CampusResume([string]$Source) {
    $event = Wait-Event -SourceIdentifier $Source -Timeout 15
    $resumed = $false
    while ($event) {
        if ($event.SourceEventArgs.Mode -eq 'Resume') { $resumed = $true }
        Remove-Event -EventIdentifier $event.EventIdentifier
        $event = Get-Event -SourceIdentifier $Source -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    $resumed
}

function Watch-CampusNetwork {
    $source = 'FYLG.CampusLogin.Power'
    $mutex = [Threading.Mutex]::new($false,$mutexPrefix + '.Watch')
    $locked = $false
    $notification = $null
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { return }
        try { Register-ObjectEvent -InputObject ([Microsoft.Win32.SystemEvents]) -EventName PowerModeChanged -SourceIdentifier $source }
        catch { Write-Verbose 'Windows power events unavailable. Using periodic network checks.' }
        $resumed = $false
        $previous = $null
        $configStamp = $null
        while (Test-Path -LiteralPath $PSCommandPath) {
            $connection = $null
            try {
                $file = Get-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
                if (!$file) { $configStamp = $null }
                else {
                    if ($file.LastWriteTimeUtc -ne $configStamp) {
                        $saved = Import-Clixml -LiteralPath $configPath
                        $campusProfiles = @($school.networks)
                        if ($saved.PSObject.Properties['Networks']) { $campusProfiles = @($saved.Networks) }
                        $configStamp = $file.LastWriteTimeUtc
                        $previous = $null
                    }
                    $connection = Get-CampusConnection
                }
            } catch { Write-Verbose 'Campus network state temporarily unavailable.' }
            if ($connection -and ($resumed -or $connection.Key -cne $previous)) {
                $message = Invoke-CampusCheck -Attempts 6 -ExpectedConnection $connection.Key
                if ($message -like '认证未通过*') {
                    try {
                        if (!$notification) {
                            Add-Type -AssemblyName System.Windows.Forms
                            Add-Type -AssemblyName System.Drawing
                            $notification = New-Object Windows.Forms.NotifyIcon
                            $notification.Icon = [Drawing.SystemIcons]::Warning
                            $notification.Text = '阜理工校园网自动连接'
                        }
                        $notification.Visible = $true
                        $notification.ShowBalloonTip(8000,'校园网自动登录失败',$message,'Warning')
                    } catch { Write-Verbose 'Windows notification could not be displayed.' }
                }
            }
            $previous = $connection.Key
            $resumed = Wait-CampusResume $source
            if ($notification) { $notification.Visible = $false }
        }
    } finally {
        if ($notification) { $notification.Dispose() }
        if ($locked) {
            Unregister-Event -SourceIdentifier $source -ErrorAction SilentlyContinue
            Remove-Event -SourceIdentifier $source -ErrorAction SilentlyContinue
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Show-Settings {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object Windows.Forms.Form
    $form.Text = '校园网自动登录'
    $form.Font = New-Object Drawing.Font('Microsoft YaHei UI',10)
    $form.ClientSize = New-Object Drawing.Size(470,352)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.StartPosition = 'CenterScreen'
    $form.AutoScaleMode = 'Dpi'
    $form.TopMost = $true
    $inputs = @()
    $names = @('校园网账号','密码','运营商')
    for ($row=0; $row -lt 3; $row++) {
        $y = 22 + 40*$row
        $label = New-Object Windows.Forms.Label
        $label.Text = $names[$row]
        $label.SetBounds(22,$y,95,28)
        $form.Controls.Add($label)
        if ($row -eq 2) {
            $box = New-Object Windows.Forms.ComboBox
            $box.DropDownStyle = 'DropDownList'
            $box.Items.AddRange([object[]]@($providers.Keys))
        } else { $box = New-Object Windows.Forms.TextBox }
        $box.SetBounds(125,$y,265,28)
        $form.Controls.Add($box)
        $inputs += $box
    }
    $inputs[1].UseSystemPasswordChar = $true
    $networkLabel = New-Object Windows.Forms.Label
    $networkLabel.Text = "校园 Wi-Fi 名称`n每行一个"
    $networkLabel.SetBounds(22,147,104,58)
    $form.Controls.Add($networkLabel)
    $networksBox = New-Object Windows.Forms.TextBox
    $networksBox.Multiline = $true
    $networksBox.AcceptsReturn = $true
    $networksBox.ScrollBars = 'Vertical'
    $networksBox.WordWrap = $false
    $networksBox.SetBounds(125,144,310,90)
    $networksBox.Lines = [string[]]$campusProfiles
    $form.Controls.Add($networksBox)
    $saved = $null
    if (Test-Path -LiteralPath $configPath) {
        $saved = Import-Clixml -LiteralPath $configPath
        $inputs[0].Text = $saved.Credential.UserName
        $inputs[2].SelectedItem = $saved.Provider
        if ($saved.PSObject.Properties['Networks']) { $networksBox.Lines = [string[]]$saved.Networks }
    }
    $hint = New-Object Windows.Forms.Label
    $hint.Text = '密码由 Windows 加密保存在当前用户下。'
    if ($saved) { $hint.Text = '修改 Wi-Fi 或运营商时，可以留空密码沿用已存密码。' }
    $hint.SetBounds(22,246,426,48)
    $form.Controls.Add($hint)
    $save = New-Object Windows.Forms.Button
    $save.Text = '保存并检查联网'
    $save.SetBounds(281,300,154,34)
    $form.Controls.Add($save)
    $form.AcceptButton = $save
    $save.Add_Click({
        $account = $inputs[0].Text.Trim()
        $reuse = $saved -and $saved.Credential.UserName -ceq $account -and !$inputs[1].Text
        if (!$account -or (!$inputs[1].Text -and !$reuse) -or $inputs[2].SelectedIndex -lt 0) {
            $hint.Text = '请填好账号、密码，然后选择运营商。'
            return
        }
        $networks = @($networksBox.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
        if (!$networks.Count) { $hint.Text = '请输入至少一个校园 Wi-Fi 名称。'; return }
        try {
            if ($reuse) { $cred = $saved.Credential }
            else {
                $secure = ConvertTo-SecureString $inputs[1].Text -AsPlainText -Force
                $cred = New-Object Management.Automation.PSCredential($account,$secure)
            }
            [IO.Directory]::CreateDirectory($stateDir) | Out-Null
            $temp = Join-Path $stateDir ([guid]::NewGuid().ToString() + '.tmp')
            try {
                [pscustomobject]@{Credential=$cred; Provider=$inputs[2].SelectedItem.ToString(); Networks=$networks} | Export-Clixml -LiteralPath $temp
                if ([IO.File]::Exists($configPath)) { [IO.File]::Replace($temp,$configPath,[System.Management.Automation.Language.NullString]::Value) }
                else { [IO.File]::Move($temp,$configPath) }
            } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
            $form.DialogResult = 'OK'
            $form.Close()
        } catch {
            $hint.Text = '保存失败。' + $_.Exception.GetBaseException().GetType().Name
        }
    })
    try { return ($form.ShowDialog() -eq 'OK') } finally { $form.Dispose() }
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($Mode -eq 'Watch') { Watch-CampusNetwork; exit }
if ($Mode -eq 'Setup' -and !(Show-Settings)) { exit }
if (Test-Path -LiteralPath $configPath) {
    $savedConfig = Import-Clixml -LiteralPath $configPath
    if ($savedConfig.PSObject.Properties['Networks']) { $campusProfiles = @($savedConfig.Networks) }
}
if ($Mode -eq 'Check') {
    try {
        $nic = Get-CampusAdapter
        if (!$nic) { '目标校园网未连接'; exit 1 }
        Get-CampusState
    } catch {
        '认证检查失败：' + (Get-PortalFailureDetail $_.Exception)
        exit 1
    }
    exit
}
$attempts = if ($Mode -eq 'Run') { 24 } else { 2 }
$message = Invoke-CampusCheck $attempts
if ($Mode -eq 'Setup') { [void][Windows.Forms.MessageBox]::Show($message,'校园网自动登录') }
else { $message }
