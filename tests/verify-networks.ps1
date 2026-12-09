$ErrorActionPreference='Stop'
. "$PSScriptRoot/../CampusLogin.ps1"
function Find-NetRoute { [pscustomobject]@{IPAddress='172.17.8.10';InterfaceIndex=42} }
function Get-NetAdapter { [pscustomobject]@{MacAddress='11-22-33-44-55-66'} }
function Get-NetConnectionProfile { [pscustomobject]@{Name=$network} }
function Get-PortalResult($path,$fields) {
    if($path -ne ':801/eportal/portal/page/loadConfig'){throw 'Unexpected request in network test'}
    $script:lookups++
    @{data=@{program_index=$program;login_method='1'}}
}
$program='U1SbEn1679583919'
if ($campusProfiles.Count -ne 1 -or $campusProfiles[0] -cne 'FYLG-WIFI'){throw 'Unexpected initial Wi-Fi list'}
$campusProfiles += '7#SS-WiFi'
foreach ($network in '7#SS-WiFi','FYLG-WIFI') {
    if (!(Get-CampusAdapter)) {throw "Did not recognize $network"}
}
$network='FYLG-WIFI'
$program='unrelated'
if (Get-CampusAdapter) {throw 'Wrong portal accepted'}
$lookups=0
foreach ($network in 'iPhone','FYLG-WIFI-Guest','17#SS-WiFi') {
    if (Get-CampusAdapter) {throw "Unexpected network $network"}
}
if ($lookups) {throw 'Portal contacted on other network'}
'PASS: both named networks, unexpected portal, unrelated and similar names'
