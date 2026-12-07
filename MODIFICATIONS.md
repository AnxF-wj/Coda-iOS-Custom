# 本仓库的改动

基于 [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda) v0.1.4 的源码构建，保留 AGPL-3.0 许可证与全部第三方声明。
仅修改了使用者可见的几处功能，未改动播放内核与平台接口。

## 1. 音源链接修复、最优音源与播放页切换（0.1.7）

- **链接识别更宽容**：粘贴时自动补 `https://`、去掉引号/中文标点/换行、转义中文文件名，GitHub 网页地址（`/blob/`、`/raw/`、gist）自动改写成 raw 直链；返回 HTML 时提示「链接打开的是网页而不是脚本」，404 提示链接失效。修复了「在线更新提示无效的 URL」。
- **推荐音源**：按「能否服务当前平台 + 最高音质档位 + 检测到的延迟」打分（`SourceRanking`）。设置里点「检测延迟」后，列表会给最优音源打「推荐」标签，并在分组底部写出推荐结果与理由。播放时自定义音源也按这个顺序尝试，而不是固定按列表顺序。
- **播放页切换音源**：播放页进度条下方新增音源标签（显示当前脚本名/平台名），点开可切「自动（推荐）」或任一已启用脚本，行内显示延迟与最高音质。切换是在原曲上换流，进度、队列、播放状态不变；失败自动恢复原音源。
- **音质变化提示**：切换后按音质档位比较，升级提示「音质升级：320k → 无损」，降级提示「音质降级：无损 → 320k」，同级只提示已切换到哪个音源。
- 实现：`CustomSourceLink.swift`、`SourceRanking.swift`、`NowPlayingSourceControl.swift`（新）；`CustomSourceStore.swift`、`CustomUnblockSource.swift`、`AudioSource.swift`、`PlayerServiceIOS.swift`、`NowPlayingView.swift`、`CustomSourcesSection.swift`。

## 2. 推荐页左上角的音乐环境切换

- 推荐页导航栏左上角有一个收起状态的胶囊：只显示当前平台简称和一个下箭头，点开才展开平台列表（网易云 / QQ 音乐 / 酷狗 / 汽水 / 波点）。
- 选择后立即切换整个音乐环境（账号、首页内容、资料库、播放解析一起切换），并弹出一条「已切换到某某音乐」的提示。
- 切换中显示转圈且不可重复点击；失败时用提示条说明原因（例如该平台未登录）。
- 只在手机/紧凑宽度下出现，iPad 分栏布局仍用侧边栏切换，避免顶部出现两个入口。
- 实现：`Sources/Coda/Features/Shared/ProviderSwitchMenu.swift`、`Sources/Coda/Features/Home/HomeView.swift`。

## 3. 排行榜可在四个平台间切换

- 打开「排行榜」页（首页 → 排行榜）后，顶部新增 `网易云 / QQ 音乐 / 酷狗 / 汽水` 四个平台标签。
- 点选另一个平台会切换到该平台（与侧边栏切换账号是同一套流程），榜单、歌曲播放与资料库都会跟随，避免出现「用 A 平台账号播放 B 平台榜单」的解析失败。
- 切换过程中标签不可重复点击；加载失败时可以重试，未登录该平台时直接给出登录入口。
- 实现：`Sources/Coda/Features/Explore/ToplistPlatformBar.swift`、`Sources/Coda/Features/Explore/ExploreView.swift`（`ToplistsView`）。

## 4. 在线音源可从原链接更新

- 从链接导入的音源会保存下载地址与更新时间，行内显示「在线音源 · 更新于…」。
- 每一行尾部有更新按钮：重新下载该链接指向的脚本，检测到内容变化时原位替换（同名、改名都不会重复），并重新加载脚本。
- 「自定义音源」分组新增「在线更新音源」，可一次检查全部链接导入的音源；单个失败不会中断其余更新，结束后汇总结果。
- 下载会绕过本地缓存（`reloadIgnoringLocalCacheData`），确保拿到发布链接上的最新版本；更新前后版本号不同时提示「已更新到 vX」。
- 实现：`Sources/Coda/Core/Player/Unblock/CustomSource/CustomSourceStore.swift`（`update` / `updateAll` / 按链接匹配的 `upsert`）、`Sources/Coda/Features/Pages/CustomSourcesSection.swift`。

## 构建

`.github/workflows/build-ipa.yml` 在 macOS runner 上用未签名 Release 配置打包 IPA：

```sh
xcodebuild -workspace ios/CodaIOS.xcworkspace -scheme CodaIOS \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

产物是未签名 IPA，需要用 Sideloadly、AltStore 或 TrollStore 自签后安装。
