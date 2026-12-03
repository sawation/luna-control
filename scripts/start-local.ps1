param(
    [int]$Port = 8000,
    [string]$BindAddress = '127.0.0.1'
)

$ErrorActionPreference = 'Stop'
$lunaRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location -LiteralPath $lunaRoot
$lunaPython = Join-Path $lunaRoot '.venv/Scripts/python.exe'
if (-not (Test-Path -LiteralPath $lunaPython)) {
    throw 'Run the Python setup in README.md first.'
}
$lunaDataDir = Join-Path $lunaRoot '.local'
if (-not $env:LUNA_DATA_DIR) { $env:LUNA_DATA_DIR = $lunaDataDir }
if (-not $env:LUNA_JWT_SECRET) {
    [void][IO.Directory]::CreateDirectory($lunaDataDir)
    $lunaSecretPath = Join-Path $lunaDataDir 'jwt-secret'
    if (-not (Test-Path -LiteralPath $lunaSecretPath)) {
        $lunaSecret = [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(48))
        [IO.File]::WriteAllText($lunaSecretPath, $lunaSecret)
    }
    $env:LUNA_JWT_SECRET = [IO.File]::ReadAllText($lunaSecretPath)
}
& $lunaPython -m alembic -c backend/alembic.ini upgrade head
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $lunaPython -m uvicorn backend.app.main:app --host $BindAddress --port $Port
exit $LASTEXITCODE
