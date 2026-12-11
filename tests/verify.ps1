$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
$configPath = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString() + '.xml')
$secret = ConvertTo-SecureString 'sample +&%#' -AsPlainText -Force
$credential = New-Object Management.Automation.PSCredential('demo',$secret)
$demo = [pscustomobject]@{ Provider='中国电信'; Credential=$credential }
$demo | Export-Clixml $configPath
try {
    $nicStub = [pscustomobject]@{IP='172.17.99.10';Mac='001122334455';Key='campus'}
    function Get-AccessController { @{Name='test-ac';IP='172.16.8.1'} }
    foreach ($name in $providers.Keys) {
        $demo.Provider = $name
        $fields = Get-LoginFields $demo $nicStub (Get-AccessController)
        if ($fields.wlan_ac_name -ne 'test-ac' -or $fields.wlan_ac_ip -ne '172.16.8.1' -or $fields.user_account -cne ('demo' + $providers[$name]) -or $fields.wlan_user_ip -ne $nicStub.IP -or $fields.wlan_user_mac -ne $nicStub.Mac) {throw 'provider or adapter mismatch'}
    }
    function Read-Direct($Address) {
        if (!$Address.StartsWith('http://192.168.0.252:801/eportal/portal/login?') -or !$Address.Contains('user_password=sample%20%2B%26%25%23')) {throw 'request encoding'}
        ' dr1003({"result":1});'
    }
    if ((Get-PortalResult ':801/eportal/portal/login' $fields).result -ne 1){throw 'response parse'}
    function Get-CampusAdapter { $nicStub }
    function Get-CampusConnection { $nicStub }
    function Start-Sleep { param($Seconds) }
    function Get-CampusInternetState {
        $script:internetProbes++
        if ($internetOK) { 'Online' } else { 'Offline' }
    }
    function Get-CampusState {
        if ($states.Count) { return $states.Dequeue() }
        $mockState
    }
    $states=[Collections.Queue]::new()
    function Get-PortalResult($Path,$Fields) {
        $script:sent++
        if ($Path -ne ':801/eportal/portal/login') {throw 'bad route'}
        if ($mockTimeout) { throw [Net.WebException]::new('test-password-in-url',[Net.WebExceptionStatus]::Timeout) }
        @{result=$mockResult;ret_code=$mockCode;msg='test-password-in-url'}
    }
    $sent=0
    $mockState='Online'
    if ((Invoke-CampusLogin 1) -notlike '*跳过*' -or $sent -ne 0){throw 'online replay'}
    $mockState='PortalOnline'
    if ((Invoke-CampusLogin 1) -notlike '*已在线*跳过*' -or $sent -ne 0){throw 'online portal must not submit credentials'}
    $mockState='LoginNeeded'
    $states.Enqueue('LoginNeeded')
    $states.Enqueue('Online')
    if ((Invoke-CampusLogin 1) -notlike '*跳过*' -or $sent -ne 0){throw 'Network recovered during startup, expected no submission'}
    $mockResult=1
    $internetOK=$true
    if ((Invoke-CampusLogin 1) -notlike '*成功*' -or $sent -ne 1){throw 'submission'}
    $mockCode=1
    $mockResult=0
    if ((Invoke-CampusLogin 3) -notlike '*未通过*' -or $sent -ne 2){throw 'repeated rejection'}
    $mockCode=2
    $before = $internetProbes
    if ((Invoke-CampusLogin 3) -notlike '*已经在线*' -or $sent -ne 3){throw 'ret_code=2: expected already online'}
    $internetOK=$false
    if ((Invoke-CampusLogin 1) -notlike '*已经在线*跳过*' -or $sent -ne 4){throw 'ret_code=2 should give feedback and avoid another login'}
    if ($internetProbes -ne $before){throw 'ret_code=2 should not initiate Internet probes'}
    $mockResult=1
    $mockCode=0
    if ((Invoke-CampusLogin 1) -notlike '*未确认联网*认证成功*' -or $sent -ne 5){throw 'accepted portal response requires Internet recheck'}
    if ((Invoke-CampusLogin 1 'prior-network') -notlike '*切网*' -or $sent -ne 5){throw 'stale watcher trigger'}
    function Get-CampusConnection { }
    if ((Invoke-CampusLogin 1 'campus') -notlike '*切网*' -or $sent -ne 5){throw 'network changed before submission'}
    function Get-CampusAdapter {}
    if ((Invoke-CampusLogin 1) -notlike '*未检测到*' -or $sent -ne 5){throw 'other network'}
    function Get-CampusAdapter { $nicStub }
    function Get-CampusConnection { $nicStub }
    $mockResult=0
    $mockCode=3
    $reason = Invoke-CampusLogin 1 'campus'
    if ($reason -notlike '*系统繁忙*返回码 3*' -or $reason -like '*test-password-in-url*'){throw 'unexpected portal failure detail'}
    $mockTimeout=$true
    $reason = Invoke-CampusLogin 1 'campus'
    if ($reason -notlike '*连接超时*' -or $reason -like '*test-password-in-url*'){throw 'unexpected timeout detail'}
    $script:portalAttempts=0
    function Get-CampusAdapter { $script:portalAttempts++; throw [NotSupportedException]::new('Campus portal profile mismatch') }
    $reason = Invoke-CampusLogin 6 'campus'
    if ($portalAttempts -ne 1 -or $reason -notlike '*school.json*'){throw 'Portal mismatch should fail immediately with configuration guidance'}
    'PASS: provider choices, dynamic adapter, JSONP, encoding, online skip, accepted login, rejection, network guard.'
} finally { Remove-Item -LiteralPath $configPath }
