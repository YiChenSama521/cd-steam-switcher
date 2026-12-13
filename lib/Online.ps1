# 联网获取“最新公开版本”，并同步版本登记表与内置 ACF 模板
#Requires -Version 3.0
#
# 数据源（按顺序尝试）：
#   1) SteamCMD 公共接口 https://api.steamcmd.net/v1/info/<appid>
#      免登录，返回 Steam appinfo：branches.public.buildid 与主 Depot 的
#      manifests.public.gid / size。这是“最新版本”的主要来源。
#   2) Steam 客户端控制台 app_info_print <appid>
#      在 Steam 控制台执行后，工具从 logs\console_log.txt 抓取 VDF 文本，
#      再用工具自带的 VDF 解析器读取 buildid / manifest / size。
#      纯官方通道，不需要第三方站点。
#   3) state\latest-version.json 缓存（离线兜底，避免断网时登记表回退）。
#
# 版本号（2.07.01 这类）来源：
#   a) 本机已安装的 Build 与联网 Build 一致时，读游戏目录 meta\0.paver；
#   b) 否则从 Steam 官方公告标题 "Patch Notes Version x.y.z" 取版本号；
#   c) 都拿不到时，登记为 build.<buildid>，不影响下载与锁定。

function Get-OnlineDefaultAppId {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:AppId)) { return [string]$script:AppId }
    return '3321460'
}

function Get-OnlineDefaultDepotId {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:MainDepotId)) { return [string]$script:MainDepotId }
    return '3321461'
}

function Get-OnlineSteamCmdApiUrl {
    return ('https://api.steamcmd.net/v1/info/' + (Get-OnlineDefaultAppId))
}

function Get-OnlineNewsApiUrl {
    return ('https://api.steampowered.com/ISteamNews/GetNewsForApp/v2/?appid=' + (Get-OnlineDefaultAppId) + '&count=40&maxlength=0&format=json')
}

function ConvertTo-Int64Safe {
    param($Value)
    if ($null -eq $Value) { return [int64]0 }
    $result = [int64]0
    if ([int64]::TryParse([string]$Value, [ref]$result)) { return $result }
    return [int64]0
}

function Get-NodeValue {
    param($Node, [string]$Name)
    if ($null -eq $Node -or [string]::IsNullOrEmpty($Name)) { return $null }
    if ($Node -is [System.Collections.IDictionary]) {
        if ($Node.Contains($Name)) { return $Node[$Name] }
        return $null
    }
    $props = $Node.PSObject.Properties
    if ($null -eq $props) { return $null }
    $p = $props[$Name]
    if ($p) { return $p.Value }
    return $null
}

# ---- 本地设置与缓存 ----

# 在线模块的状态目录。测试或嵌入场景可设置 $script:OnlineStateDir 指向临时目录，
# 避免把缓存和设置写进仓库的 state\。
function Get-OnlineStateDir {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:OnlineStateDir)) { return [string]$script:OnlineStateDir }
    return (Get-StateDir)
}

function Get-OnlineSettingsPath { Join-Path (Get-OnlineStateDir) 'online-settings.json' }

function Get-OnlineSettings {
    $result = [pscustomobject]@{ AutoCheck = $true; TimeoutSec = 12; Proxy = '' }
    $path = Get-OnlineSettingsPath
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        try {
            $saved = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
            if ($null -ne $saved.AutoCheck) { $result.AutoCheck = [bool]$saved.AutoCheck }
            $timeout = ConvertTo-Int64Safe (Get-NodeValue -Node $saved -Name 'TimeoutSec')
            if ($timeout -gt 0) { $result.TimeoutSec = [int]$timeout }
            $proxy = [string](Get-NodeValue -Node $saved -Name 'Proxy')
            if (-not [string]::IsNullOrWhiteSpace($proxy)) { $result.Proxy = $proxy }
        } catch { }
    }
    if ($result.TimeoutSec -lt 5) { $result.TimeoutSec = 5 }
    if ($result.TimeoutSec -gt 60) { $result.TimeoutSec = 60 }
    return $result
}

function Save-OnlineSettings {
    param([Parameter(Mandatory = $true)]$Settings)
    $dir = Get-OnlineStateDir
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [pscustomobject]@{
        AutoCheck  = [bool]$Settings.AutoCheck
        TimeoutSec = [int]$Settings.TimeoutSec
        Proxy      = [string]$Settings.Proxy
    } | ConvertTo-Json | Set-Content -LiteralPath (Get-OnlineSettingsPath) -Encoding UTF8
}

function Get-LatestVersionCachePath { Join-Path (Get-OnlineStateDir) 'latest-version.json' }

function Read-LatestVersionCache {
    $path = Get-LatestVersionCachePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $saved = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
        $build = [string](Get-NodeValue -Node $saved -Name 'BuildId')
        $manifest = [string](Get-NodeValue -Node $saved -Name 'Manifest')
        if ([string]::IsNullOrWhiteSpace($build) -or [string]::IsNullOrWhiteSpace($manifest)) { return $null }
        $fetched = [string](Get-NodeValue -Node $saved -Name 'FetchedUtc')
        $ageHours = [double]999999
        if (-not [string]::IsNullOrWhiteSpace($fetched)) {
            try {
                $stamp = [DateTime]::Parse($fetched, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
                $ageHours = ([DateTime]::UtcNow - $stamp.ToUniversalTime()).TotalHours
            } catch { }
        }
        return [pscustomobject]@{
            BuildId        = $build
            Manifest       = $manifest
            Size           = ConvertTo-Int64Safe (Get-NodeValue -Node $saved -Name 'Size')
            BuildUnixTime  = ConvertTo-Int64Safe (Get-NodeValue -Node $saved -Name 'BuildUnixTime')
            Name           = [string](Get-NodeValue -Node $saved -Name 'Name')
            VersionLabel   = [string](Get-NodeValue -Node $saved -Name 'VersionLabel')
            LabelSource    = [string](Get-NodeValue -Node $saved -Name 'LabelSource')
            Source         = [string](Get-NodeValue -Node $saved -Name 'Source')
            FetchedUtc     = $fetched
            CacheAgeHours  = $ageHours
        }
    } catch {
        return $null
    }
}

function Save-LatestVersionCache {
    param([Parameter(Mandatory = $true)]$Latest)
    $dir = Get-OnlineStateDir
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $record = [pscustomobject]@{
        BuildId       = [string]$Latest.BuildId
        Manifest      = [string]$Latest.Manifest
        Size          = ConvertTo-Int64Safe $Latest.Size
        BuildUnixTime = ConvertTo-Int64Safe $Latest.BuildUnixTime
        Name          = [string]$Latest.Name
        VersionLabel  = [string]$Latest.VersionLabel
        LabelSource   = [string]$Latest.LabelSource
        Source        = [string]$Latest.Source
        FetchedUtc    = [DateTime]::UtcNow.ToString('o')
    }
    $record | ConvertTo-Json | Set-Content -LiteralPath (Get-LatestVersionCachePath) -Encoding UTF8
}

# ---- HTTP ----

function Test-OnlineTcpReachable {
    param([string]$HostName, [int]$Port = 443, [int]$TimeoutMs = 3000)
    $client = $null
    try {
        $client = New-Object Net.Sockets.TcpClient
        $task = $client.ConnectAsync($HostName, $Port)
        if ($task.Wait($TimeoutMs)) { return [bool]$client.Connected }
        return $false
    } catch {
        return $false
    } finally {
        if ($client) { try { $client.Close() } catch { } }
    }
}

function Invoke-OnlineHttpText {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [int]$TimeoutSec = 12,
        [string]$Proxy = ''
    )
    if ($TimeoutSec -lt 5) { $TimeoutSec = 5 }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
    } catch { }

    # 先做 3 秒 TCP 探测：完全断网时立刻失败，避免启动时卡在三个超时通道上。
    # 走代理时不做直连探测（直连不通但代理可用是正常情况）。
    $uri = $null
    try { $uri = [Uri]$Url } catch { $uri = $null }
    if ([string]::IsNullOrWhiteSpace($Proxy) -and $null -ne $uri -and $uri.IsAbsoluteUri) {
        if (-not (Test-OnlineTcpReachable -HostName $uri.Host -Port $uri.Port -TimeoutMs 3000)) {
            throw ('无法连接 ' + $uri.Host + ':' + $uri.Port + '（网络不可达或被拦截）')
        }
    }

    $errors = New-Object System.Collections.Generic.List[string]

    # 方式 1：Invoke-WebRequest（走系统代理设置）
    try {
        $params = @{
            Uri             = $Url
            UseBasicParsing = $true
            TimeoutSec      = $TimeoutSec
            UserAgent       = 'cd-steam-switcher'
        }
        if (-not [string]::IsNullOrWhiteSpace($Proxy)) { $params['Proxy'] = $Proxy }
        $response = Invoke-WebRequest @params
        if ($response -and $response.Content) { return [string]$response.Content }
    } catch {
        $errors.Add('Invoke-WebRequest: ' + $_.Exception.Message)
    }

    # 方式 2：HttpWebRequest（部分受限环境/旧系统上 IWR 不可用时兜底）
    try {
        $request = [Net.WebRequest]::Create($Url)
        $request.Timeout = $TimeoutSec * 1000
        $request.ReadWriteTimeout = $TimeoutSec * 1000
        $request.UserAgent = 'cd-steam-switcher'
        try { $request.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate } catch { }
        if (-not [string]::IsNullOrWhiteSpace($Proxy)) { $request.Proxy = New-Object Net.WebProxy($Proxy) }
        $response = $request.GetResponse()
        $reader = New-Object IO.StreamReader($response.GetResponseStream())
        $text = $reader.ReadToEnd()
        $reader.Close()
        $response.Close()
        if (-not [string]::IsNullOrWhiteSpace($text)) { return $text }
    } catch {
        $errors.Add('HttpWebRequest: ' + $_.Exception.Message)
    }

    # 方式 3：系统自带 curl.exe
    try {
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (-not (Test-Path -LiteralPath $curl -PathType Leaf)) { $curl = 'curl.exe' }
        $tempFile = [IO.Path]::GetTempFileName()
        $curlArgs = @('-s', '-L', '--max-time', [string]$TimeoutSec, '-A', 'cd-steam-switcher', '-o', $tempFile)
        if (-not [string]::IsNullOrWhiteSpace($Proxy)) { $curlArgs += @('-x', $Proxy) }
        $curlArgs += $Url
        $process = Start-Process -FilePath $curl -ArgumentList $curlArgs -NoNewWindow -Wait -PassThru -ErrorAction Stop
        $text = ''
        if (Test-Path -LiteralPath $tempFile) {
            $text = [IO.File]::ReadAllText($tempFile)
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
        if ($process.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($text)) { return $text }
        $errors.Add('curl.exe: 退出码 ' + $process.ExitCode)
    } catch {
        $errors.Add('curl.exe: ' + $_.Exception.Message)
    }

    throw ('联网请求失败：' + ($errors -join ' | '))
}

# ---- 数据源 1：SteamCMD 公共接口 ----

function Get-AppInfoPublicBranch {
    # Steam 的 appinfo 里 branches 挂在 depots 下；第三方镜像或控制台输出可能出现在
    # config 或 app 根节点下，这里全部兼容，取第一个带 public 的节点。
    param($App)
    if ($null -eq $App) { return $null }
    $containers = @(
        (Get-NodeValue -Node (Get-NodeValue -Node $App -Name 'depots') -Name 'branches'),
        (Get-NodeValue -Node (Get-NodeValue -Node $App -Name 'config') -Name 'branches'),
        (Get-NodeValue -Node $App -Name 'branches')
    )
    foreach ($container in $containers) {
        if ($null -eq $container) { continue }
        $public = Get-NodeValue -Node $container -Name 'public'
        if ($null -ne $public) { return $public }
    }
    return $null
}

function Convert-AppInfoNodeToLatestVersion {
    # SteamCMD 接口与 Steam 控制台输出拿到的是同一个 appinfo 结构，
    # 提取 buildid/manifest/size 的逻辑完全一致，共用这一处。
    param($App, [Parameter(Mandatory = $true)][string]$Source, [string]$DepotId = '')
    if ([string]::IsNullOrWhiteSpace($DepotId)) { $DepotId = Get-OnlineDefaultDepotId }
    if ($null -eq $App) { throw ('appinfo 数据里没有 AppID 节点：' + $Source) }

    $branch = Get-AppInfoPublicBranch -App $App
    $build = [string](Get-NodeValue -Node $branch -Name 'buildid')
    $buildTime = ConvertTo-Int64Safe (Get-NodeValue -Node $branch -Name 'timeupdated')
    if ($buildTime -le 0) { $buildTime = ConvertTo-Int64Safe (Get-NodeValue -Node $branch -Name 'timebuildupdated') }

    $depot = Get-NodeValue -Node (Get-NodeValue -Node $App -Name 'depots') -Name $DepotId
    $public = Get-NodeValue -Node (Get-NodeValue -Node $depot -Name 'manifests') -Name 'public'
    $manifest = [string](Get-NodeValue -Node $public -Name 'gid')
    $size = ConvertTo-Int64Safe (Get-NodeValue -Node $public -Name 'size')

    if ([string]::IsNullOrWhiteSpace($build) -or [string]::IsNullOrWhiteSpace($manifest)) {
        throw ('appinfo 数据缺少 public 分支的 buildid 或主 Depot manifest：' + $Source)
    }

    return [pscustomobject]@{
        BuildId       = $build
        Manifest      = $manifest
        Size          = $size
        BuildUnixTime = $buildTime
        Name          = [string](Get-NodeValue -Node (Get-NodeValue -Node $App -Name 'common') -Name 'name')
        Source        = $Source
        VersionLabel  = ''
        LabelSource   = ''
    }
}

function ConvertFrom-SteamCmdNetAppInfo {
    param(
        [Parameter(Mandatory = $true)][string]$Json,
        [string]$AppId = '',
        [string]$DepotId = ''
    )
    if ([string]::IsNullOrWhiteSpace($AppId)) { $AppId = Get-OnlineDefaultAppId }
    if ([string]::IsNullOrWhiteSpace($DepotId)) { $DepotId = Get-OnlineDefaultDepotId }

    $root = $Json | ConvertFrom-Json
    $status = [string](Get-NodeValue -Node $root -Name 'status')
    if ($status -ne 'success') { throw ('SteamCMD 接口返回异常状态：' + $status) }

    $app = Get-NodeValue -Node (Get-NodeValue -Node $root -Name 'data') -Name $AppId
    if ($null -eq $app) { throw ('SteamCMD 接口缺少 AppID ' + $AppId + ' 的数据') }

    return (Convert-AppInfoNodeToLatestVersion -App $app -Source 'steamcmd.net' -DepotId $DepotId)
}

function Get-OnlineLatestFromSteamCmdNet {
    param([int]$TimeoutSec = 12, [string]$Proxy = '')
    $json = Invoke-OnlineHttpText -Url (Get-OnlineSteamCmdApiUrl) -TimeoutSec $TimeoutSec -Proxy $Proxy
    return (ConvertFrom-SteamCmdNetAppInfo -Json $json)
}

# ---- 数据源 2：Steam 客户端控制台 app_info_print ----

function Get-VdfBlockFromText {
    param([Parameter(Mandatory = $true)][string]$Text, [Parameter(Mandatory = $true)][int]$StartIndex)
    if ($StartIndex -lt 0 -or $StartIndex -ge $Text.Length) { return $null }
    $depth = 0
    $started = $false
    $inQuote = $false
    $escaped = $false
    for ($i = $StartIndex; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inQuote) {
            if ($escaped) { $escaped = $false; continue }
            if ($ch -eq '\') { $escaped = $true; continue }
            if ($ch -eq '"') { $inQuote = $false }
            continue
        }
        if ($ch -eq '"') { $inQuote = $true; continue }
        if ($ch -eq '{') { $depth++; $started = $true; continue }
        if ($ch -eq '}') {
            $depth--
            if ($started -and $depth -le 0) { return $Text.Substring($StartIndex, $i - $StartIndex + 1) }
        }
    }
    return $null
}

function ConvertTo-AppInfoConsoleBlock {
    param([string[]]$Lines, [string]$AppId = '')
    if ([string]::IsNullOrWhiteSpace($AppId)) { $AppId = Get-OnlineDefaultAppId }
    if ($null -eq $Lines -or $Lines.Count -eq 0) { return $null }

    # console_log.txt 每行可能带 "[2026-12-11 19:30:00] " 前缀；VDF 解析前先剥掉，
    # 否则时间戳会被当成键名，破坏结构。
    $clean = New-Object System.Collections.Generic.List[string]
    foreach ($line in $Lines) { $clean.Add([string]($line -replace '^\[\d{4}-\d{2}-\d{2} \d{1,2}:\d{2}:\d{2}\]\s?', '')) }
    $text = ($clean -join "`n")

    $pattern = '(?m)^[ \t]*"' + [regex]::Escape($AppId) + '"[ \t]*$'
    $candidates = [regex]::Matches($text, $pattern)
    if ($candidates.Count -eq 0) { return $null }

    for ($k = $candidates.Count - 1; $k -ge 0; $k--) {
        $match = $candidates[$k]
        $brace = $text.IndexOf('{', $match.Index)
        if ($brace -lt 0) { continue }
        $between = $text.Substring($match.Index + $match.Length, $brace - $match.Index - $match.Length)
        if ($between -match '[^\s]') { continue }   # 根节点行必须紧跟 '{'
        $block = Get-VdfBlockFromText -Text $text -StartIndex $brace
        if ($block) {
            # 从 AppID 键名开始截取，交给 VDF 解析器时才有根节点。
            $length = ($brace + $block.Length) - $match.Index
            return $text.Substring($match.Index, $length)
        }
    }
    return $null
}

function ConvertFrom-SteamAppInfoVdf {
    param([Parameter(Mandatory = $true)][string]$Text, [string]$AppId = '', [string]$DepotId = '')
    if ([string]::IsNullOrWhiteSpace($AppId)) { $AppId = Get-OnlineDefaultAppId }
    if ([string]::IsNullOrWhiteSpace($DepotId)) { $DepotId = Get-OnlineDefaultDepotId }

    $root = ConvertFrom-VdfText -Text $Text
    $app = Get-NodeValue -Node $root -Name $AppId
    if ($null -eq $app -and $null -ne (Get-NodeValue -Node $root -Name 'appid')) { $app = $root }
    return (Convert-AppInfoNodeToLatestVersion -App $app -Source 'steam-console' -DepotId $DepotId)
}

function Write-OnlineErrorLines {
    param($Errors)
    foreach ($item in @($Errors)) {
        foreach ($part in @([string]$item -split '\s\|\s')) {
            if (-not [string]::IsNullOrWhiteSpace($part)) {
                Write-Host ('         ' + $part.Trim()) -ForegroundColor DarkGray
            }
        }
    }
}

function Get-OnlineLatestFromSteamConsole {
    param([string]$SteamPath = '', [int]$WaitSeconds = 90, [switch]$NoPrompt)

    if ([string]::IsNullOrWhiteSpace($SteamPath)) {
        try { $SteamPath = Get-SteamInstallPath } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($SteamPath)) { throw '未找到 Steam 安装目录，无法使用控制台通道' }

    $logPath = Get-SteamConsoleLogPath -SteamPath $SteamPath
    if (-not $logPath) { throw ('未找到控制台日志：' + $SteamPath + '\logs\console_log.txt（请先启动一次 Steam）') }

    $offset = [int64]0
    try { $offset = (Get-Item -LiteralPath $logPath).Length } catch { $offset = [int64]0 }

    if (-not $NoPrompt) {
        try { Start-SteamConsole -SteamPath $SteamPath } catch { }
        Write-StepInfo '备用通道：请在弹出的 Steam 控制台输入 app_info_print 3321460 并回车。'
        Write-StepInfo ('工具会读取 logs\console_log.txt 的新增内容（最多等待 ' + $WaitSeconds + ' 秒，按任意键取消）。')
    }

    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        $cancelled = $false
        try { if ([Console]::KeyAvailable) { [void][Console]::ReadKey($true); $cancelled = $true } } catch { }
        if ($cancelled) { throw '已取消等待 Steam 控制台输出' }
        $block = $null
        try {
            $text = [IO.File]::ReadAllText($logPath)
            if ($text.Length -gt $offset) {
                $fresh = $text.Substring([int]$offset, $text.Length - [int]$offset)
                $block = ConvertTo-AppInfoConsoleBlock -Lines ($fresh -split "`r?`n")
            }
        } catch { }
        if ($block) { return (ConvertFrom-SteamAppInfoVdf -Text $block) }
        Start-Sleep -Milliseconds 800
    }
    throw ('等待 Steam 控制台 app_info_print 超时（' + $WaitSeconds + ' 秒）')
}

# ---- 版本号来源 ----

function Get-InstalledGameVersionLabel {
    param([string]$GameDir)
    if ([string]::IsNullOrWhiteSpace($GameDir)) { return '' }
    $paver = Join-Path $GameDir 'meta\0.paver'
    if (-not (Test-Path -LiteralPath $paver -PathType Leaf)) { return '' }
    try {
        $bytes = [IO.File]::ReadAllBytes($paver)
        if ($bytes.Length -lt 6) { return '' }
        $major = [BitConverter]::ToUInt16($bytes, 0)
        $minor = [BitConverter]::ToUInt16($bytes, 2)
        $patch = [BitConverter]::ToUInt16($bytes, 4)
        $label = ('{0}.{1:00}.{2:00}' -f $major, $minor, $patch)
        if (Test-VersionScope $label) { return $label }
    } catch { }
    return ''
}

function Get-NewsVersionLabel {
    param([int64]$BuildUnixTime = 0, [int]$TimeoutSec = 10, [string]$Proxy = '')
    try {
        $json = Invoke-OnlineHttpText -Url (Get-OnlineNewsApiUrl) -TimeoutSec $TimeoutSec -Proxy $Proxy
        $root = $json | ConvertFrom-Json
        $items = @(Get-NodeValue -Node (Get-NodeValue -Node $root -Name 'appnews') -Name 'newsitems')
        if ($items.Count -eq 0) { return '' }

        $candidates = New-Object System.Collections.Generic.List[object]

        # 先按严格的 "Version x.y.z" 标题匹配；一个都没命中时，再放宽为官方公告标题里的 x.y.z。
        $patterns = @(
            [pscustomobject]@{ Pattern = '(?i)version\s+v?(\d{1,2})\.(\d{1,2})(?:\.(\d{1,2}))?'; OnlyOfficial = $false }
            [pscustomobject]@{ Pattern = '(?i)(\d{1,2})\.(\d{1,2})(?:\.(\d{1,2}))?'; OnlyOfficial = $true }
        )
        foreach ($pattern in $patterns) {
            foreach ($item in $items) {
                $official = ([string](Get-NodeValue -Node $item -Name 'feedname') -eq 'steam_community_announcements')
                if ($pattern.OnlyOfficial -and -not $official) { continue }
                $title = [string](Get-NodeValue -Node $item -Name 'title')
                if ([string]::IsNullOrWhiteSpace($title)) { continue }
                $match = [regex]::Match($title, $pattern.Pattern)
                if (-not $match.Success) { continue }
                $patchValue = 0
                if ($match.Groups[3].Success) { $patchValue = [int]$match.Groups[3].Value }
                $candidates.Add([pscustomobject]@{
                    Major    = [int]$match.Groups[1].Value
                    Minor    = [int]$match.Groups[2].Value
                    Patch    = $patchValue
                    Date     = ConvertTo-Int64Safe (Get-NodeValue -Node $item -Name 'date')
                    Official = $official
                })
            }
            if ($candidates.Count -gt 0) { break }
        }

        if ($candidates.Count -eq 0) { return '' }

        $best = $null
        if ($BuildUnixTime -gt 0) {
            # 构建时间前后 10 天内的公告里，取时间最接近的一条
            $bestDiff = [double]::MaxValue
            foreach ($candidate in $candidates) {
                $diff = [double]::MaxValue
                if ($candidate.Date -gt 0) { $diff = [Math]::Abs([double]($candidate.Date - $BuildUnixTime)) }
                if ($diff -gt 864000) { continue }
                if ($diff -lt $bestDiff) { $bestDiff = $diff; $best = $candidate }
            }
        }
        if ($null -eq $best) { $best = $candidates | Sort-Object Date -Descending | Select-Object -First 1 }
        if ($null -eq $best) { return '' }

        $label = ('{0}.{1:00}.{2:00}' -f $best.Major, $best.Minor, $best.Patch)
        if (-not (Test-VersionScope $label)) { return '' }
        return $label
    } catch {
        return ''
    }
}

function Get-AcfDepotInfo {
    param([string]$AcfPath, [string]$DepotId = '')
    if ([string]::IsNullOrWhiteSpace($DepotId)) { $DepotId = Get-OnlineDefaultDepotId }
    if ([string]::IsNullOrWhiteSpace($AcfPath)) { return $null }
    if (-not (Test-Path -LiteralPath $AcfPath -PathType Leaf)) { return $null }
    try {
        $node = Read-VdfFile -Path $AcfPath
        $state = Get-AcfAppState -Node $node
        $build = [string](Get-VdfPathValue -Node $state -Path @('buildid'))
        $manifest = [string](Get-VdfPathValue -Node $state -Path @('InstalledDepots', $DepotId, 'manifest'))
        $size = ConvertTo-Int64Safe (Get-VdfPathValue -Node $state -Path @('InstalledDepots', $DepotId, 'size'))
        if ([string]::IsNullOrWhiteSpace($build) -and [string]::IsNullOrWhiteSpace($manifest)) { return $null }
        return [pscustomobject]@{ BuildId = $build; Manifest = $manifest; Size = $size }
    } catch {
        return $null
    }
}

# ---- 写入登记表与内置 ACF 模板 ----

function Merge-OnlineLatestIntoRegistry {
    param(
        [Parameter(Mandatory = $true)]$Latest,
        [string]$Path = (Get-VersionsFilePath)
    )
    $registry = Read-VersionRegistry -Path $Path
    $items = @($registry.versions)
    $build = [string]$Latest.BuildId
    $manifest = [string]$Latest.Manifest

    $matchIndex = -1
    for ($i = 0; $i -lt $items.Count; $i++) {
        if ([string]$items[$i].manifest -eq $manifest -or [string]$items[$i].buildid -eq $build) { $matchIndex = $i; break }
    }

    $existing = $null
    if ($matchIndex -ge 0) { $existing = $items[$matchIndex] }
    $originalId = ''
    if ($null -ne $existing) { $originalId = [string]$existing.id }

    $label = [string]$Latest.VersionLabel
    if (-not (Test-VersionScope $label)) { $label = '' }

    $newId = $label
    if ([string]::IsNullOrWhiteSpace($newId)) {
        if ($null -ne $existing -and $originalId -match '^\d+\.\d+') { $newId = $originalId }
        else { $newId = 'build.' + $build }
    }

    $releaseDate = (Get-Date -Format 'yyyy-MM-dd')
    if ($Latest.BuildUnixTime -gt 0) {
        try { $releaseDate = [DateTimeOffset]::FromUnixTimeSeconds([int64]$Latest.BuildUnixTime).ToLocalTime().ToString('yyyy-MM-dd') } catch { }
    } elseif ($existing -and $existing.release_date) {
        $releaseDate = [string]$existing.release_date
    }

    $source = 'online'
    if ($Latest.Source) { $source = [string]$Latest.Source }
    $fromCacheSource = ($source -eq 'cache')
    if ($fromCacheSource) { $source = 'online-cache' }

    $labelSource = [string]$Latest.LabelSource
    $labelNote = [string]$Latest.LabelNote
    $notes = '联网同步的最新公开版本'
    if ($labelSource) { $notes += '（版本号来源：' + $labelSource + '）' }
    elseif ([string]::IsNullOrWhiteSpace($label)) { $notes += '（版本号未识别，按 Build 登记）' }
    if ($labelNote) { $notes += '；' + $labelNote }

    # verified：已有条目或已确认版本号的条目视为可信；新出现的纯 Build 占位条目先标 false。
    $verified = ($null -ne $existing) -or (-not [string]::IsNullOrWhiteSpace($label))

    $changed = $false
    if ($null -ne $existing) {
        if ([string]$existing.id -ne $newId) { $existing.id = $newId; $changed = $true }
        if ([string]$existing.manifest -ne $manifest) { $existing.manifest = $manifest; $changed = $true }
        if ([string]$existing.buildid -ne $build) { $existing.buildid = [int64]$build; $changed = $true }
        if ([string]$existing.release_date -ne $releaseDate) { $existing.release_date = $releaseDate; $changed = $true }
        # 断网用缓存时不要反复改写来源与备注，保持条目稳定（否则每次离线启动都会重写登记表）。
        if (-not $fromCacheSource) {
            if ([string]$existing.notes -ne $notes) { $existing.notes = $notes; $changed = $true }
            if ([string]$existing.source -ne $source) { $existing.source = $source; $changed = $true }
            if ([bool]$existing.verified -ne $verified) { $existing.verified = $verified; $changed = $true }
        }
        # 旧的 Build 占位名在确认真实版本号后升级为 x.yy.zz
        if (($originalId -match '^build\.') -and (-not [string]::IsNullOrWhiteSpace($label)) -and ([string]$existing.label -ne $newId)) {
            $existing.label = $newId
            $changed = $true
        }
    } else {
        $entry = [pscustomobject]@{
            id           = $newId
            label        = $(if ([string]::IsNullOrWhiteSpace($label)) { 'Build ' + $build } else { $label })
            release_date = $releaseDate
            buildid      = [int64]$build
            manifest     = $manifest
            exe_sha256   = ''
            notes        = $notes
            source       = $source
            verified     = $verified
        }
        $items = @($items) + $entry
        $changed = $true
    }

    # 旧条目里的“当前最新”标记已经过期，避免同一个登记表出现两个“最新”。
    for ($i = 0; $i -lt $items.Count; $i++) {
        if ($i -eq $matchIndex) { continue }
        $note = [string]$items[$i].notes
        if ($note -and $note -match '当前最新') {
            $items[$i].notes = ($note -replace '当前最新', '历史版本')
            $changed = $true
        }
    }

    if ($changed) {
        $registry.versions = $items
        Save-VersionRegistry -Registry $registry -Path $Path
    }

    return [pscustomobject]@{
        Changed  = $changed
        EntryId  = $newId
        Entry    = $(if ($matchIndex -ge 0) { $items[$matchIndex] } else { $items[$items.Count - 1] })
        Promoted = ($matchIndex -ge 0 -and ($originalId -match '^build\.') -and ($newId -notmatch '^build\.'))
    }
}

function Update-BundledAcfTemplate {
    param([Parameter(Mandatory = $true)]$Latest, [string]$TemplatePath = '')
    if ([string]::IsNullOrWhiteSpace($TemplatePath)) { $TemplatePath = Get-BundledAcfTemplate }
    $path = $TemplatePath
    if (-not $path) { throw '内置 ACF 模板缺失（templates\appmanifest_3321460.acf）' }

    $depotId = Get-OnlineDefaultDepotId
    $node = Read-VdfFile -Path $path
    $state = Get-AcfAppState -Node $node
    if ($null -eq $state) { throw '内置 ACF 模板结构异常' }

    $build = [string]$Latest.BuildId
    $manifest = [string]$Latest.Manifest
    $size = ConvertTo-Int64Safe $Latest.Size
    $changed = $false

    if (([string](Get-VdfPathValue -Node $state -Path @('buildid'))) -ne $build) {
        Set-VdfPathValue -Node $state -Path @('buildid') -Value $build
        $changed = $true
    }
    if (([string](Get-VdfPathValue -Node $state -Path @('TargetBuildID'))) -ne $build) {
        Set-VdfPathValue -Node $state -Path @('TargetBuildID') -Value $build
        $changed = $true
    }
    if (([string](Get-VdfPathValue -Node $state -Path @('InstalledDepots', $depotId, 'manifest'))) -ne $manifest) {
        Set-VdfPathValue -Node $state -Path @('InstalledDepots', $depotId, 'manifest') -Value $manifest
        $changed = $true
    }
    if ($size -gt 0 -and ([string](Get-VdfPathValue -Node $state -Path @('InstalledDepots', $depotId, 'size'))) -ne ([string]$size)) {
        Set-VdfPathValue -Node $state -Path @('InstalledDepots', $depotId, 'size') -Value ([string]$size)
        $changed = $true
    }

    if (-not $changed) { return $false }

    # 模板约定：本机相关的计数与时间戳一律归零，只保留 Steam 原生字段与最新版本信息。
    foreach ($field in @('LastUpdated', 'LastPlayed', 'SizeOnDisk', 'StagingSize', 'BytesToDownload', 'BytesDownloaded', 'BytesToStage', 'BytesStaged')) {
        if ($null -ne (Get-VdfPathValue -Node $state -Path @($field))) { Set-VdfPathValue -Node $state -Path @($field) -Value '0' }
    }

    Set-FileReadOnly -Path $path -ReadOnly $false
    Write-VdfFile -Path $path -Node $node
    return $true
}

# ---- 总入口 ----

function Update-LatestVersionOnline {
    param(
        $Environment,
        [switch]$Quiet,
        [switch]$Force,
        [switch]$Interactive,
        [int]$TimeoutSec = 0
    )

    $settings = Get-OnlineSettings
    $timeout = 12
    if ($TimeoutSec -gt 0) { $timeout = $TimeoutSec } elseif ($settings.TimeoutSec) { $timeout = [int]$settings.TimeoutSec }

    $latest = $null
    $fromCache = $false
    $errors = New-Object System.Collections.Generic.List[string]

    # 1) SteamCMD 公共接口
    try {
        $latest = Get-OnlineLatestFromSteamCmdNet -TimeoutSec $timeout -Proxy $settings.Proxy
        if (-not $Quiet) { Write-StepOk ('联网获取成功：Build ' + $latest.BuildId + '，主 Depot manifest ' + $latest.Manifest) }
    } catch {
        $errors.Add('SteamCMD 接口：' + $_.Exception.Message)
    }

    # 2) Steam 控制台（仅交互模式；启动自动检查不打扰用户）
    if ($null -eq $latest -and $Interactive) {
        try {
            $steamPath = ''
            if ($Environment -and $Environment.SteamPath) { $steamPath = [string]$Environment.SteamPath }
            $latest = Get-OnlineLatestFromSteamConsole -SteamPath $steamPath -WaitSeconds 90
            if (-not $Quiet) { Write-StepOk ('控制台读取成功：Build ' + $latest.BuildId + '，主 Depot manifest ' + $latest.Manifest) }
        } catch {
            $errors.Add('Steam 控制台：' + $_.Exception.Message)
        }
    }

    # 3) 缓存
    if ($null -eq $latest) {
        $cache = Read-LatestVersionCache
        if ($cache) {
            $latest = [pscustomobject]@{
                BuildId       = [string]$cache.BuildId
                Manifest      = [string]$cache.Manifest
                Size          = [int64]$cache.Size
                BuildUnixTime = [int64]$cache.BuildUnixTime
                Name          = [string]$cache.Name
                Source        = 'cache'
                VersionLabel  = [string]$cache.VersionLabel
                LabelSource   = [string]$cache.LabelSource
            }
            $fromCache = $true
            $stamp = '未知时间'
            if ($cache.FetchedUtc) {
                try { $stamp = ([DateTime]::Parse($cache.FetchedUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime().ToString('MM-dd HH:mm') } catch { }
            }
            Write-StepWarn ('联网获取失败，使用 ' + $stamp + ' 的缓存（Build ' + $latest.BuildId + '）')
            Write-OnlineErrorLines -Errors $errors
        }
    }

    if ($null -eq $latest) {
        Write-StepWarn '联网获取最新版本失败。'
        Write-OnlineErrorLines -Errors $errors
        if ($Interactive) {
            Write-StepInfo '可检查网络，或在 state\online-settings.json 里填写代理（例如 "Proxy": "http://127.0.0.1:7890"）后重新执行本项。'
            Write-StepInfo ('也可以直接打开 ' + (Get-OnlineSteamCmdApiUrl) + ' 看是否能正常返回 JSON。')
        }
        return $null
    }

    # 版本号：登记表描述的是公开版本，因此优先采用 Steam 官方公告（公共口径），
    # 其次本机 meta\0.paver，最后沿用缓存里已知的版本号。
    $label = ''
    $labelSource = ''
    $labelNote = ''
    $cacheLabel = [string]$latest.VersionLabel
    $cacheLabelSource = [string]$latest.LabelSource

    if ((-not $fromCache) -and $latest.BuildUnixTime -gt 0) {
        $newsLabel = Get-NewsVersionLabel -BuildUnixTime ([int64]$latest.BuildUnixTime) -TimeoutSec ([Math]::Min($timeout, 10)) -Proxy $settings.Proxy
        if ($newsLabel) { $label = $newsLabel; $labelSource = 'Steam 官方公告 Patch Notes' }
    }

    $paverLabel = ''
    $installedBuild = ''
    if ($Environment) { $installedBuild = [string]$Environment.BuildId }
    if ($installedBuild -and $installedBuild -eq [string]$latest.BuildId -and $Environment.GameDir) {
        $paverLabel = Get-InstalledGameVersionLabel -GameDir $Environment.GameDir
    }
    if ([string]::IsNullOrWhiteSpace($label) -and -not [string]::IsNullOrWhiteSpace($paverLabel)) {
        $label = $paverLabel
        $labelSource = '本机 meta\0.paver'
    }
    if (-not [string]::IsNullOrWhiteSpace($label) -and -not [string]::IsNullOrWhiteSpace($paverLabel) -and $label -ne $paverLabel) {
        # 同一 Build 下本机 paver 与官方公告给出不同版本号时，保留公告口径并记录差异。
        $labelNote = '本机 paver 为 ' + $paverLabel + '，与官方公告 ' + $label + ' 不一致'
    }

    # 联网成功但拿不到版本号时，沿用缓存里已知的版本号，避免退回 build.<buildid>
    if ([string]::IsNullOrWhiteSpace($label) -and -not [string]::IsNullOrWhiteSpace($cacheLabel)) {
        $label = $cacheLabel
        $labelSource = $cacheLabelSource
    }
    $latest | Add-Member -NotePropertyName VersionLabel -NotePropertyValue $label -Force
    $latest | Add-Member -NotePropertyName LabelSource -NotePropertyValue $labelSource -Force
    $latest | Add-Member -NotePropertyName LabelNote -NotePropertyValue $labelNote -Force

    # 本机 ACF 如果比联网公开版本还新（例如测试分支），以本机为准，避免把登记表写旧。
    $acfInfo = $null
    if ($Environment -and $Environment.AcfPath) { $acfInfo = Get-AcfDepotInfo -AcfPath $Environment.AcfPath }
    $target = $latest
    if ($acfInfo -and $acfInfo.BuildId -and $acfInfo.Manifest) {
        if ((ConvertTo-Int64Safe $acfInfo.BuildId) -gt (ConvertTo-Int64Safe $latest.BuildId)) {
            $target = [pscustomobject]@{
                BuildId       = [string]$acfInfo.BuildId
                Manifest      = [string]$acfInfo.Manifest
                Size          = [int64]$acfInfo.Size
                BuildUnixTime = [int64]0
                Name          = ''
                Source        = 'local-acf'
                VersionLabel  = ''
                LabelSource   = ''
            }
            if (-not $Quiet) { Write-StepWarn ('本机 ACF Build ' + $target.BuildId + ' 高于联网公开版本，按本机版本登记。') }
        }
    }

    # 只在真正拿到联网结果时刷新缓存，避免离线启动反复续命旧缓存。
    if (-not $fromCache) {
        try { Save-LatestVersionCache -Latest $target } catch { $errors.Add('缓存写入失败：' + $_.Exception.Message) }
    }

    $merge = $null
    $templateChanged = $false
    try { $merge = Merge-OnlineLatestIntoRegistry -Latest $target } catch { $errors.Add('登记表更新失败：' + $_.Exception.Message) }
    try { $templateChanged = Update-BundledAcfTemplate -Latest $target } catch { $errors.Add('内置 ACF 模板更新失败：' + $_.Exception.Message) }

    if (-not $Quiet) {
        $labelText = ''
        if ($target.VersionLabel) { $labelText = $target.VersionLabel + '  ' }
        $sourceText = [string]$target.Source
        if ($fromCache) { $sourceText = '缓存' }
        elseif ($sourceText -eq 'steamcmd.net') { $sourceText = '联网 SteamCMD 接口' }
        elseif ($sourceText -eq 'steam-console') { $sourceText = 'Steam 控制台' }
        elseif ($sourceText -eq 'local-acf') { $sourceText = '本机 ACF' }
        $sizeText = ''
        if ($target.Size -gt 0) { $sizeText = '  体积 ' + (Format-Bytes -Bytes $target.Size) }
        Write-StepInfo ('最新公开版本：' + $labelText + 'Build ' + $target.BuildId + '  manifest ' + $target.Manifest + $sizeText + '  (' + $sourceText + ')')
        if ($merge -and $merge.Changed) { Write-StepOk ('版本登记表已更新：' + $merge.EntryId + ' / Build ' + $target.BuildId + $(if ($merge.Promoted) { '（已从 Build 占位名升级为正式版本号）' } else { '' })) }
        elseif ($merge) { Write-StepInfo ('版本登记表已是最新：' + $merge.EntryId) }
        if ($templateChanged) { Write-StepOk '内置 ACF 模板已同步为最新 Build 与 manifest（菜单 9 将恢复正确的版本）' }
    }

    return [pscustomobject]@{
        Latest          = $target
        FromCache       = $fromCache
        RegistryEntryId = $(if ($merge) { $merge.EntryId } else { '' })
        RegistryChanged = $(if ($merge) { $merge.Changed } else { $false })
        TemplateChanged = $templateChanged
        Errors          = $errors
    }
}
