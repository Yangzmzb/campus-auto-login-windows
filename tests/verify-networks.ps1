$ErrorActionPreference='Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
function Find-NetRoute { [pscustomobject]@{IPAddress='172.17.8.10';InterfaceIndex=42} }
function Get-NetAdapter { [pscustomobject]@{MacAddress='11-22-33-44-55-66'} }
function Get-NetConnectionProfile { [pscustomobject]@{Name=$network} }
function Read-Direct($Address) {
    if ($Address -like "$portal`:801/eportal/portal/page/loadConfig?*") {
        $script:lookups++
        if ($Address -notmatch 'wlan_user_ip=MTcyLjE3LjguMTA%3D' -or $Address -notmatch 'callback=dr1003') {
            throw 'Unexpected loadConfig query'
        }
        return " dr1003({`"data`":{`"program_index`":`"$program`",`"login_method`":`"1`"}});"
    }
    if ($Address -like "$portal/drcom/chkstatus?*") { return "dr1003({`"result`":$online});" }
    if ($Address -eq 'https://www.msftconnecttest.com/connecttest.txt') { return $externalProbe }
    if ($Address -eq 'https://www.baidu.com/') { return '' }
    throw 'Unexpected request in network test'
}
$program='U1SbEn1679583919'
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
    if ((Get-PortalFailureDetail $_.Exception) -notlike '*门户标识*') {throw 'Portal mismatch is hidden'}
}
$lookups=0
foreach ($network in 'iPhone','FYLG-WIFI-Guest','17#SS-WiFi') {
    if (Get-CampusAdapter) {throw "Unexpected network $network"}
}
if ($lookups) {throw 'Portal contacted on other network'}
$online=1
if ((Get-CampusState) -cne 'Online') {throw 'Online portal response was not recognized'}
$online=0
$externalProbe='Microsoft Connect Test'
if ((Get-CampusState) -cne 'Online') {throw 'External connection did not override a stale portal result'}
$externalProbe=''
if ((Get-CampusState) -cne 'LoginNeeded') {throw 'Authentication requirement not recognized'}

function Get-ConnectivityRedirect { $redirect }
$adapter=@{Profile='FYLG-WIFI'; IP='172.17.8.10'}
$redirect="$portal/a79.htm?wlanuserip=172.17.8.10&wlanacip=172.16.0.1&wlanacname=campus%2Dcontroller"
$controller=Get-AccessController $adapter
if ($controller.IP -ne '172.16.0.1' -or $controller.Name -ne 'campus-controller') {throw 'Valid campus redirect was not parsed'}
foreach ($redirect in 'http://[invalid','/a79.htm?wlanacname=wrong', 'http://example.com/a79.htm?wlanacname=wrong', "$portal/a79.htm?wlanuserip=172.17.8.11&wlanacname=wrong") {
    if ((Get-AccessController $adapter).Name) {throw 'Unexpected redirect accepted'}
}
$adapter.Profile='7#SS-WiFi'
if ((Get-AccessController $adapter).Name -ne $school.controller.name) {throw 'Known network controller fallback was lost'}
'PASS: campus scope, loadConfig, chkstatus, portal mismatch, controller redirects'
