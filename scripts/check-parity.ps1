param([string]$OutputFile)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
function Read-ProjectFile([string]$relative) {
    [IO.File]::ReadAllText((Join-Path $root $relative))
}
function Read-VersionField([string]$source, [string]$pattern) {
    $values = @([regex]::Matches($source, $pattern) | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    if ($values.Count -ne 1) { throw "Expected one value for $pattern" }
    $values[0]
}
$ios = Read-ProjectFile 'ios/PrivSong.xcodeproj/project.pbxproj'
$android = Read-ProjectFile 'androidpad/app/build.gradle.kts'
$swiftVersion = Read-VersionField $ios 'MARKETING_VERSION = ([\d.]+);'
$swiftBuild = Read-VersionField $ios 'CURRENT_PROJECT_VERSION = (\d+);'
$appVersion = Read-VersionField $android '(?m)^\s*versionName = "([\d.]+)"'
$appBuild = Read-VersionField $android '(?m)^\s*versionCode = (\d+)'
$windows = Read-VersionField ((Read-ProjectFile 'windows/Cargo.toml') -split '(?m)^\[features\]')[0] '(?m)^version = "([\d.]+)"'
$web = Read-VersionField (Read-ProjectFile 'web/package.json') '(?m)^\s*"version": "([\d.]+)"'
if ("$swiftVersion.$swiftBuild" -ne $windows -or "$appVersion.$appBuild" -ne $windows -or $web -ne $windows) {
    throw "Versions differ: iOS $swiftVersion.$swiftBuild, Android $appVersion.$appBuild, Windows $windows, Web $web"
}
$fixture = (Read-ProjectFile 'tests/fixtures/cloud-login.json').Trim()
$cases = ConvertFrom-Json -InputObject $fixture
if ($cases.Count -lt 1) { throw 'Missing cloud login cases' }
foreach ($path in @(
    'ios/PrivSongTests/NeteaseTests.swift',
    'androidpad/app/src/test/java/com/privsong/app/NeteaseTest.kt',
    'windows/src/netease/client.rs',
    'web/test/netease.test.ts'
)) {
    if (!(Read-ProjectFile $path).Contains($fixture)) { throw "Cloud login test data differs in $path" }
}
$protocol = (Read-ProjectFile 'tests/fixtures/fnos-protocol.json').Trim()
foreach ($path in @(
    'androidpad/app/src/test/java/com/privsong/app/FnosTest.kt',
    'ios/PrivSongTests/FnosTests.swift',
    'windows/src/data/fnos.rs',
    'web/test/fnos-protocol.test.ts'
)) {
    if (!(Read-ProjectFile $path).Contains($protocol)) { throw "fnOS protocol test data differs in $path" }
}
if ($OutputFile) {
    if ($appVersion -notmatch '^\d+\.\d+$') { throw "Invalid version $appVersion" }
    Add-Content -LiteralPath $OutputFile -Value @("version=$appVersion", "build=$appBuild") -Encoding utf8
}
Write-Output "Versions agree ($windows). The test suites include the same $($cases.Count) cloud login cases and fnOS protocol cases."
