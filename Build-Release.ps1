param([Parameter(Mandatory)][string]$OutputPath)
$ErrorActionPreference = 'Stop'
$env:PSModulePath = [IO.Path]::Combine($PSHOME,'Modules') + ';' + $env:PSModulePath
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
if ([IO.Path]::GetExtension($output) -ne '.zip') { throw '请指定 ZIP 输出路径。' }
if (Test-Path -LiteralPath $output) { throw "输出文件已存在 $output" }

$workspace = Join-Path ([IO.Path]::GetTempPath()) ('FYLG-release-' + [guid]::NewGuid().ToString('N'))
$payload = Join-Path $workspace 'payload'
$packageName = [IO.Path]::GetFileNameWithoutExtension($output)
$project = Join-Path $payload $packageName
$candidate = Join-Path $workspace 'candidate.zip'
$verifyDir = Join-Path $workspace 'verify'
$pendingOutput = Join-Path ([IO.Path]::GetDirectoryName($output)) ([guid]::NewGuid().ToString('N') + '.tmp')
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$files = '.gitattributes','.gitignore','Build-Release.ps1','CampusLogin.ps1','Install.cmd','Manage.ps1','README.md','Uninstall.cmd','school.json'
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Directory]::CreateDirectory((Join-Path $project 'tests')) | Out-Null
    foreach ($file in $files) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $project }
    $tests = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'tests') -File -Filter 'verify*.ps1' | Sort-Object Name)
    if (!$tests.Count) { throw '找不到验证脚本，未生成发布包。' }
    foreach ($test in $tests) { Copy-Item -LiteralPath $test.FullName -Destination (Join-Path $project 'tests') }

    [IO.Compression.ZipFile]::CreateFromDirectory($payload,$candidate,[IO.Compression.CompressionLevel]::Optimal,$false)
    [IO.Compression.ZipFile]::ExtractToDirectory($candidate,$verifyDir)
    foreach ($test in $tests) {
        $testPath = Join-Path (Join-Path $verifyDir $packageName) ('tests/' + $test.Name)
        & $windowsPowerShell -NoProfile -STA -File $testPath
        if ($LASTEXITCODE -ne 0) { throw "发布包测试未通过 $($test.Name)" }
    }
    [IO.File]::Copy($candidate,$pendingOutput,$false)
    [IO.File]::Move($pendingOutput,$output)
    "已验证并生成 $output"
} finally {
    [IO.File]::Delete($pendingOutput)
    if ([IO.Directory]::Exists($workspace)) {
        $resolved = (Resolve-Path -LiteralPath $workspace).Path
        if ($resolved -ieq $workspace) { [IO.Directory]::Delete($resolved,$true) }
    }
}
