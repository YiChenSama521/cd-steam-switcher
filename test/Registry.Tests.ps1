#Requires -Version 3.0
. (Join-Path $PSScriptRoot 'TestUtils.ps1')
. (Join-Path $PSScriptRoot '..\lib\Registry.ps1')
Start-TestRun
$registryPath = Join-Path $PSScriptRoot '..\versions.json'
$raw = Read-VersionRegistry -Path $registryPath
$versions = @(Get-VersionList -Path $registryPath)
Assert-True ($versions.Count -ge 4) '登记表至少包含四个 2.x 版本'
Assert-Equal @($raw.versions | Where-Object { (Test-VersionScope $_.id) -or ([string]$_.id -like 'build.*') }).Count $versions.Count '列表包含全部 2.x 与 Build 占位条目'
$sorted = $true
for ($i = 0; $i -lt $versions.Count - 1; $i++) {
    if ([int64]$versions[$i].buildid -lt [int64]$versions[$i + 1].buildid) { $sorted = $false; break }
}
Assert-True $sorted '版本按 buildid 降序'
$maxBuild = [int64](($versions | Measure-Object -Property buildid -Maximum).Maximum)
Assert-Equal $maxBuild ([int64]$versions[0].buildid) '首位条目即最大 buildid'
Assert-True (-not [string]::IsNullOrWhiteSpace([string]$versions[0].manifest)) '首位条目有 manifest'
Assert-True (-not [string]::IsNullOrWhiteSpace([string]$versions[0].id)) '首位条目有 id'
Assert-True (Test-VersionScope '2.0.02') '2.x 在范围内'
Assert-True (-not (Test-VersionScope '1.12.00')) '1.x 排除'
Assert-Equal 1 (Compare-GameVersion '2.01.00' '2.00.01') '版本比较'
Assert-Equal 0 (Compare-GameVersion '2.0.02' '2.00.02') '补零比较'
$m=Find-VersionByManifest -Manifest '2880351385118582388' -Path (Join-Path $PSScriptRoot '..\versions.json')
Assert-Equal '2.00.02' $m.id '按 manifest 查找'
Complete-TestRun
