# 本地音乐 · iOS 原生播放器（SwiftUI）

一个轻量的 iPhone 本地音乐播放器，纯原生 SwiftUI + AVFoundation 实现，不联网、无广告、不读取曲库版权内容，只播你自己导进手机的音频文件。

## 功能

- **导入本地音频**：App 内直接调起「文件」选择器，从 iCloud 云盘、本机、其他 App 的「文件」位置导入
- **支持的格式**：MP3、M4A / AAC、WAV、AIFF、CAF、FLAC、M4B
- **播放控制**：播放 / 暂停、上一首 / 下一首、进度拖动、播放时长显示
- **播放模式**：列表循环 / 单曲循环 / 不循环，随机播放
- **音乐库**：自动扫描，搜索歌名与歌手，左滑删除，收藏（心形）筛选
- **后台播放**：锁屏后继续播放，锁屏界面与控制中心显示歌名、歌手、封面占位，可控制播放、切歌、拖进度
- **文件名智能识别**：`歌手 - 歌名.mp3` 会被自动拆成歌手和歌名
- **深色沉浸界面**：原生 SwiftUI，列表 + 底部迷你播放条 + 全屏播放页

## 怎么运行（需要一台 Mac）

1. 安装 Xcode 15 或更新版本（App Store 搜索 Xcode，免费）。
2. 双击 `LocalMusicPlayer.xcodeproj` 打开工程。
3. 选中左侧工程 → Target `LocalMusicPlayer` → `Signing & Capabilities`：
   - 勾选 `Automatically manage signing`
   - `Team` 选择你自己的 Apple ID（Xcode → Settings → Accounts 里先登录，免费账号即可）
   - 如果提示 Bundle Identifier 重名，把 `com.localmusicplayer.app` 改成 `com.你的名字.localmusicplayer`
4. 用数据线连接 iPhone，顶部设备选择你的手机，点 ▶️ 运行。
5. 首次运行手机上会提示「不受信任的开发者」，去 `设置 → 通用 → VPN 与设备管理` 里信任你的开发者证书。
   > 免费 Apple ID 签名的 App 有效期 7 天，到期重新运行一次即可（歌不会丢）。

只装模拟器也可以，但模拟器没法导入大量本地音乐，体验建议用真机。

## 没有 Mac 怎么编译？（越狱 iPhone 也能装）

先说结论：**越狱解决不了"编译"**。Swift 代码必须有 macOS + Xcode 工具链才能变成 App，手机上装 Theos/NewTerm 也编不了 SwiftUI 工程。所以流程是「云端编译出 ipa → 越狱机上免签名安装」。

### 方案 A：GitHub Actions 云端编译（免费，手机浏览器就能跑）

工程里已经放好了 `.github/workflows/build-ipa.yml`，推上去就自动出包，不用写任何命令。

1. 注册 GitHub，新建一个仓库（Private 也可以）。
2. 把这个文件夹里的内容传上去。注意 `.github` 是隐藏目录，网页拖拽可能漏掉，稳妥做法是：
   - 在仓库页面点 `Add file → Create new file`
   - 文件名填 `.github/workflows/build-ipa.yml`
   - 把本工程里同名文件的内容整段粘进去，提交
   - 其他文件（`LocalMusicPlayer/`、`LocalMusicPlayer.xcodeproj/`、`README.md`）用 `Add file → Upload files` 拖上去
3. 打开仓库的 `Actions` 标签 → 左侧 `Build IPA` → 右侧 `Run workflow` → 等 3~5 分钟变绿。
4. 点进这次运行，页面最下方 `Artifacts` 下载 `LocalMusicPlayer-ipa.zip`，解压就是 `LocalMusicPlayer.ipa`。
   （未登录也能看，但下载需要登录 GitHub 账号。）

这个包是**未签名**的，直接点安装会被 iOS 拒绝（提示"无法验证"），必须走下面任一方式装。

### 方案 B：装到越狱手机

1. **AppSync Unified**（Sileo / Cydia 源）——装上以后不再校验签名，把 ipa 用 Filza 点开就能安装。你的 iOS 17.3.1 能不能用取决于源里那一版是否已适配，装之前先在 Sileo 看它的兼容说明。
2. **设备端自签工具**（ESign / 轻松签 / Feather）——把 ipa 导入 App，用你的 Apple ID 或证书自签后安装，免费账号 7 天到期，重签一下继续用。
3. **Filza + ldid**（进阶玩法）——把解压出来的 `.app` 拷进 `/var/jb/Applications/`，用 `ldid -S` 做 ad-hoc 签名，再 `uicache` 刷新桌面。适合 rootless 越狱环境，操作不当容易白图标。

### 方案 C：有 Windows 电脑的话

[Sideloadly](https://sideloadly.io/) 免费，Windows 上装 iTunes 后，把 ipa 拖进去、填 Apple ID 就能自签安装，不需要越狱，7 天有效。这条最省心但也最"正规"。

### 越狱 / Filza 能把 App 改到什么程度

- **能改**：App 显示名（`Info.plist` 里的 `CFBundleDisplayName`）、图标（替换 `.app` 里的 `AppIcon60x60@2x.png`）、启动图、内置资源、默认配置。
- **不能改**：界面结构、播放逻辑、新增功能——这些已经在编译后的二进制里，改不了，只能改 Swift 源码重新编译。
- 想边改边编译又不想碰电脑：手机上用 Koder / Textastic 改代码，用 Working Copy（Git 客户端）推送到 GitHub，Actions 会自动出新的 ipa，再装一次就行。整套流程可以只在手机上完成。


## 怎么把歌放进去（三种方式，任选）

**方式一：App 内导入（最方便）**
打开 App → 右上角 `⋯` → 「导入音乐文件」→ 从「文件」App 里选歌（可多选）。文件会复制进 App 自己的存储里，之后即使原文件删了也能播。

**方式二：电脑拖入（适合一次导入几百首）**
- 手机连电脑，打开 Finder（macOS 11+）或 iTunes（Windows）
- 找到设备 → 「文件共享」→ 选中「本地音乐」→ 把 mp3 文件夹直接拖进右侧
- 或者：iPhone 的「文件」App → 「我的 iPhone」→「本地音乐」文件夹里粘贴

**方式三：iCloud 云盘 / AirDrop**
先把歌放进 iCloud 云盘，再在 App 内导入。

## 代码结构

```
LocalMusicPlayer-iOS/
├── LocalMusicPlayer.xcodeproj/          # Xcode 工程
└── LocalMusicPlayer/
    ├── LocalMusicPlayerApp.swift         # App 入口，注入 MusicLibrary / AudioEngine
    ├── Track.swift                       # 单曲模型（标题、歌手、时长、大小）
    ├── MusicLibrary.swift                # 扫描 Documents 目录、导入、删除、收藏
    ├── AudioEngine.swift                 # AVAudioPlayer 播放引擎、计时器、锁屏控制、中断处理
    ├── LibraryView.swift                 # 音乐库列表、搜索、导入、底部迷你播放条
    ├── PlayerView.swift                  # 全屏播放页 + 配色定义
    └── Info.plist                        # 后台播放、文件共享配置
```

## 关键配置（改代码时注意）

- `Info.plist` 里的 `UIBackgroundModes = audio` 是后台播放和锁屏控制的前提，删掉它锁屏就会停播。
- `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` 让 App 出现在「文件」App 和 Finder 文件共享里。
- 播放全部在 `AudioEngine.swift`：换播放器内核（比如换成支持更多格式的 `AVAudioEngine`）只需改 `load(_:)`。

## 常见问题

**Q：工程打不开 / 版本不兼容？**
用 Xcode 新建一个 iOS App 工程（Interface 选 SwiftUI，Language 选 Swift，名字填 LocalMusicPlayer），然后把本目录 `LocalMusicPlayer/` 里的 6 个 `.swift` 文件拖进新工程（勾选 Copy items if needed），再用本目录的 `Info.plist` 替换，或者在 Target → Info 里加一项 `UIBackgroundModes`，值为 `audio`。

**Q：FLAC 放不出来？**
iOS 对 FLAC 支持因机型/系统而异，MP3、M4A、AAC、WAV 是最稳的。如果必须全格式支持，可以把播放内核换成第三方解码库（如 FFmpeg / VLCKit），但那会让包体积增加几十 MB。

**Q：文件导入后列表没更新？**
列表是每次导入/删除后自动刷新的；如果你是用 Finder 拖进去的，下拉刷新一下（重开 App 也会刷新）。

**Q：想发布到 App Store？**
需要 99 美元/年的开发者账号，把 Bundle ID 换掉、补一个 1024×1024 的 App 图标（Assets.xcassets → AppIcon），然后 Archive 上传。
