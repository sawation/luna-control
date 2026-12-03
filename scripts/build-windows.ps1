$ErrorActionPreference = 'Stop'
$client = Join-Path $PSScriptRoot '..\apps\client'
Push-Location $client
try {
    $version = flutter --version --machine | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $version.frameworkVersion -ne '3.50.1') {
        throw 'Install Flutter 3.50.1 and add flutter to PATH.'
    }
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'Dependency resolution failed.' }
    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw 'Flutter analysis failed.' }
    flutter test
    if ($LASTEXITCODE -ne 0) { throw 'Flutter tests failed.' }
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw 'Windows Release build failed.' }
    Get-ChildItem 'build\windows' -Recurse -Filter 'luna_control.exe' |
        Where-Object { $_.Directory.Name -eq 'Release' } |
        Select-Object -ExpandProperty FullName
} finally {
    Pop-Location
}
