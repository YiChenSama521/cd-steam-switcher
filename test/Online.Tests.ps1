#Requires -Version 3.0
# 联网同步模块回归：全部使用临时目录与固定数据，不访问网络，不触碰真实 Steam/游戏目录。
. (Join-Path $PSScriptRoot 'TestUtils.ps1')
. (Join-Path $PSScriptRoot '..\lib\Common.ps1')
. (Join-Path $PSScriptRoot '..\lib\Vdf.ps1')
. (Join-Path $PSScriptRoot '..\lib\Acf.ps1')
. (Join-Path $PSScriptRoot '..\lib\SteamEnv.ps1')
. (Join-Path $PSScriptRoot '..\lib\Registry.ps1')
. (Join-Path $PSScriptRoot '..\lib\Ui.ps1')
. (Join-Path $PSScriptRoot '..\lib\SteamConsole.ps1')
. (Join-Path $PSScriptRoot '..\lib\Online.ps1')

Start-TestRun

$tmpRoot = Join-Path $env:TEMP ('cdsw_online_test_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
$stateDir = Join-Path $tmpRoot 'state'
New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
$script:OnlineStateDir = $stateDir

$utf8 = New-Object System.Text.UTF8Encoding($false)

try {
    # ---- SteamCMD 接口 JSON（真实结构：branches 位于 depots 下） ----
    $json = @'
{
  "status": "success",
  "data": {
    "3321460": {
      "appid": "3321460",
      "common": { "name": "Crimson Desert Enhanced" },
      "config": {
        "installdir": "Crimson Desert",
        "launch": { "0": { "executable": "bin64/CrimsonDesert.exe" } }
      },
      "depots": {
        "baselanguages": "schinese",
        "branches": {
          "public": {
            "buildid": "27311695",
            "timebuildupdated": "1796979140",
            "timeupdated": "1796979140"
          }
        },
        "hasdepotsindlc": "1",
        "3321461": {
          "config": { "osarch": "64" },
          "manifests": {
            "public": {
              "download": "115031949200",
              "gid": "5877524775227622829",
              "size": "151911154787"
            }
          }
        }
      }
    }
  }
}
'@
    Assert-Equal 14 ($json.ToCharArray() | Where-Object { $_ -eq '{' }).Count '夹具开括号配平'
    Assert-Equal 14 ($json.ToCharArray() | Where-Object { $_ -eq '}' }).Count '夹具闭括号配平'
    $online = ConvertFrom-SteamCmdNetAppInfo -Json $json
    Assert-Equal '27311695' $online.BuildId '接口解析 buildid'
    Assert-Equal '5877524775227622829' $online.Manifest '接口解析 manifest'
    Assert-Equal '151911154787' $online.Size '接口解析 size'
    Assert-Equal '1796979140' $online.BuildUnixTime '接口解析构建时间'
    Assert-Equal 'Crimson Desert Enhanced' $online.Name '接口解析名称'
    Assert-Equal 'steamcmd.net' $online.Source '接口来源标记'

    # ---- 异常输入必须抛错，不落脏数据 ----
    $threw = $false
    try { ConvertFrom-SteamCmdNetAppInfo -Json '{"status":"failure","data":{}}' | Out-Null } catch { $threw = $true }
    Assert-True $threw '失败状态抛错'
    $threw = $false
    try { ConvertFrom-SteamCmdNetAppInfo -Json '{"status":"success","data":{"3321460":{"config":{"branches":{"public":{"buildid":"1"}}}}}}' | Out-Null } catch { $threw = $true }
    Assert-True $threw '缺少 manifest 抛错'
    $threw = $false
    try { ConvertFrom-SteamCmdNetAppInfo -Json '这不是 JSON' | Out-Null } catch { $threw = $true }
    Assert-True $threw '非 JSON 抛错'

    # ---- Steam 控制台 app_info_print 文本抓取 + VDF 解析（共用提取路径） ----
    $consoleLines = @(
        '[2026-12-11 19:30:00] ExecCommandLine: "app_info_print 3321460"',
        '"3321460"',
        '{',
        "`t`"depots`"",
        "`t{",
        "`t`t`"branches`"",
        "`t`t{",
        "`t`t`t`"public`"",
        "`t`t`t{",
        "`t`t`t`t`"buildid`"`t`t`"27311695`"",
        "`t`t`t`t`"timeupdated`"`t`t`"1796979140`"",
        "`t`t`t}",
        "`t`t}",
        "`t`t`"3321461`"",
        "`t`t{",
        "`t`t`t`"manifests`"",
        "`t`t`t{",
        "`t`t`t`t`"public`"",
        "`t`t`t`t{",
        "`t`t`t`t`t`"gid`"`t`t`"5877524775227622829`"",
        "`t`t`t`t`t`"size`"`t`t`"151911154787`"",
        "`t`t`t`t}",
        "`t`t`t}",
        "`t`t}",
        "`t}",
        '}',
        '[2026-12-11 19:30:05] 其他日志行'
    )
    $block = ConvertTo-AppInfoConsoleBlock -Lines $consoleLines
    Assert-True ([bool]$block) '抓取控制台 VDF 块'
    $fromConsole = ConvertFrom-SteamAppInfoVdf -Text $block
    Assert-Equal '27311695' $fromConsole.BuildId '控制台解析 buildid'
    Assert-Equal '5877524775227622829' $fromConsole.Manifest '控制台解析 manifest'
    Assert-Equal 'steam-console' $fromConsole.Source '控制台来源标记'
    Assert-True ($null -eq (ConvertTo-AppInfoConsoleBlock -Lines @('[2026-12-11 19:30:00] 普通日志', '"3321460" 只是值'))) '无 app_info_print 时不误判'

    # ---- meta\0.paver 版本号 ----
    $gameDir = Join-Path $tmpRoot 'game'
    New-Item -ItemType Directory -Path (Join-Path $gameDir 'meta') -Force | Out-Null
    $paverBytes = [byte[]]@(0x02,0x00,0x07,0x00,0x01,0x00)
    [IO.File]::WriteAllBytes((Join-Path $gameDir 'meta\0.paver'), $paverBytes)
    Assert-Equal '2.07.01' (Get-InstalledGameVersionLabel -GameDir $gameDir) 'paver 解析版本号'
    Assert-Equal '' (Get-InstalledGameVersionLabel -GameDir (Join-Path $tmpRoot '不存在')) '缺失 paver 返回空'

    # ---- 合并进版本登记表 ----
    $registryPath = Join-Path $tmpRoot 'versions.json'
    $base = Read-VersionRegistry -Path (Join-Path $PSScriptRoot '..\versions.json')
    # 只保留 buildid 小于夹具的条目，避免真实登记表里出现更新版本后影响“最新在首位”断言。
    $baselineItems = @($base.versions | Where-Object { [int64]$_.buildid -lt 27311695 -and [string]$_.manifest -ne '5877524775227622829' -and [string]$_.id -ne '2.03.02' })
    $baselineItems += [pscustomobject]@{ id = 'build.27311695'; label = 'Build 27311695'; release_date = '2026-12-10'; buildid = [int64]27311695; manifest = '5877524775227622829'; exe_sha256 = ''; notes = '从 Steam content_log 自动发现；版本名称待补充'; source = 'steam-log'; verified = $true }
    $baselineItems += [pscustomobject]@{ id = '2.03.02'; label = '2.03.02'; release_date = '2026-09-24'; buildid = [int64]25477059; manifest = '8201393788450828800'; exe_sha256 = ''; notes = '当前最新（本机 09-24 更新）'; source = 'local-acf'; verified = $true }
    $base.versions = $baselineItems
    Save-VersionRegistry -Registry $base -Path $registryPath
    $baselineCount = @($baselineItems).Count

    $online | Add-Member -NotePropertyName VersionLabel -NotePropertyValue '2.07.01' -Force
    $online | Add-Member -NotePropertyName LabelSource -NotePropertyValue '本机 meta\0.paver' -Force

    $merge = Merge-OnlineLatestIntoRegistry -Latest $online -Path $registryPath
    Assert-Equal '2.07.01' $merge.EntryId '合并使用版本号作为条目 id'
    Assert-True ([bool]$merge.Promoted) 'Build 占位名升级为正式版本号'
    Assert-True ([bool]$merge.Changed) '合并产生变更'

    $entries = @((Read-VersionRegistry -Path $registryPath).versions)
    Assert-Equal $baselineCount $entries.Count '升级而非新增条目'
    Assert-Equal 1 (@($entries | Where-Object { [string]$_.manifest -eq '5877524775227622829' }).Count) '同一 manifest 只保留一条'
    Assert-Equal '2.07.01' (@($entries | Where-Object { [string]$_.manifest -eq '5877524775227622829' })[0].id) '升级后条目 id'
    Assert-Equal '2.07.01' (@($entries | Where-Object { [string]$_.manifest -eq '5877524775227622829' })[0].label) '升级后条目 label'
    Assert-True (-not (@($entries | Where-Object { [string]$_.notes -match '当前最新' }).Count)) '旧的“当前最新”标记已清理'
    Assert-True (@($entries | Where-Object { [string]$_.notes -match '历史版本' }).Count -ge 1) '旧条目改记为历史版本'

    $list = @(Get-VersionList -Path $registryPath)
    Assert-Equal '2.07.01' $list[0].id '列表首条为最新版本'
    Assert-Equal '27311695' $list[0].buildid '列表首条 buildid 为夹具版本'
    Assert-True ([int64]$list[0].buildid -gt [int64]$list[1].buildid) '列表按 buildid 降序'

    # ---- 幂等：重复合并不产生变更 ----
    $mergeAgain = Merge-OnlineLatestIntoRegistry -Latest $online -Path $registryPath
    Assert-True (-not [bool]$mergeAgain.Changed) '重复合并无变更'
    Assert-Equal $entries.Count @((Read-VersionRegistry -Path $registryPath).versions).Count '重复合并后条目数不变'

    # ---- 内置 ACF 模板同步（用临时模板，不碰仓库模板） ----
    $templatePath = Join-Path $tmpRoot 'appmanifest_3321460.acf'
    $tab = [char]9
    $template = @(
        '"AppState"'
        '{'
        ($tab + '"appid"' + $tab + $tab + '"3321460"')
        ($tab + '"LauncherPath"' + $tab + $tab + '"__STEAM_PATH__\\steam.exe"')
        ($tab + '"buildid"' + $tab + $tab + '"25477059"')
        ($tab + '"TargetBuildID"' + $tab + $tab + '"25477059"')
        ($tab + '"InstalledDepots"')
        '{'
        ($tab + $tab + '"3321461"')
        '{'
        ($tab + $tab + $tab + '"manifest"' + $tab + $tab + '"8201393788450828800"')
        ($tab + $tab + $tab + '"size"' + $tab + $tab + '"152135615535"')
        '}'
        '}'
        '}'
    ) -join [Environment]::NewLine
    [IO.File]::WriteAllText($templatePath, $template, $utf8)

    Assert-True ([bool](Update-BundledAcfTemplate -Latest $online -TemplatePath $templatePath)) '模板同步产生变更'
    Assert-True (-not [bool](Update-BundledAcfTemplate -Latest $online -TemplatePath $templatePath)) '模板重复同步无变更'
    $stateNode = Get-AcfAppState -Node (Read-VdfFile -Path $templatePath)
    Assert-Equal '27311695' (Get-VdfPathValue -Node $stateNode -Path @('buildid')) '模板 buildid 已更新'
    Assert-Equal '27311695' (Get-VdfPathValue -Node $stateNode -Path @('TargetBuildID')) '模板 TargetBuildID 已更新'
    Assert-Equal '5877524775227622829' (Get-VdfPathValue -Node $stateNode -Path @('InstalledDepots','3321461','manifest')) '模板主 Depot manifest 已更新'
    # VDF 解析会把文件里的 \\ 还原成单个 \，这里校验还原后的值。
    Assert-Equal '__STEAM_PATH__\steam.exe' (Get-VdfPathValue -Node $stateNode -Path @('LauncherPath')) '模板占位符保留'

    # ---- 无版本号时退回 build.<id> ----
    $noLabel = [pscustomobject]@{ BuildId = '27999999'; Manifest = '1234567890123456789'; Size = [int64]1000; BuildUnixTime = [int64]0; Name = ''; Source = 'steamcmd.net'; VersionLabel = ''; LabelSource = '' }
    $mergeNoLabel = Merge-OnlineLatestIntoRegistry -Latest $noLabel -Path $registryPath
    Assert-Equal 'build.27999999' $mergeNoLabel.EntryId '无版本号时使用 build 占位名'
    Assert-Equal 'Build 27999999' (@((Read-VersionRegistry -Path $registryPath).versions | Where-Object { $_.id -eq 'build.27999999' })[0].label) '占位条目 label'

    # ---- 缓存与设置写入临时状态目录 ----
    Save-LatestVersionCache -Latest ([pscustomobject]@{ BuildId = '27311695'; Manifest = '5877524775227622829'; Size = [int64]151911154787; BuildUnixTime = [int64]1796979140; Name = 'Crimson Desert Enhanced'; Source = 'steamcmd.net'; VersionLabel = '2.07.01'; LabelSource = 'Steam 官方公告 Patch Notes' })
    $cache = Read-LatestVersionCache
    Assert-Equal '27311695' $cache.BuildId '缓存 buildid'
    Assert-Equal '2.07.01' $cache.VersionLabel '缓存版本号'
    Assert-True ($cache.CacheAgeHours -lt 1) '缓存带新鲜度信息'

    Assert-Equal 'True' $((Get-OnlineSettings).AutoCheck) '默认自动检查开启'
    Save-OnlineSettings -Settings ([pscustomobject]@{ AutoCheck = $false; TimeoutSec = 15; Proxy = 'http://127.0.0.1:7890' })
    $settings = Get-OnlineSettings
    Assert-Equal 'False' $settings.AutoCheck '自动检查设置已保存'
    Assert-Equal 'http://127.0.0.1:7890' $settings.Proxy '代理设置已保存'
    Assert-True (Test-Path -LiteralPath (Join-Path $stateDir 'online-settings.json') -PathType Leaf) '设置写入临时状态目录'

    # ---- 断网快速失败：不可达主机应立即抛错 ----
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $threw = $false
    try { Invoke-OnlineHttpText -Url 'https://no-such-host.invalid/v1/info/3321460' -TimeoutSec 12 | Out-Null } catch { $threw = $true }
    $sw.Stop()
    Assert-True $threw '不可达主机抛错'
    Assert-True ($sw.Elapsed.TotalSeconds -lt 10) '断网时快速失败，不长时间等待超时'
} finally {
    if (Test-Path -LiteralPath $tmpRoot) { [System.IO.Directory]::Delete($tmpRoot, $true) }
}

Complete-TestRun
