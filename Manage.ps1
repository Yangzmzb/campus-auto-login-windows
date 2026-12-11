param([ValidateSet('Install','Uninstall')][string]$Mode='Install')
$ErrorActionPreference = 'Stop'
$env:PSModulePath = [IO.Path]::Combine($PSHOME,'Modules') + ';' + $env:PSModulePath

function Set-CampusInstallation($Source, $InstallDir, $StartupDir, $MenuDir, $Action) {
    $app = Join-Path $InstallDir 'CampusLogin.ps1'
    $shell = New-Object -ComObject WScript.Shell
    $exe = Join-Path $PSHOME 'powershell.exe'
    $links = [ordered]@{}
    $links[(Join-Path $StartupDir '校园网自动登录.lnk')] = 'Watch'
    $links[(Join-Path $MenuDir '设置校园网账号.lnk')] = 'Setup'
    foreach ($path in $links.Keys) {
        if (Test-Path -LiteralPath $path) {
            $old = $shell.CreateShortcut($path)
            if ($old.TargetPath -ne $exe -or $old.Arguments -notlike ('*"' + [WildcardPattern]::Escape($app) + '"*')) {
                throw "同名快捷方式指向其他程序，请先检查 $path"
            }
        }
    }
    if ($Action -eq 'Install') {
        foreach ($dir in $InstallDir,$MenuDir,$StartupDir) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
        foreach ($name in 'school.json','CampusLogin.ps1') {
            $from = Join-Path $Source $name
            $to = Join-Path $InstallDir $name
            if ($from -ne $to) { Copy-Item -LiteralPath $from -Destination $to -Force }
        }
        foreach ($path in $links.Keys) {
            $link = $shell.CreateShortcut($path)
            $link.TargetPath = $exe
            $link.Arguments = '-NoProfile -STA -File "' + $app + '" -Mode ' + $links[$path]
            if ($links[$path] -eq 'Watch') { $link.Arguments = '-WindowStyle Hidden ' + $link.Arguments }
            $link.WorkingDirectory = $InstallDir
            $link.WindowStyle = 7
            $link.Save()
        }
    } else {
        $remaining = @()
        $files = @($links.Keys) + @('CampusLogin.ps1','school.json','account.xml','status.txt' | ForEach-Object { Join-Path $InstallDir $_ })
        foreach ($path in $files) {
            try { [IO.File]::Delete($path) }
            catch [IO.DirectoryNotFoundException] { }
            catch { $remaining += $path }
        }
        foreach ($dir in $MenuDir,$InstallDir) {
            try {
                if ([IO.Directory]::Exists($dir) -and [IO.Directory]::GetFileSystemEntries($dir).Count -eq 0) {
                    [IO.Directory]::Delete($dir)
                }
            } catch { $remaining += $dir }
        }
        if ($remaining.Count) {
            throw ("有项目暂时无法删除。请关闭正在使用它们的程序，再运行 Uninstall.cmd。 " + ($remaining -join '、'))
        }
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }
$dir = Join-Path $env:LOCALAPPDATA 'CampusLogin-DrCOM'
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) '阜理工校园网'
$startup = [Environment]::GetFolderPath('Startup')
if ($Mode -eq 'Uninstall') {
    Add-Type -AssemblyName System.Windows.Forms
    $confirm = [Windows.Forms.MessageBox]::Show('删除本机保存的校园网账号、配置、程序和自启项？','卸载阜理工校园网自动连接','YesNo','Question')
    if ($confirm -ne 'Yes') { exit }
}
Set-CampusInstallation $PSScriptRoot $dir $startup $menu $Mode
if ($Mode -eq 'Install') { & (Join-Path $dir 'CampusLogin.ps1') -Mode Setup }
