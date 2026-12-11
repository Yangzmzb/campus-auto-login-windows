$ErrorActionPreference='Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
function Find-NetRoute {
    param($RemoteIPAddress)
    $index = switch ($RemoteIPAddress) {
        ([uri]$portal).Host { 42; break }
        '203.0.113.5' { $probeEgress; break }
        default { $egress }
    }
    [pscustomobject]@{IPAddress='172.17.8.10';InterfaceIndex=$index}
}
function Resolve-CampusProbeAddresses { '203.0.113.5' }
function Get-NetAdapter { [pscustomobject]@{MacAddress='11-22-33-44-55-66'} }
function Get-NetConnectionProfile { [pscustomobject]@{Name=$network} }
function Read-Direct($Address, $ExpectedStatus) {
    if ($Address -like "$portal`:801/eportal/portal/page/loadConfig?*") {
        $script:lookups++
        if ($Address -notmatch 'wlan_user_ip=MTcyLjE3LjguMTA%3D' -or $Address -notmatch 'callback=dr1003') {
            throw 'Unexpected loadConfig query'
        }
        return " dr1003({`"data`":{`"program_index`":`"$program`",`"login_method`":`"1`"}});"
    }
    if ($Address -like "$portal/drcom/chkstatus?*") { return "dr1003({`"result`":$online});" }
    $script:probeRequests++
    if ($Address -eq 'https://connect.rom.miui.com/generate_204') {
        if ($ExpectedStatus -ne 204 -or !$xiaomiOnline) { throw '204 probe failed' }
        return
    }
    if ($Address -eq 'https://www.baidu.com/') {
        if ($baiduOnline) { return '<html lang="zh-CN">' }
        throw 'Baidu probe failed'
    }
    throw 'Unexpected request in network test'
}
$program='U1SbEn1679583919'
$egress=42
$probeEgress=42
$probeRequests=0
if ($campusProfiles.Count -ne 1 -or $campusProfiles[0] -cne 'FYLG-WIFI'){throw 'Unexpected initial Wi-Fi list'}
$campusProfiles += '7#SS-WiFi'
foreach ($network in '7#SS-WiFi','FYLG-WIFI') {
    if (!(Get-CampusAdapter)) {throw "Did not recognize $network"}
}
$network='FYLG-WIFI'
$program='unrelated'
try {
    $null = Get-CampusAdapter
    throw 'Wrong portal accepted'
} catch [NotSupportedException] {
    if ((Get-PortalFailureDetail $_.Exception) -notlike '*门户标识*school.json*') {throw 'Portal mismatch lacks configuration guidance'}
}
$lookups=0
foreach ($network in 'iPhone','FYLG-WIFI-Guest','17#SS-WiFi') {
    if (Get-CampusAdapter) {throw "Unexpected network $network"}
}
if ($lookups) {throw 'Portal contacted on other network'}
$network='FYLG-WIFI'
$egress=19
if ((Get-CampusAdapter) -or $lookups) {throw 'Campus connected but Internet routed elsewhere should be skipped before HTTP'}
$egress=42
$program='U1SbEn1679583919'
$connection=Get-CampusConnection
if ($connection.InterfaceIndex -ne 42) {throw 'Campus interface is required for routing checks'}
$online=0
$xiaomiOnline=$true
if ((Get-CampusState $connection) -cne 'Online') {throw 'Xiaomi 204 should be sufficient'}
$xiaomiOnline=$false
$baiduOnline=$true
if ((Get-CampusState $connection) -cne 'Online') {throw 'Baidu should work independently of Xiaomi'}
$baiduOnline=$false
if ((Get-CampusState $connection) -cne 'LoginNeeded') {throw 'Authentication requirement not recognized'}
$online=1
$before=$probeRequests
if ((Get-CampusState $connection) -cne 'PortalOnline') {throw 'Portal saying online should not be reported as verified Internet'}
if ($probeRequests -ne $before) {throw 'Portal already online should not initiate Internet probes'}
$probeEgress=19
if ((Get-CampusInternetState $connection) -cne 'RouteSkipped') {throw 'Probe using another interface was not skipped'}
if ($probeRequests -ne $before) {throw 'Split-route probe requested an external endpoint'}
$probeEgress=42

function Get-ConnectivityRedirect { $redirect }
$adapter=@{Profile='FYLG-WIFI'; IP='172.17.8.10'}
$redirect="$portal/new/login?wlanuserip=172.17.8.10&wlanacip=172.16.0.1&wlanacname=campus%2Dcontroller"
$controller=Get-AccessController $adapter
if ($controller.IP -ne '172.16.0.1' -or $controller.Name -ne 'campus-controller') {throw 'Valid campus redirect was not parsed'}
foreach ($redirect in 'http://[invalid','/a79.htm?wlanacname=wrong', 'http://example.com/a79.htm?wlanacname=wrong', "$portal/a79.htm?wlanuserip=172.17.8.11&wlanacname=wrong") {
    if ((Get-AccessController $adapter).Name) {throw 'Unexpected redirect accepted'}
}
$adapter.Profile='7#SS-WiFi'
$redirect="$portal/help"
if ((Get-AccessController $adapter).Name -ne $school.controller.name) {throw 'Known network controller fallback was lost'}
'PASS: campus scope, loadConfig, chkstatus, portal mismatch, controller redirects'
