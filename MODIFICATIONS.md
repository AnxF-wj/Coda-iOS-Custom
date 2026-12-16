# 本仓库的改动

基于 [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda) v0.1.4 的源码构建，保留 AGPL-3.0 许可证与全部第三方声明。
仅修改了使用者可见的几处功能，未改动播放内核与平台接口。

## 0. 批量更新闪退修复（0.1.9）

- **原因**：批量更新时同时下载并立即重新加载多个音源脚本；每个脚本都会新建独立的 JavaScriptCore 虚拟机/上下文，混淆脚本初始化占用大量内存。批量导入后设置页又会一次性并发加载全部已启用脚本，叠加后内存峰值过高，App 被系统终止（表现为点更新后闪退）。
- **修复**：
  - 脚本求值增加全局并发闸门，同一时间最多加载 2 个脚本，其余排队等待；任何入口（批量导入、批量更新、检测延迟、播放）都受限。
  - 批量更新改为 2 路并发下载，且只下载保存、不再逐个立即执行脚本；需要播放或检测时再按需加载。
  - 设置页打开时只预热前 2 个未加载的已启用脚本，其余保持按需加载。
  - 脚本初始化与回调执行加 `autoreleasepool`，及时释放 JavaScriptCore 产生的临时对象。
  - 取消（切换/删除/重载音源）不再被误标为「加载失败」。

## 0. 批量导入、音源更新可靠性与切换体验（0.1.8）

- **在线更新更可靠**：下载脚本时 GitHub raw 直连失败（超时/5xx/网络错误）会自动尝试 jsDelivr 与多个 GitHub 代理镜像；返回 HTML / 404 / 空内容 / 非 LX 脚本时明确报错而不是把坏内容覆盖进列表。更新后保留原条目 ID 并重新加载脚本，校验失败不会破坏已存的音源。
- **链接归一化增强**：自动识别并拆掉 `ghproxy` 等镜像前缀，把 GitHub `/blob`、`/raw`、gist 统一转成 raw 直链，过滤零宽字符、全角符号与包裹引号；批量导入和更新都走同一套归一化逻辑。
- **延迟检测不再频繁失败**：音频探测超时从 4 秒放宽到 5–9 秒，Range 被拒或无响应时自动改用普通 GET 重试；探测拿不到确定结果时按“已返回地址但服务器较慢”计入延迟，而不是报“音频服务器没有返回数据 / 检测失败”。网易云等平台只有在明确 4xx 或非音频时才判定失败，并继续尝试下一个支持平台。
- **播放页切换音源即时生效**：移除了“正在缓冲，稍后再切换音源”的拦截，缓冲期间和刚切歌时都可以直接切换；新流加载失败仍会恢复原音源，并保留音质升级/降级提示。
- **批量导入与推荐清单**：设置 → 自定义音源新增「批量导入 / 推荐音源」：可一次粘贴多行链接（支持“名称 链接”和 Markdown 链接）、导出的 JSON、多个拼在一起的脚本；也可从推荐清单勾选后一次导入。推荐清单默认内置 17 个可在线更新的社区发布链接（长青、非常刀、野花、野草、幻音、Huibq、HYW、杰翔、聚合 API、全豆要、轻量、fish、溯音、星海、星澜、玉宁熙 Pro、HelloWorld），并可从仓库 `sources.json` 在线刷新（清单更新无需重新发版）。
- **批量在线更新**：`updateAll` 改为 4 路并发下载，全部完成后汇总成功/最新/失败明细；每个链接音源仍可从行尾单独更新。
- 实现：`CustomSourceLink.swift`、`SourceCatalog.swift`（新）、`CustomSourceStore.swift`、`CustomUnblockSource.swift`、`PlayerServiceIOS.swift`、`CustomSourcesSection.swift`、`BatchImportSheet.swift`（新）、`sources.json`（新）。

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
