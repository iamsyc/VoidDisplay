<div align="center">
  <img src="./docs/imgs/AppIcon.png" width="150" height="150"/>
  <h1>虚幕（VoidDisplay）</h1>
  <p>屏幕各有不同，画面恰到好处。</p>
  <a href="./README.md">English</a>
</div>

虚幕能让外接屏上的文字更清晰。远程使用 Mac 时，你可以为手边的每块屏幕创建一块对应的虚拟屏，分别调整分辨率和缩放比例。

## ✨ 功能特色

### 🖥️ 虚拟显示器

为无头 Mac 建立一块或多块独立的 HiDPI 虚拟屏。输入观看屏幕的尺寸、像素和刷新率，采用推荐工作区或自定义模式。两块规格相同的屏幕也能分别配置。远程桌面客户端决定如何把这些画面映射到观看端。

直连支持增强的普通外接屏时，选择该屏即可试用 HiDPI 增强。虚幕为这次连接创建配套虚拟屏，通过镜像和超采样改善文字显示，面板物理像素保持不变。已知长宽比但系统无法测得尺寸时，可为当前连接补填屏幕对角线。

列表顺序、当前启停、登录恢复和主屏选择各自独立。使用 **设为主显示器** 指定主屏。有风险的模式变更提供 15 秒试用，超时自动尝试还原。在无头 Mac 上停用或删除最后一块独立屏前，请确保还有其他连接方式。

### 👀 预览

在浮动窗口中查看独立虚拟屏，无需切换 macOS 空间。可选择适应窗口或 1:1 显示，也可以显示或隐藏光标。

![虚拟显示器预览窗口](./docs/imgs/display-preview.png)

### 📡 局域网屏幕共享

主窗口可以共享内建屏、外接屏或独立虚拟屏。菜单栏提供独立虚拟屏的快捷操作。在同一可信局域网内，用接收设备的浏览器打开虚幕生成的完整链接。播放使用 WebRTC 和 H.265 视频，通过 WebSocket 传输信令。

浏览器显示播放状态，支持适应、1:1、全屏、按需展开画面详情，以及可恢复连接故障的手动重试。主机计数表示信令连接，同一设备的多个标签页分别计数。请在接收设备上确认实际播放。

## 💻 系统要求

- macOS 15.6 或更高版本
- Intel 或 Apple Silicon Mac

## 📥 安装

### 下载与首次打开

1. 在 [Releases](https://github.com/iamsyc/VoidDisplay/releases) 下载与 Mac 匹配的磁盘映像。Apple 芯片选 `arm64.dmg`，Intel 选 `intel64.dmg`。
2. 打开磁盘映像，将虚幕拖到“应用程序”，再从那里启动。

发布版使用临时签名，未经 Apple 公证。如果 macOS 无法验证开发者，只有在确认下载来源可靠、文件未被篡改后，才考虑前往 **系统设置 → 隐私与安全性**，选择 **仍要打开**。如果系统报告应用已损坏或可能危害电脑，请停止安装并重新核对下载文件。详见 [Apple 的打开安全提示说明](https://support.apple.com/zh-cn/102445)。

### 从源码构建

1. 克隆本仓库，在仓库根目录按下方[构建与测试](#构建与测试)说明准备本地工具。
2. 用 Xcode 27.2 打开 `VoidDisplay.xcworkspace`。
3. 构建并运行（⌘R）。

## 🚀 快速上手

### 创建虚拟显示器

1. 打开虚幕，点击 **+**。
2. 选择预设或输入目标面板像素、对角线和刷新率，核对工作区和渲染像素。
3. 选择 **仅创建配置** 或 **创建并立即启用**。可另行设置 **登录后自动恢复**。
4. 启用后，在 **系统设置 → 显示器** 中核对排列，将窗口移到目标屏检查显示效果。

### 预览虚拟显示器

选择目标屏，点击 **悬浮预览**。预览已停用的虚拟屏时，应用会先尝试启用它。关闭浮动窗口即可结束预览。

### 局域网共享屏幕

1. 如需修改性能模式或端口，先打开设置。
2. 选择目标屏，点击 **Web 共享**。如果独立虚拟屏已停用，虚幕会先尝试启用它。共享服务按需启动。
3. 复制这块屏幕的链接，或扫描对应的二维码。
4. 在同一局域网的接收设备上打开完整链接，确认画面在更新。

链接和二维码包含观看凭证。收起二维码会保留共享，停止共享会撤销链接，重新开始后请使用新链接。更换网络后，点击 **刷新局域网地址**。

任何获得完整链接的人都能在可达的网络内观看。页面和信令使用明文 HTTP 和 WebSocket，请只在可信局域网内使用，避免通过端口转发或隧道暴露到公网。详见[局域网共享安全契约](./docs/security/lan-web-view.md)。

## ❓ 常见问题

**为什么预览或共享需要权限？**

> 创建显示器和启用增强无需录屏权限。预览或共享时，请在 **系统设置 → 隐私与安全性** 中允许虚幕录制屏幕，回到目标屏重试。如 macOS 提示需要重启应用，请按系统提示操作。

**从其他设备打不开共享页面？**

> 请确保你的 Mac 和观看设备在同一个局域网（Wi-Fi 或有线网络）。应用中显示的 URL 必须从其他设备可以访问。

**页面能打开但不播放？**

> 检查接收设备和浏览器能否通过 WebRTC 播放 H.265。普通画面需要 Main Level 6，HDR 画面需要 Main 10 Level 6。如果提示不支持 HDR，可请共享者改用 SDR。若提示连接中断，可在页面重试。

**启动时虚拟显示器恢复失败？**

> 请检查对应屏幕状态和诊断。无法读取或版本不受支持时，原文件会保持不变。如需重置配置，请先备份下列文件。
> `~/Library/Application Support/com.developerchen.voiddisplay/virtual-displays.json`

## 🛠️ 开发

开发虚拟屏功能前，可运行 `swift run DisplayHostAcceptance --list-capabilities` 查询[项目内部的虚拟显示能力](./docs/testing/virtual-display-capabilities.md)、Swift 调用入口及接入状态。此命令不会创建显示器。

### 构建与测试

构建使用 Xcode 27.2 和 Swift 6.4。运行应用的最低系统版本为 macOS 15.6，开发机需要能运行指定版本的 Xcode。

```bash
# 安装并检查本地工具
scripts/dev/bootstrap.sh
scripts/dev/doctor.sh

# 日常开发按需选择相关 Swift 测试或 UI 旅程
scripts/ci/unit.sh --filter 'DisplayRuntimeQueueTests'
scripts/dev/validate.sh --ui-selector 'VoidDisplayUITests/HomeSmokeTests/testHomeCoreJourney'

# 仅在单独排查权限时构建签名副本，候选入口会自行构建
scripts/dev/build_signed_runtime.sh

# 发版前可先查看应测范围，完整候选只运行一次
scripts/dev/accept_candidate.sh --plan-only
scripts/dev/accept_candidate.sh --destination "platform=macOS,arch=$(uname -m)"
```

候选入口只启动 `.ai-tmp/signed-runtime/current/signed-runtime-summary.json` 的 `app_path` 指定的开发签名副本。支持 Xcode Personal Team，采用独立的 `.acceptance` 身份、数据目录和测试端口。日常应用可保持运行。先准备辅助功能、测试副本录屏和 Safari 自动化权限。若 Safari 未声明 H.265 Main Level 6，实际播放需要本机已安装的 Google Chrome，结果会标明接收端。全程不安装应用，不上传本机验收数据。详见[测试策略](docs/testing/testing-strategy.md)。

[项目文档索引](./docs/README.md)汇总了当前架构、测试策略、CI 与发布流程，以及 LAN 安全契约。

## 📄 许可证

[Apache License 2.0](./LICENSE)

## 🤝 项目来源

本仓库基于 Phineas Guo 的原始项目长期维护而来：
[guoPhineas/FreelyDisplay](https://github.com/guoPhineas/FreelyDisplay)。

当前版本维护仓库为
[iamsyc/VoidDisplay](https://github.com/iamsyc/VoidDisplay)，功能演进、架构调整、测试体系和持续重构均在此持续进行，同时通过 Git 历史保留上游贡献记录。

## 🙏 致谢

本项目使用了私有的 `CGVirtualDisplay` 框架，详见 [LICENSE_CGVirtualDisplay](./LICENSE_CGVirtualDisplay)。
