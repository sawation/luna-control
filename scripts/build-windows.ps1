param(
    [string]$OutputDirectory,
    [string]$BundleDirectory
)

$ErrorActionPreference = 'Stop'
$client = Join-Path $PSScriptRoot '../apps/client'
if (!$OutputDirectory) { $OutputDirectory = Join-Path $client 'build/deliverables' }
$OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)

if (!$BundleDirectory) {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'Build the Flutter runner on a Windows host with Visual Studio C++ and the Windows SDK.'
    }
    $hostArch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant()
    Push-Location $client
    try {
        $version = flutter --version --machine | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or $version.frameworkVersion -ne '3.50.1') {
            throw 'Install Flutter 3.50.1 and add flutter to PATH.'
        }
        flutter pub get --enforce-lockfile
        if ($LASTEXITCODE -ne 0) { throw 'Dependency resolution failed.' }
        flutter analyze --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'Flutter analysis failed.' }
        flutter test --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'Flutter tests failed.' }
        flutter build windows --release --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'Windows Release build failed.' }
        $BundleDirectory = Join-Path $client "build/windows/$hostArch/runner/Release"
    } finally {
        Pop-Location
    }
}

$bundle = (Resolve-Path -LiteralPath $BundleDirectory).Path
$required = @(
    'luna_control.exe',
    'flutter_windows.dll',
    'data/app.so',
    'data/icudtl.dat',
    'data/flutter_assets/AssetManifest.bin'
)
foreach ($name in $required) {
    $file = Get-Item -LiteralPath (Join-Path $bundle $name)
    if ($file.PSIsContainer -or $file.Length -eq 0) {
        throw "Missing Windows runtime file: $name"
    }
}

$reader = [System.IO.BinaryReader]::new([System.IO.File]::OpenRead((Join-Path $bundle 'luna_control.exe')))
try {
    if ($reader.ReadUInt16() -ne 0x5A4D) { throw 'The runner is not a Windows executable.' }
    $reader.BaseStream.Position = 60
    $peOffset = $reader.ReadUInt32()
    if ($peOffset -gt ($reader.BaseStream.Length - 6)) { throw 'Invalid executable header.' }
    $reader.BaseStream.Position = $peOffset
    if ($reader.ReadUInt32() -ne 0x4550) { throw 'Invalid executable header.' }
    $architecture = switch ($reader.ReadUInt16()) {
        0x8664 { 'x64' }
        0xAA64 { 'arm64' }
        default { throw 'The Luna Control runner must be x64 or ARM64.' }
    }
} finally {
    $reader.Dispose()
}

$relative = [System.IO.Path]::GetRelativePath($bundle, $OutputDirectory)
$parentPrefix = "..$([IO.Path]::DirectorySeparatorChar)"
if (![IO.Path]::IsPathRooted($relative) -and $relative -ne '..' -and !$relative.StartsWith($parentPrefix)) {
    throw 'The output directory must be outside the bundle directory.'
}
$output = [System.IO.Directory]::CreateDirectory($OutputDirectory).FullName
$zip = Join-Path $output "luna-control-windows-$architecture.zip"
$temporary = Join-Path $output ("luna-control-" + [Guid]::NewGuid() + ".zip")
try {
    [System.IO.Compression.ZipFile]::CreateFromDirectory($bundle, $temporary)
    $archive = [System.IO.Compression.ZipFile]::OpenRead($temporary)
    try {
        foreach ($name in $required) {
            $entry = $archive.GetEntry($name)
            if (!$entry -or $entry.Length -eq 0) { throw "Archive validation failed: $name" }
        }
    } finally {
        $archive.Dispose()
    }
    Move-Item -LiteralPath $temporary -Destination $zip -Force
    $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $([IO.Path]::GetFileName($zip))" | Set-Content -LiteralPath "$zip.sha256" -Encoding ascii
    Write-Output $zip
} finally {
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
}
