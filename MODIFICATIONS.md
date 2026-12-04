# 本仓库的改动

基于 [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda) v0.1.4 的源码构建，保留 AGPL-3.0 许可证与全部第三方声明。
仅修改了两处使用者可见的功能，未改动播放内核与平台接口。

## 1. 排行榜可在四个平台间切换

- 打开「排行榜」页（首页 → 排行榜）后，顶部新增 `网易云 / QQ 音乐 / 酷狗 / 汽水` 四个平台标签。
- 点选另一个平台会切换到该平台（与侧边栏切换账号是同一套流程），榜单、歌曲播放与资料库都会跟随，避免出现「用 A 平台账号播放 B 平台榜单」的解析失败。
- 切换过程中标签不可重复点击；加载失败时可以重试，未登录该平台时直接给出登录入口。
- 实现：`Sources/Coda/Features/Explore/ToplistPlatformBar.swift`、`Sources/Coda/Features/Explore/ExploreView.swift`（`ToplistsView`）。

## 2. 在线音源可从原链接更新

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
