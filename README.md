# 红沙版本切换器

面向 Windows 的 Crimson Desert 历史版本下载、替换与锁定工具。

## 使用

1. 解压发布包。
2. 双击 `启动红色沙漠版本切换器v1.0.bat`。
3. 选择历史版本和下载盘符。
4. 在 Steam 控制台执行工具复制的 `download_depot` 命令。
5. 下载完成后选择安装并锁定。

如果 Steam 显示仍在更新或需要恢复最新版，可在菜单选择 `9) 解除 Steam 更新状态`。工具会先备份当前 ACF，再写入内置最新版本信息；完成后请完全退出并重新启动 Steam。

下载缓存默认保留；安装完成后可按提示选择是否删除。

## 最新版本（联网）

每次启动工具都会自动联网拉取一次最新公开版本，并同步两处数据：

- `versions.json`：登记当前最新的 Build 与主 Depot manifest。没有官方版本号时先记 `build.<buildid>`；识别出版本号（如 `2.07.01`）后自动把占位条目就地升级为正式编号，不会重复出现两条。
- `templates\appmanifest_3321460.acf`：同步 `buildid`、`TargetBuildID` 与主 Depot 的 `manifest`、`size`，让菜单 9 恢复的 ACF 始终等于真正的最新版本。

所以游戏更新后不必再手动维护版本表：重新打开工具即可。菜单 10 可以手动刷新，也能切换“启动时自动检查”和设置代理。

### 数据来源与顺序

1. SteamCMD 公共接口 `https://api.steamcmd.net/v1/info/3321460`：免登录，返回 Steam appinfo，读取 `branches.public.buildid` 与 Depot 3321461 的 `manifests.public.gid`、`size`。
2. Steam 客户端控制台 `app_info_print 3321460`：官方通道。联网失败时，菜单 10 会提示在 Steam 控制台执行该命令，工具从 `logs\console_log.txt` 抓取并解析（纯本机 Steam 数据，不经第三方）。
3. `state\latest-version.json` 缓存：断网兜底，界面上会标注“缓存”。

版本号来源：本机已安装 Build 与联网 Build 一致时读游戏目录 `meta\0.paver`；否则取 Steam 官方公告标题里的 `Patch Notes Version x.y.z`；两者都拿不到就按 `build.<buildid>` 登记，下载与锁定功能不受影响。

若本机 ACF 的 Build 比联网公开版本还新（例如测试分支），工具以本机为准，不会把登记表写旧。

### 设置

`state\online-settings.json`（菜单 10 里按 `T` 切换自动检查、按 `P` 设置代理）：

```json
{
  "AutoCheck": true,
  "TimeoutSec": 12,
  "Proxy": ""
}
```

- `AutoCheck`：启动时是否自动联网检查。
- `TimeoutSec`：单次请求超时（秒，5–60）。
- `Proxy`：需要代理时填写，例如 `http://127.0.0.1:7890`；留空为直连。

### 命令行

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\menu.ps1 -Action online
```

只做一次联网检查并输出最新 Build、manifest、登记表与模板的变化情况，随后退出（不进入交互菜单，适合自检或计划任务）。

## 关于本项目

本项目 fork 自 [liuhVIP/cd-steam-switcher](https://github.com/liuhVIP/cd-steam-switcher)，作者 **b站up改名_**。

在原作者的基础上借鉴并继续开发，主要改动包括：联网自动同步最新版本（SteamCMD 公共接口、Steam 控制台 `app_info_print`、本地缓存三级回退）、版本号来源校验、测试覆盖补充，以及冗余代码清理。

原项目的功能、思路与大部分代码均来自原作者，特此致谢。

开发者：b站up改名_、逸晨Sama

开源地址：https://github.com/YiChenSama521/cd-steam-switcher

详细版本数据格式见 `VERSION_DATA.md`。
