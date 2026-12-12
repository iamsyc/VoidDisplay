# VoidDisplay 当前架构

## 产品边界

VoidDisplay 在 macOS 上创建和管理 HiDPI 虚拟显示器，并为受管理的虚拟显示器提供本机 Preview 与可信局域网内的 LAN Web View。当前产品不提供公网中继、远程输入、剪贴板控制、账号体系或浏览器控制接口。

用户主界面包含 `Displays` 和 `Diagnostics` 两个入口。`Displays` 以已保存的虚拟显示器配置为主列表，承载启用、编辑、Preview 和 LAN Web View 操作。物理显示器状态可以进入内部运行时目录，但不会形成独立的用户管理主线。

## 组件职责

| 组件 | 职责 |
| --- | --- |
| `Apps/VoidDisplay` | Xcode App 入口、应用图标、Info.plist 文案和本地化资源 |
| `VoidDisplayApp` | SwiftUI 界面、应用装配、控制器和运行时适配 |
| `VoidDisplayRuntime` | 显示目录、事务、consumer lease、需求聚合、快照和 intent 分发 |
| `VoidDisplayCapabilities` | 包内共享的[能力目录](../Sources/VoidDisplayCapabilities/VirtualDisplayCapability.swift)、显示参数、色彩与像素密度规则、SkyLight 配置值 |
| `VoidDisplayVirtualDisplay` | 虚拟显示器领域模型、配置持久化、编排、拓扑等待、回滚和编辑界面 |
| `VoidDisplayCGVirtualDisplay` | 异步启动并持有每块虚拟屏的辅助进程，管理就绪、取消和退出通知 |
| `Apps/VoidDisplayHost` / `VoidDisplayVirtualDisplayHost` | 每进程创建一块原生虚拟屏，选择并核实实际模式，随父进程管道关闭退出 |
| `CGVirtualDisplayPrivate` | 供宿主使用的 `CGVirtualDisplay` 私有 API 声明及签名检查 |
| `SkyLightPrivate` | [模型编码和读回](../Sources/SkyLightPrivate/SkyLightDisplayBridge.swift)、[分数倍率时序和虚拟屏生命周期](../Sources/SkyLightPrivate/SkyLightVirtualDisplay.swift)，由显式验收工具使用 |
| `SkyLightObjC` | [运行时检查与原生调用](../Sources/SkyLightObjC/SkyLightObjC.m)，仅供 `SkyLightPrivate` 调用 |
| `VoidDisplayCapture` | `SCStream` 生命周期、帧分发、Preview 渲染和采集性能状态 |
| `VoidDisplaySharing` | HTTP、WebSocket、WebRTC、分享路由、viewer 会话和 relay 进程 |
| `Tools/VoidDisplayRelay` | 由 App 启动的本地 Go relay，负责 loopback 控制 API、WebRTC room 和媒体转发 |
| `VoidDisplayObservability` | 结构化诊断事件、快照收集和脱敏 |
| `VoidDisplaySupport` | 支持草稿、历史记录和支持包编排 |
| `VoidDisplayDesignSystem` | 跨功能界面的视觉 token、通用组件和展示模型 |
| `VoidDisplayFoundation` | 跨模块基础类型、权限与持久化支撑 |
| `WebRTC` | `stasel/WebRTC` M152 SwiftPM 二进制依赖 |

SwiftPM target 和依赖关系以 [Package.swift](../Package.swift) 为准。

## 控制平面

`DisplayRuntime` 是显示生命周期的控制平面，持有以下结构化事实：

- `DisplaySurface` 目录与当前显示标识。
- 虚拟显示器 create、edit、delete、rebuild 和 startup restore 事务。
- Preview 和 LAN Web View 的 consumer lease。
- 聚合后的采集需求、有效 capture intent、事务 trace 和运行时快照。

应用启动通过 `DisplayRuntime.restoreStartupVirtualDisplays(source: .startup)` 恢复期望启用的虚拟显示器。用户发起的虚拟显示器变更先进入运行时事务，再经 App adapter 调用 `VoidDisplayVirtualDisplay` 的底层命令。事务在拓扑收敛后更新目录，并对已有 consumer lease 执行恢复或失败收口。创建、删除、启停、编辑和启动恢复共用一条串行队列。编辑者可分别等待保存结果和整个重建任务的终态。

## 原生虚拟屏进程

[虚拟显示能力目录](testing/virtual-display-capabilities.md)和共享参数位于 `VoidDisplayCapabilities`，用 `package` 限定在本仓库的 Swift 包内。应用、驱动、宿主和验收工具都能引用它，不需要访问私有框架。`VirtualDisplayCapability.allCases` 提供统一查询入口，实际效果以系统读回为准。

[宿主通信协议](../Sources/VoidDisplayVirtualDisplay/Services/VirtualDisplayRuntimeDriver.swift)定义创建请求、原位更新和响应。`VoidDisplayVirtualDisplayHost` 使用 `CGVirtualDisplayPrivate` 创建和配置显示器。应用与宿主不依赖 `SkyLightPrivate`。`DisplayHostAcceptance` 链接该模块，只有显式请求 `--verify-skylight-scale` 才创建 SkyLight 虚拟屏。`--list-capabilities` 只读能力目录。`SkyLightPrivateTests` 检查模型与时序，测试期间不创建屏幕。所有模式在构造时执行 100% 的缩放下限检查，详见[自定义倍率](testing/virtual-display-capabilities.md#skylight-自定义倍率)。

App 为每块运行中的虚拟屏启动 `Contents/MacOS/VoidDisplayHost`。该程序先接收一行 JSON 创建描述，在自身首次查询显示模式前创建原生显示器，再按逻辑尺寸、像素尺寸和刷新率选择模式并读回验证。HiDPI 的像素尺寸为逻辑尺寸的两倍，刷新率按 CoreGraphics 返回的整数 Hz 匹配。

这个进程边界处理了原生 API 的两个生命周期限制：进程先查询其他显示器时，新建虚拟屏的模式查询可能为空；主动切换模式后，释放 `CGVirtualDisplay` 对象可能无法回收显示器，退出创建进程才能完整释放。主应用持有辅助程序的标准输入管道，停用或重建时关闭管道；应用异常退出也产生 EOF。辅助程序异常退出通过现有 generation 机制回报，过期回调不能清除新实例。

原生增删屏幕可能重选其他虚拟屏的逻辑尺寸或 HiDPI 模式。驱动在创建新屏或释放句柄前保存自己持有的其他屏幕的当前模式，保留用户在系统设置中的选择；创建请求同时携带这些模式，宿主把新屏与已有屏幕的模式合并为一次 `.forSession` 配置事务，并读回验证。不能使用随进程退出自动恢复的 `CGDisplaySetDisplayMode`，否则每屏独立宿主退出可能使其他屏幕退回初始模式。

宿主进程退出早于 WindowServer 完成显示器下线。父进程按厂商、产品和序列号确认目标已离线后，再提交一次仍由它持有的屏幕模式，然后回报终止事件；新建屏幕也先等待所有已登记的收尾，包含等待期间新发生的退出，避免采集重配置期间的模式。下线查询每 50 毫秒一次，最长等待 5 秒，查询失败或超时会记录错误。此时父进程的 CoreGraphics 缓存可能尚未反映 WindowServer 的模式降级，不能仅因缓存值未变就跳过提交。首次正常释放前更新快照，收尾期间连续释放保留已有快照；意外退出使用最后保存的模式。模式操作集中在 `SystemVirtualDisplayModePreserver`，校验显示 ID、序列号与完整模式，不涉及其他应用或物理屏幕，不写入永久显示设置，也不通过定时器持续覆盖系统设置。恢复失败记录诊断。虚拟屏仍由其宿主生命周期回收；系统重配置期间的全局画面停顿不能据此宣称消除。

创建过程异步等待 ready，失败、超时或取消会结束辅助程序并进入现有回滚流程。创建期间预留序列号和 generation，清理操作会取消未完成的创建，阻止迟到的 ready 恢复已清理状态。选择「仅保存」时，快捷菜单与采集仍使用活动宿主描述符。选择「保存并应用」时，运行时先保存配置并暂停受影响的消费者，再由原生驱动决定能否向同一宿主发送模式更新。名称、序列号、毫米尺寸、色彩与扩展显示信息须保持不变，手动模式的像素需求不能超过创建上限，自动模式要求上限相同。不满足条件时重建。显式重建始终关闭旧进程后创建新实例。

原位更新通过同一管道传递模式列表、倍率策略及可选的旋转请求与合成时限。应用沿用默认时序。收到宿主确认后，父进程重新枚举模式，优先保留仍有效的原选择，再按配置顺序选择。父进程以会话级事务一并提交目标屏和其他受管屏的模式，核对序列号与完整模式后才更新描述符。快捷切换也要提交并回读。应用失败进入现有事务补偿，恢复之前的配置和消费者。详见[虚拟屏能力与验证](testing/virtual-display-capabilities.md)。

辅助程序通过 Xcode target dependency 和 copy phase 随 App 构建、嵌入。构建门禁检查它与 App 的架构一致，本机签名验收另行核对开发签名；发布打包对辅助程序执行相同架构校验与签名步骤。

## 数据平面

帧、像素缓冲区、`SCStream`、Preview 渲染、WebRTC peer、WebSocket 连接、HTTP 请求和编码流程留在 Capture 与 Sharing 模块。Runtime 只分发结构化 intent，不持有这些资源对象。

LAN Web View 的分享路由生命周期与帧需求分开管理。启用分享会建立受 capability 保护的页面与信令入口。零 viewer 时路由可以继续有效，采集流只在 Preview 或实际 viewer 产生帧需求时运行。

共享链路统一使用 H.265（HEVC）。应用通过公开的 RTCVideoEncoderFactory 与 RTCVideoEncoder 接口接入 VideoToolbox 硬件编码器，沿用原版 WebRTC SDK 负责协商和传输。编码器使用实时编码、禁止帧重排并将帧等待上限设为 0，异步提交帧。在途帧最多两个，满槽时保留一张最新待送帧，新输入替换旧待送帧，并由完成回调推进提交，确保输入停止后仍能输出最后画面。编码器使用自身缓冲池并批量复制像素平面，避免硬件参考帧占满 ScreenCaptureKit 的采集缓冲区；关键帧携带 VPS、SPS、PPS，转换为 Annex B 后交给 WebRTC，关键帧间隔沿用 7,200 帧或 240 秒上限，并响应即时关键帧请求。

SDR 使用 HEVC Main（profile-id=1）。HDR 和参考 HDR 仅在 Apple 芯片及活动屏幕具有扩展动态范围时采集，采用 [ScreenCaptureKit 的 canonical HDR 配置](https://developer.apple.com/videos/play/wwdc2024/10088/)。采集保留 xf44 的 10 位 P3/PQ 像素，VideoToolbox 转为 x420 的 BT.2020/PQ，使用 HEVC Main 10（profile-id=2）。Display P3 色度选项本身不启用 HDR。预览与共享复用采集会话。

发送端按源规格初始化编码器，在 ready 和 answer 中传递 isHDR。两档使用 Main tier、Level 6、SRST。浏览器只协商当前档位及对应 RTX，relay 核对发布者和观看者的 SDP 档位，保留观看者的 payload type。接收端不支持时显示提示并停止协商。解码出的颜色标签与实体屏幕亮度需分别验证。

VideoToolbox 按上述档位使用 AutoLevel。共享输出统一限制为每帧 35,651,584 个亮度像素、每秒 1,069,547,520 个亮度样本，并计入编码器按 16 像素对齐的尺寸填充。自动与流畅模式在该范围内保持源分辨率和帧率，超出时缩放画面；节能模式额外沿用 1080p30 像素预算。发送参数和带宽估计均按最终输出像素率乘以 0.05 计算码率，上限预算最低为 2 Mbps，下限为上限预算的四分之一且最低为 1.5 Mbps。更改输出边界须同步检查实际码流等级与 SDP 声明。发送端诊断保留实际编码器、是否节能、帧率及限速原因，本机硬件路径与性能须以真实运行结果验证。

VideoToolbox 的 AutoLevel 硬件输出会声明 High tier，公开配置未提供 tier 选择，而所测 Chrome 的 WebRTC 接收能力声明 Main tier。编码器通过 DataRateLimits 约束每秒最多 60 Mbps，并在已有 Annex B 输出边界将单时间层 Main 或 Main 10 的 VPS/SPS 声明统一为 Main tier、Level 6；保留其余参数、图像载荷与防竞争字节。高于 Level 6 或不符合该编码配置的参数集禁止进入发送链路。该声明转换依赖前述尺寸、样本率及硬码率约束；若硬件 API 能直接生成所需声明，可移除转换，保留码流一致性回归。

交互式共享优先降低整链路延迟，持续帧率与呈现掉帧作为约束。更换编码格式须同时比较延迟 P50、P95、画面质量、实际码率及 App、relay、helper 的资源占用；硬件编码器单独耗时更短不能证明整链路更快。实验通路与未通过筛选的参数保存在验收资料中，不进入产品默认配置。

LAN Web View 当前传输无音频的交互式桌面画面。Relay 在 viewer 的 SDP 中协商 `playout-delay` RTP 扩展，并按每个 viewer 协商的扩展 ID 写入最小与最大播放延迟 `0/0 ms`，请求接收端即时解码。浏览器继续决定解码后的合成与实际呈现时间，该参数不等于端到端延迟。未协商该扩展的 viewer 不接收它；写入只修改转发副本，保留原始媒体时间戳和 payload。

预览和共享在等待采集需求生效后核对会话身份。同一显示 ID 重建时，旧会话上的订阅不会交给新窗口或新 viewer。每个采集会话的配置、延迟调整和停止状态由一个 actor 管理。

完整访问和资源边界见 [LAN Web View 安全契约](./security/lan-web-view.md)。

## 依赖边界

以下约束需要长期保持：

1. `VoidDisplayRuntime` 不导入 SwiftUI、AppKit、ScreenCaptureKit、Capture、Sharing、VirtualDisplay 或 App target。
2. `VoidDisplayVirtualDisplay` 不依赖 `VoidDisplayRuntime`。App adapter 负责在两者之间映射命令和结果。
3. Runtime 不持有帧、session、peer、socket、listener 或 relay 进程。
4. UI 不直接执行底层虚拟显示器事务，也不绕过 consumer lease 启停 Preview 或 LAN Web View。
5. 用户可见文案使用 Displays、Preview、LAN Web View 和 Diagnostics，内部 `DisplaySurface`、lease、intent 等术语不进入产品界面。

`Package.swift` 的 target 依赖图与编译器约束直接模块依赖。跨层调用、资源所有权和运行时行为由代码审查与对应 SwiftPM 测试共同验证。

## 诊断与隐私

Diagnostics 以 runtime snapshot 作为主要结构化状态来源。事件库、实时诊断快照和支持包使用同一 NDJSON 事件编码，每行一个事件，保留毫秒时间戳。健康摘要统计 24 小时内仍保留的问题记录，诊断列表最多展示最近 25 项。支持包在落盘前经过最终脱敏边界，调用方提供的内容不会被默认视为已清洗。新增诊断字段或附件时，需要同时扩展脱敏测试和支持包测试。

Runtime 的 lease 集合只保存仍受管理的 consumer。释放时先生成终态结果并解除等待，再移除条目；失败且可重试的 Preview 保留到用户重试或关闭。只有 attach 可以创建 lease，其他状态更新只能修改现存 ID。关闭后返回的异步结果使用 `invalidated`，不能恢复旧窗口或采集需求。历史排障信息由现有事件与事务诊断记录承担。

Runtime snapshot 使用 schema 8，`latestFailure` 保存最近一次有效失败的代码与进程内递增序号。Runtime 在接受采集结果、独立 consumer 失败和事务终态时记录该值；过期结果、正常取消及同一失败的重复传播不推进序号，成功操作不清除最近失败。Diagnostics 直接读取该字段，禁止从显示器顺序或不同诊断集合的排列推断失败先后。

采集失败按当前 intent 内的失败码去重，其他 consumer 的成功或失败结果不会使旧通知重新计数。新 intent 替换旧 intent 时回收该显示源的去重记录，避免保存跨请求历史。

## 验证入口

小范围架构改动先运行对应 target 测试和 Debug build：

```bash
scripts/ci/unit.sh --filter '<test-filter>'
scripts/ci/xcode.sh --action build --configuration Debug \
  --destination "platform=macOS,arch=$(uname -m)"
```

跨模块、并发、持久化、网络、安全或发布相关改动按照 [测试策略](./testing/testing-strategy.md) 和根目录 [AGENTS.md](../AGENTS.md) 提升验证范围。


## 用途模板和共享窗口

创建表单位于 VirtualDisplay，返回 `CreatedDisplayOutcome(configID, shouldOpenPreview)`。App 使用该 ID 调用现有预览入口；创建后的内容放置说明由主窗口和共享窗口共用。共享窗口使用 configID 标识，读取当前运行 displayID 与有效路由。Core Image 生成带留白的二维码，不引入编码依赖或第二份共享会话状态。

Runtime 诊断 schema 8 移除了场景批次进度和结果。单个显示器的生命周期事务及消费者恢复保持独立记录。
