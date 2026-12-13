# 版本数据文件

版本登记数据只存放在根目录的 `versions.json`，程序代码不内嵌版本号。

每个条目至少包含：

```json
{
  "id": "2.03.00",
  "label": "2.03.00",
  "release_date": "2026-09-18",
  "buildid": 25381195,
  "manifest": "1190168329432671189",
  "source": "local-acf",
  "verified": true
}
```

`source` 取值：`local-acf`（本机 ACF）、`steam-log`（content_log 自动发现）、`steamdb-snapshot`（历史快照）、`steamcmd.net`（联网接口）、`steam-console`（Steam 控制台 app_info_print）、`online-cache`（联网失败时的缓存）。

## 最新版本由程序自动同步（v1.0.12 起）

每次启动都会联网拉取一次最新公开版本，然后：

1. 读取 `branches.public.buildid` 与主 Depot（3321461）的 `manifests.public.gid`、`size`；
2. 与 `versions.json` 比对：已有同 Build/Manifest 的条目就地更新，没有则新增；
3. 若已存在 `build.<buildid>` 占位条目且拿到了官方版本号，把 `id` 与 `label` 升级为 `x.yy.zz`；
4. 同步 `templates\appmanifest_3321460.acf` 的 `buildid`、`TargetBuildID`、主 Depot 的 `manifest` 与 `size`；
5. 结果写入 `state\latest-version.json` 缓存，并把其它条目里过期的“当前最新”标记改成“历史版本”。

也就是说，维护“当前最新版本”已经不需要人工操作；下面的手动流程只用于补登**历史**版本或修正版本号。

## 手动登记历史版本

1. 读取本机 `appmanifest_3321460.acf` 的 `buildid` 与主 Depot `manifest`，并与 `content_log.txt` 中
   `AppID 3321460 finished update, 1 mounted depots (BuildID <buildid>) : 3321461 (<manifest>)` 行交叉核对，
   确认真实更新时间。
2. 用游戏目录的 `meta\0.paver` 确认官方版本号：前 6 字节是 3 个 little-endian uint16（主.次.修订），
   `02 00 03 00 01 00` 即 2.3.1，登记 id 写 `2.03.01`：

```powershell
$b = [IO.File]::ReadAllBytes('G:\SteamLibrary\steamapps\common\Crimson Desert\meta\0.paver')
"$($b[0]).$($b[2]).$($b[4])"
```

3. 采集 `bin64\CrimsonDesert.exe` 的 SHA-256 写入 `exe_sha256`。
4. 在 `versions.json` 的 `versions` 数组里加入条目（顺序不影响菜单：列表按 `buildid` 降序排列）。
5. 只是补历史版本时不需要动 `templates\appmanifest_3321460.acf`；内置模板始终跟随联网获取的最新版本。

发布新版本时也可以把新条目写成独立 JSON，用：

```powershell
. .\lib\Registry.ps1
Merge-VersionRegistryFile -UpdatePath .\new-versions.json
```

## 内置 ACF 模板约定

模板应直接复制本机最新的 `appmanifest_3321460.acf`，只把 `LauncherPath` 换成 `__STEAM_PATH__\\steam.exe`，
并把 `LastUpdated`/`LastPlayed`/`SizeOnDisk`/`LastOwner`/`Bytes*` 归零；其余字段、字段顺序和 Depot `size` 保持 Steam 原生值。

联网同步只会改写 `buildid`、`TargetBuildID`、主 Depot 的 `manifest` 与 `size`（并把本机相关的计数/时间戳归零），
不会新增或删除模板里的其它字段。

历史版本只记录在 `state\lock.json`。

`tool_version`：工具自身版本号。主菜单会从 `versions.json` 读取该字段；发布打包时使用同一版本号命名压缩包。