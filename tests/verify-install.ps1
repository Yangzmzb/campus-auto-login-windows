$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot
. (Join-Path $source 'Manage.ps1')
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$install = Join-Path $tempRoot 'App'
$startup = Join-Path $tempRoot 'Startup'
$menu = Join-Path $tempRoot 'Menu'
Set-CampusInstallation $source $install $startup $menu Install
[IO.File]::WriteAllText((Join-Path $install 'account.xml'),'test fixture')
Set-CampusInstallation $source $install $startup $menu Install
if ([IO.File]::ReadAllText((Join-Path $install 'account.xml')) -ne 'test fixture') {throw 'Update lost existing configuration'}
$shell = New-Object -ComObject WScript.Shell
foreach ($file in (Get-ChildItem $startup,$menu -Filter '*.lnk')) {
    $link = $shell.CreateShortcut($file.FullName)
    if ($link.TargetPath -ne (Join-Path $PSHOME 'powershell.exe') -or !$link.Arguments.Contains((Join-Path $install 'CampusLogin.ps1'))) {throw 'Invalid shortcut'}
    if ($file.DirectoryName -eq $startup -and $link.Arguments -notmatch '^-WindowStyle Hidden .+ -Mode Watch$') {throw 'Startup should run the watcher'}
}
if (!(Test-Path (Join-Path $startup '校园网自动登录.lnk')) -or !(Test-Path (Join-Path $menu '设置校园网账号.lnk'))) {throw 'Missing shortcuts'}
$handle = [IO.File]::Open((Join-Path $install 'CampusLogin.ps1'),'Open','Read','Read')
$lockedReported = $false
try {
    try { Set-CampusInstallation $source $install $startup $menu Uninstall }
    catch { $lockedReported = $_.Exception.Message -like '*CampusLogin.ps1*' }
    if (!$lockedReported) {throw 'Locked file was not reported'}
    if ((Test-Path (Join-Path $install 'account.xml')) -or (Test-Path (Join-Path $install 'school.json')) -or
        (Test-Path (Join-Path $startup '校园网自动登录.lnk')) -or (Test-Path (Join-Path $menu '设置校园网账号.lnk'))) {
        throw 'Uninstall stopped at the locked file and skipped other items'
    }
} finally { $handle.Dispose() }
Set-CampusInstallation $source $install $startup $menu Uninstall
if ((Test-Path $install) -or (Test-Path $menu) -or [IO.Directory]::GetFileSystemEntries($startup).Count) {throw 'Incomplete uninstall'}
[IO.Directory]::Delete($startup)
[IO.Directory]::Delete($tempRoot)
'PASS: clean install, update, shortcuts, uninstall'
