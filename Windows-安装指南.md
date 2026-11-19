# Windows 出包 + 安装 操作单

Windows 不能编译 iOS App（Xcode 只有 macOS 版）。所以分两段：**云端编译出 ipa** → **Windows 上签名装进手机**。全程不用买 Mac、不用开发者账号。

---

## 第一段：云端编译出 ipa（约 5 分钟，只做一次）

1. 打开 github.com，注册/登录账号。
2. 右上角 `+` → `New repository`，名字随便填（比如 `local-music`），选 **Private**，点 `Create repository`。
3. 进入新仓库，点 `uploading an existing file`（或 `Add file → Upload files`）。
   把解压出来的 `LocalMusicPlayer-iOS` 文件夹里的这几样拖进去：
   - `LocalMusicPlayer/`（整个文件夹）
   - `LocalMusicPlayer.xcodeproj/`（整个文件夹）
   - `README.md`
   拖完点下方 `Commit changes`。
4. 还要单独建 workflow 文件（`.github` 是隐藏目录，拖拽会漏）：
   - 仓库页 `Add file → Create new file`
   - 文件名输入框里填 `.github/workflows/build-ipa.yml`（输入 `/` 会自动建目录）
   - 把工程里 `.github/workflows/build-ipa.yml` 的内容整段粘贴进去
   - `Commit changes`
5. 点仓库顶部 `Actions` → 左侧选 `Build IPA` → 右侧 `Run workflow` → 绿色按钮确认。
6. 等 3~5 分钟，列表里出现绿色对勾。点进去，页面拉到最下面 `Artifacts` → 下载 `LocalMusicPlayer-ipa.zip`。
7. 解压，里面就是 `LocalMusicPlayer.ipa`。

> 如果 Actions 页面提示"workflows 未启用"，去仓库 `Settings → Actions → General`，选 `Allow all actions`，保存后再跑一次。
> 如果编译报错红了，把红色日志里的 `error:` 那几行发我，我改代码。

---

## 第二段：Windows 上装进 iPhone（约 10 分钟）

### 准备
1. 装 **iTunes**：去 Apple 官网下载 Windows 版（不要用微软商店版，识别设备更稳）。
2. 装 **Sideloadly**：sideloadly.io 下载 Windows 版，一路下一步。
3. iPhone 用**数据线**连电脑，手机上点「信任此电脑」。

### 签名安装
1. 打开 Sideloadly，把 `LocalMusicPlayer.ipa` 拖进窗口（或点 IPA 图标选择文件）。
2. `Apple ID` 填你的 Apple ID 邮箱（免费账号就行，不用开发者账号）。
3. 点 `Start`，中途会弹窗让你输入 Apple ID 密码，双重认证的话会要求输入手机收到的验证码（正常）。
4. 进度条走完显示 `Done` 就装好了。

### 手机上必须做的两步
1. **打开开发者模式**（iOS 16 以后自签 App 必须开）：
   `设置 → 隐私与安全性 → 开发者模式` → 打开 → 按提示重启手机。
   （如果找不到这一项，说明 App 还没成功装上，回到上一步。）
2. **信任证书**：
   `设置 → 通用 → VPN 与设备管理` → 开发者 App 下面点你的 Apple ID → `信任`。

然后回桌面打开「本地音乐」就能用了。

---

## 越狱机的额外选择（可选，能免掉 7 天重签）

如果 Sileo 源里有 **AppSync Unified** 且兼容 iOS 17.3.1，装上它之后用 Filza 直接点 ipa 安装，不需要签名、不会 7 天过期。
不确定兼容性的话，先用 Sideloadly 这条路，稳。

---

## 常见问题

**Q：提示 "Unable to install ... maximum number of apps"**
免费 Apple ID 同时只能装 3 个自签 App，删掉手机上一个旧的再装。

**Q：7 天后 App 打不开了**
免费签名有效期 7 天。打开 Sideloadly 重新 Start 一次即可，歌不会丢（歌存在 App 沙盒里，重装覆盖安装不清数据）。

**Q：装完打开闪退**
多半是没开开发者模式，或证书没信任。按上面两步检查。

**Q：想让 App 名字/图标不一样**
改源码里的 `Info.plist`（`CFBundleDisplayName`）后重新走一遍第一段，会自动出新包。

---

## 装好之后怎么把歌放进去

- App 内：右上角 `⋯` → `导入音乐文件` → 从「文件」App 多选
- 电脑端：Finder 没有 Windows 版，用 **iTunes → 设备 → 文件共享 → 本地音乐**，把 mp3 直接拖进去（工程已开启 `UIFileSharingEnabled`）
- 拖完在 App 里重开一次，列表会自动刷新
