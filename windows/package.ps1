# Builds the release into dist\: PrivSong.exe, which runs by itself, and the installer when Inno
# Setup 6 is installed. CI runs this same script.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$manifest = Get-Content Cargo.toml -Raw
if ($manifest -notmatch '(?m)^version = "(\d+)\.(\d+)\.(\d+)"') { throw 'no version in Cargo.toml' }
$version = "$($Matches[1]).$($Matches[2]).$($Matches[3])"
# 1.0.19 is 1.0 (19), written 1.0-19 in file names and tags as on the other platforms.
$display = "$($Matches[1]).$($Matches[2])-$($Matches[3])"

cargo build --release --locked
if ($LASTEXITCODE) { throw 'the build failed' }

New-Item -ItemType Directory -Force dist | Out-Null
Copy-Item target\release\privsong.exe dist\PrivSong.exe -Force

$iscc = @(
    (Get-Command iscc -ErrorAction SilentlyContinue).Source
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if ($iscc) {
    & $iscc /Qp "/DVersion=$version" "/DDisplay=$display" installer\PrivSong.iss
    if ($LASTEXITCODE) { throw 'packing the installer failed' }
} else {
    Write-Warning 'Inno Setup 6 is not installed, so there is no installer.'
}
Get-ChildItem dist -File | Select-Object Name, @{ n = 'MB'; e = { [math]::Round($_.Length / 1MB, 1) } } | Format-Table | Out-String
