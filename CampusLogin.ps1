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

function Initialize-CampusWindowsApi {
    if ('FylgCampus.WindowsApi' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

namespace FylgCampus {
    public static class WindowsApi {
        [DllImport("kernel32.dll", EntryPoint = "MoveFileExW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
        private static extern bool MoveFileEx(string source, string destination, uint flags);

        [DllImport("user32.dll", ExactSpelling = true)]
        public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

        public static void ReplaceSettings(string source, string destination) {
            const uint ReplaceExisting = 1;
            const uint WriteThrough = 8;
            if (!MoveFileEx(source, destination, ReplaceExisting | WriteThrough))
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    public sealed class ResumeNotification : IDisposable {
        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        private delegate uint PowerCallback(IntPtr context, uint eventType, IntPtr setting);

        [StructLayout(LayoutKind.Sequential)]
        private struct Subscription {
            public PowerCallback Callback;
            public IntPtr Context;
        }

        [DllImport("powrprof.dll")]
        private static extern uint PowerRegisterSuspendResumeNotification(uint flags, ref Subscription recipient, out IntPtr handle);

        [DllImport("powrprof.dll")]
        private static extern uint PowerUnregisterSuspendResumeNotification(IntPtr handle);

        private readonly AutoResetEvent signal = new AutoResetEvent(false);
        private readonly PowerCallback callback;
        private IntPtr handle;
        private long lastResume;

        public ResumeNotification() {
            callback = OnPowerEvent;
            Subscription subscription = new Subscription { Callback = callback };
            const uint DeviceNotifyCallback = 2;
            uint result = PowerRegisterSuspendResumeNotification(DeviceNotifyCallback, ref subscription, out handle);
            if (result != 0) {
                signal.Dispose();
                throw new Win32Exception((int)result);
            }
        }

        private uint OnPowerEvent(IntPtr context, uint eventType, IntPtr setting) {
            const uint Suspend = 4;
            const uint ResumeSuspend = 7;
            const uint ResumeAutomatic = 18;
            if (eventType == Suspend) Interlocked.Exchange(ref lastResume, 0);
            if (eventType == ResumeSuspend || eventType == ResumeAutomatic) {
                // Windows can deliver both resume messages for the same wake.
                long now = Stopwatch.GetTimestamp();
                long previous = Interlocked.Exchange(ref lastResume, now);
                if (previous == 0 || now - previous >= 5 * Stopwatch.Frequency) {
                    try { signal.Set(); }
                    catch (ObjectDisposedException) { }
                }
            }
            return 0;
        }

        public bool Wait(int milliseconds) { return signal.WaitOne(milliseconds); }

        public void Dispose() {
            if (handle == IntPtr.Zero) return;
            PowerUnregisterSuspendResumeNotification(handle);
            handle = IntPtr.Zero;
            signal.Dispose();
            GC.KeepAlive(callback);
        }
    }
}
'@
}

function Get-CampusConnection([switch]$LocalOnly) {
    $route = @(Find-NetRoute -RemoteIPAddress ([uri]$portal).Host -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress } | Select-Object -First 1)
    if (!$route.Count) { return }
    $index = $route[0].InterfaceIndex
    $profile = Get-NetConnectionProfile -InterfaceIndex $index -ErrorAction SilentlyContinue
    if ($profile.Name -cnotin $campusProfiles) { return }
    if (!$LocalOnly) {
        # Read the IPv4 routing table without contacting the reference address.
        $egress = Find-NetRoute -RemoteIPAddress '223.5.5.5' -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress } | Select-Object -First 1
        if (!$egress -or $egress.InterfaceIndex -ne $index) { return }
    }
    $ip = $route[0].IPAddress
    $mac = (Get-NetAdapter -InterfaceIndex $index).MacAddress -replace '[-:]',''
    if ($mac -match '^[0-9A-Fa-f]{12}$') {
        [pscustomobject]@{ IP=$ip; Mac=$mac; Profile=$profile.Name; InterfaceIndex=$index; Key="$index/$ip/$mac/$($profile.Name)" }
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

function Read-Direct([string]$Address, [int]$ExpectedStatus = 200) {
    $request = [Net.HttpWebRequest]::Create($Address)
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.KeepAlive = $false
    $request.Timeout = 5000
    $request.ReadWriteTimeout = 5000
    $response = $request.GetResponse()
    try {
        if ([int]$response.StatusCode -ne $ExpectedStatus) { throw '响应状态异常' }
        if ($ExpectedStatus -eq 204) { return }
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

function Resolve-CampusProbeAddresses([string]$Address) {
    [Net.Dns]::GetHostAddresses(([uri]$Address).Host)
}

function Test-CampusProbeRoute([string]$Address, $Connection) {
    $addresses = @(Resolve-CampusProbeAddresses $Address)
    if (!$addresses.Count) { throw 'No probe address was resolved' }
    foreach ($ip in $addresses) {
        $route = Find-NetRoute -RemoteIPAddress ([string]$ip) -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress } | Select-Object -First 1
        if (!$route -or $route.InterfaceIndex -ne $Connection.InterfaceIndex) { return $false }
    }
    return (Get-CampusConnection).Key -ceq $Connection.Key
}

function Get-CampusInternetState($Connection) {
    $skipped = $false
    $sites = [ordered]@{'https://connect.rom.miui.com/generate_204'=204; 'https://www.baidu.com/'=200}
    foreach ($site in $sites.Keys) {
        if (!$Connection -or (Get-CampusConnection).Key -cne $Connection.Key) { return 'RouteSkipped' }
        try {
            if (!(Test-CampusProbeRoute $site $Connection)) {
                $skipped = $true
                continue
            }
            $body = Read-Direct $site -ExpectedStatus $sites[$site]
            if ($sites[$site] -eq 204 -or $body -match '(?i)<html\b') { return 'Online' }
        } catch { }
    }
    if ($skipped) { return 'RouteSkipped' }
    'Offline'
}

function Get-CampusState($Connection) {
    if (!$Connection -or (Get-CampusConnection).Key -cne $Connection.Key) { return 'RouteSkipped' }
    $state = Get-PortalResult '/drcom/chkstatus' @{}
    if ([string]$state.result -eq '1') { return 'PortalOnline' }
    if ([string]$state.result -ne '0') { throw '无法确认认证状态' }
    # This portal can report 0 even when campus Internet already works.
    $internet = Get-CampusInternetState $Connection
    if ($internet -eq 'Offline') { return 'LoginNeeded' }
    $internet
}

function Get-ConnectivityRedirect($Connection) {
    $address = 'http://www.msftconnecttest.com/connecttest.txt'
    try {
        if (!(Test-CampusProbeRoute $address $Connection)) { return }
    } catch { return }
    $probe = [Net.HttpWebRequest]::Create($address)
    $probe.Proxy = $null
    $probe.AllowAutoRedirect = $false
    $probe.KeepAlive = $false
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
    $location = Get-ConnectivityRedirect $Adapter
    if ([uri]::TryCreate([string]$location,[UriKind]::Absolute,[ref]$url) -and
        $url.GetLeftPart([UriPartial]::Authority) -eq $portal -and !$url.UserInfo) {
        Add-Type -AssemblyName System.Web
        $query = [Web.HttpUtility]::ParseQueryString($url.Query)
        if ($query['wlanuserip'] -and $query['wlanuserip'] -ne $Adapter.IP) { return $controller }
        $address = $null
        if ([Net.IPAddress]::TryParse($query['wlanacip'],[ref]$address)) {
            $controller.IP = $address.ToString()
        }
        if ($query['wlanacname']) { $controller.Name = [string]$query['wlanacname'] }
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
            return '学校认证门户标识或登录方式与预期不符。请打开学校认证页核实，确认学校已变更配置后更新 school.json。'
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
                $state = Get-CampusState $nic
                if ($state -eq 'Online') { return '已联网，已跳过登录。' }
                if ($state -eq 'PortalOnline') { return '学校门户显示终端已在线，已跳过登录。如仍无法上网，请联系学校网络中心。' }
                if ($state -eq 'RouteSkipped') { return '校园网出网路由不匹配，已跳过检查。' }
                # During sign-in Windows may acquire an address before Internet access settles.
                Start-Sleep -Seconds 4
                $nic = Get-CampusAdapter
                if ($nic) {
                    if ($ExpectedConnection -and $nic.Key -cne $ExpectedConnection) { return '检测到切网，已跳过本次认证。' }
                    $state = Get-CampusState $nic
                    if ($state -eq 'Online') { return '已联网，已跳过登录。' }
                    if ($state -eq 'PortalOnline') { return '学校门户显示终端已在线，已跳过登录。如仍无法上网，请联系学校网络中心。' }
                    if ($state -eq 'RouteSkipped') { return '校园网出网路由不匹配，已跳过检查。' }
                    break
                }
            }
        } catch [NotSupportedException] {
            if ($_.Exception.Message -ceq 'Campus portal profile mismatch') {
                return '认证未通过：' + (Get-PortalFailureDetail $_.Exception)
            }
            throw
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
    if ([string]$answer.ret_code -eq '2') {
        return '未确认联网：学校提示终端 IP 已经在线，已跳过再次登录。如仍无法上网，请联系学校网络中心。'
    }
    if ([string]$answer.result -in '1','ok') {
        for ($recheck = 0; $recheck -lt 2; $recheck++) {
            $internet = Get-CampusInternetState $nic
            if ($internet -eq 'RouteSkipped') { return '学校返回认证成功，出网路由不匹配，已跳过联网复查。' }
            if ($internet -eq 'Online') { return '学校返回认证成功，国内站点连通性复查通过。' }
            if ($recheck -eq 0) { Start-Sleep -Seconds 2 }
        }
        return '未确认联网：学校返回认证成功，但两个国内检测站点均未通过复查。'
    }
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
        if ([IO.Directory]::Exists($stateDir) -and (!$PSCommandPath -or (Test-Path -LiteralPath $PSCommandPath))) {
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

function Wait-CampusResume([string]$Source, $NativeResume) {
    if ($NativeResume) { return $NativeResume.Wait(15000) }
    $event = Wait-Event -SourceIdentifier $Source -Timeout 15
    $resumed = $false
    while ($event) {
        if ($event.SourceEventArgs.Mode -eq 'Resume') { $resumed = $true }
        Remove-Event -EventIdentifier $event.EventIdentifier
        $event = Get-Event -SourceIdentifier $Source -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    $resumed
}

function Get-CampusMonotonicSeconds {
    [Diagnostics.Stopwatch]::GetTimestamp() / [double][Diagnostics.Stopwatch]::Frequency
}

function Watch-CampusNetwork {
    $source = 'FYLG.CampusLogin.Power'
    $mutex = [Threading.Mutex]::new($false,$mutexPrefix + '.Watch')
    $locked = $false
    $notification = $null
    $nativeResume = $null
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { return }
        try {
            Initialize-CampusWindowsApi
            $nativeResume = [FylgCampus.ResumeNotification]::new()
        } catch {
            try { Register-ObjectEvent -InputObject ([Microsoft.Win32.SystemEvents]) -EventName PowerModeChanged -SourceIdentifier $source }
            catch { Write-Verbose 'Windows power events unavailable. Using periodic network checks.' }
        }
        $resumed = $false
        $previous = $null
        $configStamp = $null
        $pendingCheck = $false
        $lastChecks = [Collections.Generic.Dictionary[string,double]]::new([StringComparer]::Ordinal)
        $nextInternetCheck = 0
        $failedInternetChecks = 0
        $suppressPeriodicLogin = $false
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
                        $lastChecks.Clear()
                    }
                    $connection = Get-CampusConnection
                }
            } catch { Write-Verbose 'Campus network state temporarily unavailable.' }
            if (!$connection) {
                $pendingCheck = $false
                $failedInternetChecks = 0
            } else {
                $now = Get-CampusMonotonicSeconds
                if ($connection.Key -cne $previous) { $suppressPeriodicLogin = $false }
                if ($resumed -or $connection.Key -cne $previous) {
                    $pendingCheck = $true
                    $failedInternetChecks = 0
                }
                if (!$pendingCheck -and $now -ge $nextInternetCheck) {
                    $state = try { Get-CampusState $connection } catch { 'Unknown' }
                    if ($state -ne 'LoginNeeded') {
                        $failedInternetChecks = 0
                        if ($state -eq 'Online') { $suppressPeriodicLogin = $false }
                    } elseif (!$suppressPeriodicLogin) {
                        $failedInternetChecks++
                        if ($failedInternetChecks -ge 2) { $pendingCheck = $true }
                    }
                    $nextInternetCheck = (Get-CampusMonotonicSeconds) + 60
                }
            }
            if ($pendingCheck -and (!$lastChecks.ContainsKey($connection.Profile) -or
                ((Get-CampusMonotonicSeconds) - $lastChecks[$connection.Profile]) -ge 30)) {
                $message = Invoke-CampusCheck -Attempts 6 -ExpectedConnection $connection.Key
                $now = Get-CampusMonotonicSeconds
                $lastChecks[$connection.Profile] = $now
                $nextInternetCheck = $now + 60
                $pendingCheck = $false
                $failedInternetChecks = 0
                $suppressPeriodicLogin = $message -like '认证未通过：学校拒绝认证*' -or
                    $message -like '认证未通过：学校认证门户标识*' -or
                    $message -like '未确认联网：学校提示终端 IP 已经在线*'
                if ($message -like '认证未通过*' -or $message -like '未确认联网*') {
                    try {
                        if (!$notification) {
                            Add-Type -AssemblyName System.Windows.Forms
                            Add-Type -AssemblyName System.Drawing
                            $notification = New-Object Windows.Forms.NotifyIcon
                            $notification.Icon = [Drawing.SystemIcons]::Warning
                            $notification.Text = '阜理工校园网自动连接'
                        }
                        $notification.Visible = $true
                        $title = if ($message -like '未确认联网*') { '校园网连接未确认' } else { '校园网自动登录失败' }
                        $notification.ShowBalloonTip(8000,$title,$message,'Warning')
                    } catch { Write-Verbose 'Windows notification could not be displayed.' }
                }
            }
            $previous = $connection.Key
            $resumed = Wait-CampusResume $source $nativeResume
            if ($notification) { $notification.Visible = $false }
        }
    } finally {
        if ($notification) { $notification.Dispose() }
        if ($nativeResume) { $nativeResume.Dispose() }
        if ($locked) {
            Unregister-Event -SourceIdentifier $source -ErrorAction SilentlyContinue
            Remove-Event -SourceIdentifier $source -ErrorAction SilentlyContinue
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Save-CampusSettings($Settings) {
    Initialize-CampusWindowsApi
    [IO.Directory]::CreateDirectory($stateDir) | Out-Null
    $temp = Join-Path $stateDir ([guid]::NewGuid().ToString() + '.tmp')
    try {
        $Settings | Export-Clixml -LiteralPath $temp
        [FylgCampus.WindowsApi]::ReplaceSettings($temp,$configPath)
    } finally {
        [IO.File]::Delete($temp)
    }
}

function Show-Settings([scriptblock]$OnShown) {
    $previousDpiContext = [IntPtr]::Zero
    try {
        Initialize-CampusWindowsApi
        # DPI_AWARENESS_CONTEXT_SYSTEM_AWARE
        $previousDpiContext = [FylgCampus.WindowsApi]::SetThreadDpiAwarenessContext([IntPtr]::new(-2))
    } catch { Write-Verbose 'System DPI awareness is unavailable in this Windows session.' }
    try { Show-CampusSettingsDialog $OnShown }
    finally {
        if ($previousDpiContext -ne [IntPtr]::Zero) {
            [void][FylgCampus.WindowsApi]::SetThreadDpiAwarenessContext($previousDpiContext)
        }
    }
}

function Show-CampusSettingsDialog([scriptblock]$OnShown) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object Windows.Forms.Form
    $form.SuspendLayout()
    $form.Text = '校园网自动登录'
    $form.Font = New-Object Drawing.Font('Microsoft YaHei UI',10)
    $form.AutoScaleMode = 'Font'
    $form.AutoSize = $true
    $form.AutoSizeMode = 'GrowAndShrink'
    $form.Padding = [Windows.Forms.Padding]::new(18)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.StartPosition = 'CenterScreen'
    $form.TopMost = $true
    $layout = [Windows.Forms.TableLayoutPanel]::new()
    $layout.AutoSize = $true
    $layout.AutoSizeMode = 'GrowAndShrink'
    $layout.Location = [Drawing.Point]::new(18,18)
    $layout.MinimumSize = [Drawing.Size]::new(420,0)
    $layout.ColumnCount = 2
    $layout.RowCount = 6
    [void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('AutoSize'))
    [void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $form.Controls.Add($layout)
    $inputs = @()
    $names = @('校园网账号','密码','运营商')
    for ($row=0; $row -lt 3; $row++) {
        $label = New-Object Windows.Forms.Label
        $label.Text = $names[$row]
        $label.AutoSize = $true
        $label.Anchor = 'Left'
        $label.Margin = [Windows.Forms.Padding]::new(0,6,14,6)
        $layout.Controls.Add($label,0,$row)
        if ($row -eq 2) {
            $box = New-Object Windows.Forms.ComboBox
            $box.DropDownStyle = 'DropDownList'
            $box.Items.AddRange([object[]]@($providers.Keys))
        } else { $box = New-Object Windows.Forms.TextBox }
        $box.Name = @('Account','Password','Provider')[$row]
        $box.Anchor = 'Left,Right'
        $box.Margin = [Windows.Forms.Padding]::new(0,6,0,6)
        $layout.Controls.Add($box,1,$row)
        $inputs += $box
    }
    $inputs[1].UseSystemPasswordChar = $true
    $networkLabel = New-Object Windows.Forms.Label
    $networkLabel.Text = "校园 Wi-Fi 名称`n每行一个"
    $networkLabel.AutoSize = $true
    $networkLabel.Anchor = 'Top,Left'
    $networkLabel.Margin = [Windows.Forms.Padding]::new(0,8,14,0)
    $layout.Controls.Add($networkLabel,0,3)
    $networksBox = New-Object Windows.Forms.TextBox
    $networksBox.Name = 'Networks'
    $networksBox.Multiline = $true
    $networksBox.AcceptsReturn = $true
    $networksBox.ScrollBars = 'Vertical'
    $networksBox.WordWrap = $false
    $networksBox.Anchor = 'Top,Left,Right'
    $networksBox.Margin = [Windows.Forms.Padding]::new(0,6,0,8)
    $networksBox.Height = 86
    $networksBox.Lines = [string[]]$campusProfiles
    $layout.Controls.Add($networksBox,1,3)
    $saved = $null
    if (Test-Path -LiteralPath $configPath) {
        $saved = Import-Clixml -LiteralPath $configPath
        $inputs[0].Text = $saved.Credential.UserName
        $inputs[2].SelectedItem = $saved.Provider
        if ($saved.PSObject.Properties['Networks']) { $networksBox.Lines = [string[]]$saved.Networks }
    }
    $hint = New-Object Windows.Forms.Label
    $hint.Name = 'Status'
    $hint.Text = '密码由 Windows 加密保存在当前用户下。'
    if ($saved) { $hint.Text = '修改 Wi-Fi 或运营商时，可以留空密码沿用已存密码。' }
    $hint.AutoSize = $true
    $hint.Dock = 'Fill'
    $hint.MaximumSize = [Drawing.Size]::new(420,0)
    $hint.Margin = [Windows.Forms.Padding]::new(0,6,0,10)
    $layout.Controls.Add($hint,0,4)
    $layout.SetColumnSpan($hint,2)
    $save = New-Object Windows.Forms.Button
    $save.Text = '保存并检查联网'
    $save.AutoSize = $true
    $save.AutoSizeMode = 'GrowAndShrink'
    $save.Anchor = 'Right'
    $save.Padding = [Windows.Forms.Padding]::new(12,4,12,4)
    $save.Margin = [Windows.Forms.Padding]::new(0,4,0,0)
    $layout.Controls.Add($save,0,5)
    $layout.SetColumnSpan($save,2)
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
            Save-CampusSettings ([pscustomobject]@{Credential=$cred; Provider=$inputs[2].SelectedItem.ToString(); Networks=$networks})
            $form.DialogResult = 'OK'
            $form.Close()
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [ComponentModel.Win32Exception] -and $cause.NativeErrorCode -in 5,32,33) {
                $hint.Text = '无法更新设置文件。请关闭占用文件的程序，或确认当前用户可以修改设置目录。'
            } else {
                $hint.Text = '保存失败。' + $cause.GetType().Name
            }
        }
    })
    if ($OnShown) { $form.Add_Shown($OnShown) }
    $form.ResumeLayout($true)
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
        Get-CampusState $nic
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
