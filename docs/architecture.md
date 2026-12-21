# VoidDisplay 当前架构

## 产品边界

VoidDisplay 在 macOS 上创建和管理 HiDPI 虚拟显示器。独立虚拟屏为无头 Mac 提供单屏或多屏输出，配套虚拟屏通过镜像增强直连外接屏的显示效果。两类屏幕的用途、主屏选择和恢复原则见[产品定位](./product-positioning.md)。

远程桌面软件负责将被控 Mac 的显示输出映射到观看端。虚幕另提供本机 Preview 与可信局域网内的 LAN Web View，不提供公网中继、远程输入、剪贴板控制、账号体系或浏览器控制接口。

## 组件职责

| 组件 | 职责 |
| --- | --- |
| `Apps/VoidDisplay` | Xcode App 入口、应用图标、Info.plist 文案和本地化资源 |
| `VoidDisplayApp` | 应用生命周期、窗口路由、设置、诊断、共享展示映射和运行时适配 |
| `VoidDisplayInterface` | Studio、菜单栏、展示值与用户操作契约，另含开发用紧凑列表和内存数据源 |
| `VoidDisplayRuntime` | 显示目录、事务、consumer lease、需求聚合、快照和 intent 分发 |
| `VoidDisplayCapabilities` | 包内共享的[能力目录](../Sources/VoidDisplayCapabilities/VirtualDisplayCapability.swift)、显示参数、色彩与像素密度规则、SkyLight 配置值 |
| `VoidDisplayVirtualDisplay` | 显示规格与推荐、配置持久化、宿主管理、拓扑与配套屏的原生执行、读回和补偿 |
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
| `VoidDisplayDesignSystem` | 语义主题、通用控件和视觉样式 |
| `VoidDisplayFoundation` | 跨模块基础类型、权限与持久化支撑 |
| `WebRTC` | `stasel/WebRTC` M152 SwiftPM 二进制依赖 |

SwiftPM target 和依赖关系以 [Package.swift](../Package.swift) 为准。

## 可替换界面

Studio 和菜单栏共用应用级的 [DisplayWorkspace](../Sources/VoidDisplayApp/Composition/DisplayWorkspace.swift)。替换主窗口时，正在运行的显示器、首选主屏、预览与共享会话、待确认操作都由原有业务对象继续管理。当前选择、展开状态、布局内导航和未提交的表单草稿由具体界面持有。

[DisplayInterfaceSource](../Sources/VoidDisplayInterface/Presentation/DisplayInterface.swift) 规定界面与应用之间的数据和操作边界。

| 接口 | 使用约束 |
| --- | --- |
| `presentation` | 从当前运行快照、保存配置和操作结果生成只读展示值。配套屏的状态归入所属物理屏。界面不维护第二份可写的运行状态。 |
| `perform(_:from:)` | 提交明确的目标、期望结果和操作来源。例如启停使用 `setRunning(reference, enabled:)`，执行时重新核对目标身份和代次。界面按返回结果和最新快照展示成功、失败或待确认状态。 |
| `shareAddress(for:)` | 需要展示或复制时才按目标读取有效地址。通用展示值不携带共享凭证、视频帧或完整诊断历史。 |

- 更换**主题**时，通过 SwiftUI 环境注入 [DisplayTheme](../Sources/VoidDisplayDesignSystem/Components/DisplayTheme.swift)。通用控件和样式由 DesignSystem 提供，封面和动画由具体布局决定。
- 更换**布局**时，由 [HomeView](../Sources/VoidDisplayApp/Navigation/HomeView.swift) 装配 Studio、草稿校验与窗口路由。新布局可像[紧凑列表](../Sources/VoidDisplayInterface/Development/CompactDisplayList.swift)一样绑定同一数据源。推荐、校验、权限重试、回退和共享逻辑由应用复用。换布局不得重复执行开窗或复制操作。
- 更换**数据源**时，预览和纯界面测试可注入 [InMemoryDisplaySource](../Sources/VoidDisplayInterface/Development/InMemoryDisplaySource.swift)，设置场景和响应并检查操作记录。该数据源不创建真实显示器、不申请系统权限、不监听网络。涉及真实副作用的行为另做集成和实机验证。

## 控制平面

`DisplayRuntime` 是显示生命周期的控制平面，持有以下结构化事实：

- `DisplaySurface` 目录与当前显示标识。
- 虚拟显示器 create、edit、delete、rebuild 和 startup restore 事务。
- Preview 和 LAN Web View 的 consumer lease。
- 聚合后的采集需求、有效 capture intent、事务 trace 和运行时快照。

### 身份和保存

独立屏由配置 UUID 标识，即使两块屏规格完全相同，也能分别启停、重建和恢复。宿主重建会产生新的运行代次，系统显示 ID 可能变化或被复用。旧宿主的退出回调只能清理匹配的代次。硬件序列号用于核对原生输出，修改后尚未应用时，其他配置仍不能占用正在使用的旧序列号。

[VirtualDisplaySettings](../Sources/VoidDisplayVirtualDisplay/Services/VirtualDisplayStore.swift) 使用版本 4，将有序配置和可选首选主屏一起原子写入。首次缺失为空，无法解码或版本不符时保留原文件并报告错误。仅保存只更新配置，运行规格和当前模式从宿主读回。创建时可分别选择立即启用和登录恢复，临时启停不改 `restoreOnLogin`。启动时仅恢复已勾选的配置，单屏失败不阻断其余输出。

保存并应用时，配置文件把候选值与 `pendingEdit` 一次写入。该记录保存本次事务 UUID 和这块屏之前的保存值。确认成功或无需试用且执行完成后才原子清除记录。撤销、超时、失败和启动时发现未完成记录，均按配置 UUID 复原目标，保留排序和其他屏的修改。准备写入时同时校验候选集合与恢复后的集合，防止旧序列号被占用。启动恢复落盘失败时保留原始文件并报告加载错误，不使用候选值创建宿主。仅保存与无需变更宿主或模式的编辑直接提交。

[物理屏目录](../Sources/VoidDisplayFoundation/Screen/PhysicalDisplayCatalogProvider.swift) 在不请求录屏权限的情况下枚举在线输出。连接 UUID 在断线后失效。只有唯一可靠的硬件标识可持久匹配增强偏好和主屏意图。配套屏由 [ExternalHiDPICompanionCoordinator](../Sources/VoidDisplayVirtualDisplay/Services/ExternalHiDPICompanionCoordinator.swift) 绑定物理连接并读回镜像状态，随断线释放，不进入独立配置。未测得对角线时，用户修正只作用于当前连接。重连只恢复对应面板已确认的偏好。

### 操作与安全边界

主屏选择、启停、创建删除、应用编辑、切换模式、增强与自动重连进入 [Runtime 队列](../Sources/VoidDisplayRuntime/Runtime/DisplayRuntime+VirtualDisplayQueue.swift)。不改变输出的排序、仅保存、登录恢复设置无需重建。配置基线、活动事务和命令执行前的指纹核对防止跨入口覆盖。

- 列表排序只改变配置顺序。**当前主屏和空间位置**由系统读回，首选主屏保留用户意图。增强中的物理屏以镜像源参与布局，首选记录指向可唯一识别的物理屏。显式切换保留相对位置，读回验证成功后才写首选。首选暂不可用时保留偏好，用户另选后以新选择为准。启动恢复、首选独立屏重新启用或换宿主时才重用已有意图，热插拔不触发桌面切换。
- 停用或删除可能移除最后一块可用输出时，Runtime 发出一次性的**执行前确认**并释放队列。关闭提示或取消均不执行。获准后重新入队，核对配置、动作、代次和可用输出。配套实例不增加安全输出数。其他独立屏需在最新拓扑中具有活动的独立输出，并能按宿主序列号读回模式。仅有运行句柄或过期采集目录时仍须确认。
- 高风险模式变更、无头主机上的显示器编辑和手动增强由 [Runtime](../Sources/VoidDisplayRuntime/Runtime/DisplayRuntime+SafetyNet.swift) 在应用后提供 **15 秒试用**。关闭窗口不停止倒计时。保留、撤销、超时和断线按事务 ID 直接推进原操作，只接受一次决定，避免排在等待自身完成的队列后面。手动增强的新偏好仅在保留后提交。正常退出先撤销未确认的试用再回收资源。
- **回退**时恢复变更前的实际模式，原先已增强时还需恢复旧镜像与缩放。完成读回前不放行冲突写入。系统独立解除或改换镜像时，预览和共享只跟随同一连接当前有效的来源，原会话不能覆盖用户的新选择。分别核对主屏、模式、保存值和受影响会话。若系统拒绝恢复首选主屏，已生效的命令报告部分恢复失败，撤销或失败补偿报告恢复失败。诊断保留实际主屏与失败原因。
- [媒体操作](../Sources/VoidDisplayApp/Composition/DisplayWorkspace+Media.swift) 先预检录屏权限与目标，再按需启屏、获取使用需求。授权后按原操作 ID 重试，重新检查目标和代次。换布局继续显示待确认状态，开窗和复制链接只在相应操作成功时执行。详见[共享安全契约](security/lan-web-view.md)。

### 模式与影响范围

[DisplayModePolicy](../Sources/VoidDisplayVirtualDisplay/Logic/DisplayModePolicy.swift) 对创建、编辑、增强与重连共用比例、方向、密度和上限判断。逻辑工作区、渲染缓冲和目标面板独立呈现。没有原生信息时，未镜像输出仅提供比例参考。保留合法偏好及用户请求的精确刷新率，驱动按整数 Hz 匹配读回，不能将候选列表当作实际输出。

更新计划从活动描述和新规格计算。提交前、出队后、暂停会话后分别核对范围与宿主身份。未变化时不替换实例，已注册档位可直接切换，允许原地更新时复用宿主。原地失败先读回，不自动扩大重建范围。为避免无关屏离线或中断其预览和共享，换宿主时只重建目标屏，主屏也遵循这一规则。先核对目标身份和存活屏的实际模式，缺少可靠读回时阻止拆除。模式切换、创建、原地更新与断开后的模式恢复由同一驱动串行提交。停用、删除需等原生离线并核验存活屏，持久化和运行结果分别记录。修复拓扑只处理已折叠的镜像或重合的受管输出，保留其他布局。

长期运行的应用可能在其他宿主退出后读不到存活屏的 CoreGraphics 模式。此时 [ManagedDisplayReadback](../Sources/VoidDisplayVirtualDisplay/Services/ManagedDisplayReadback.swift) 在变更边界通过同一应用包的短生命周期 VoidDisplayHost 批量复查。它核对在线状态、显示 ID、厂商、产品、序列号和实际模式，恢复后精确读回。系统新增、移除和模式变更通知让旧观察失效。界面同步读取只使用有效观察，不派生进程，也不以配置推断当前画面。

## 原生虚拟屏进程

[虚拟显示能力目录](testing/virtual-display-capabilities.md)和共享参数位于 `VoidDisplayCapabilities`，用 `package` 限定在本仓库的 Swift 包内。应用、驱动、宿主和验收工具都能引用它，不需要访问私有框架。`VirtualDisplayCapability.allCases` 提供统一查询入口，实际效果以系统读回为准。

[宿主通信协议](../Sources/VoidDisplayVirtualDisplay/Services/VirtualDisplayRuntimeDriver.swift)定义创建请求、原地更新和响应。`VoidDisplayVirtualDisplayHost` 使用 `CGVirtualDisplayPrivate` 创建和配置显示器。应用与宿主不依赖 `SkyLightPrivate`。`DisplayHostAcceptance` 链接该模块，只有显式请求 `--verify-skylight-scale` 才创建 SkyLight 虚拟屏。`--list-capabilities` 只读能力目录。`SkyLightPrivateTests` 检查模型与时序，测试期间不创建屏幕。所有模式在构造时执行 100% 的缩放下限检查，详见[自定义倍率](testing/virtual-display-capabilities.md#skylight-自定义倍率)。

App 为每块运行中的虚拟屏启动 `Contents/MacOS/VoidDisplayHost`。该程序先接收一行 JSON 创建描述，在自身首次查询显示模式前创建原生显示器，再按逻辑尺寸、像素尺寸和刷新率选择模式并读回验证。HiDPI 的像素尺寸为逻辑尺寸的两倍，刷新率按 CoreGraphics 返回的整数 Hz 匹配。

这个进程边界处理了原生 API 的两个生命周期限制：进程先查询其他显示器时，新建虚拟屏的模式查询可能为空；主动切换模式后，释放 `CGVirtualDisplay` 对象可能无法回收显示器，退出创建进程才能完整释放。主应用持有辅助程序的标准输入管道，停用或重建时关闭管道；应用异常退出也产生 EOF。辅助程序异常退出通过现有 generation 机制回报，过期回调不能清除新实例。

原生增删屏幕可能重选其他虚拟屏的逻辑尺寸或 HiDPI 模式。驱动在创建新屏或释放句柄前保存自己持有的其他屏幕的当前模式，保留用户在系统设置中的选择；创建请求同时携带这些模式，宿主把新屏与已有屏幕的模式合并为一次 `.forSession` 配置事务，并读回验证。不能使用随进程退出自动恢复的 `CGDisplaySetDisplayMode`，否则每屏独立宿主退出可能使其他屏幕退回初始模式。

宿主退出时，WindowServer 可能仍在处理下线。[模式保留器](../Sources/VoidDisplayVirtualDisplay/Services/VirtualDisplayModePreservation.swift)按厂商、产品和序列号核对目标，最多等待 5 秒。[下线协调器](../Sources/VoidDisplayVirtualDisplay/Services/DisplayTeardownCoordinator.swift)先检查当前拓扑，再通过显示重配置通知复核，仅在通知不可用时轮询。无法读取拓扑时不能判定目标已下线，超时或恢复失败会记录诊断。

确认下线后，驱动重新提交并核验其余受管屏幕的模式。CoreGraphics 缓存可能晚于系统重配置更新，即使缓存值没变也需要提交。连续释放沿用首块屏退出前的快照，意外退出使用最后保存的模式。创建新屏前需等所有退出处理完成，避免把临时模式当作用户选择。恢复只作用于驱动仍持有的屏幕和当前登录会话。

创建过程异步等待 ready，失败、超时或取消会结束辅助程序并进入现有回滚流程。创建期间预留序列号和 generation，清理操作会取消未完成的创建，阻止迟到的 ready 恢复已清理状态。选择「仅保存」时，快捷菜单与采集仍使用活动宿主描述符。选择「保存并应用」时，按预检结果保存配置，只有需要更换宿主时才暂停受影响的消费者。名称、序列号、毫米尺寸、色彩与扩展显示信息须保持不变，手动模式的像素需求不能超过创建上限，自动模式要求上限相同。不满足条件时重建。显式重建始终关闭旧进程后创建新实例。

原地更新通过同一管道传递模式列表、倍率策略及可选的旋转请求与合成时限。应用沿用默认时序。收到宿主确认后，父进程重新枚举模式，优先保留仍有效的原选择，再按配置顺序选择。父进程以会话级事务一并提交目标屏和其他受管屏的模式，核对序列号与完整模式后才更新描述符。快捷切换也要提交并回读。应用失败进入现有事务补偿，恢复之前的配置和消费者。详见[虚拟屏能力与验证](testing/virtual-display-capabilities.md)。

辅助程序通过 Xcode target dependency 和 copy phase 随 App 构建、嵌入。构建门禁检查它与 App 的架构一致，本机签名验收另行核对开发签名；发布打包对辅助程序执行相同架构校验与签名步骤。

## 数据平面

预览窗口由 [CapturePreviewWindowCoordinator](../Sources/VoidDisplayCapture/Rendering/CapturePreviewWindowCoordinator.swift) 弱引用。SwiftUI 视图持有协调器，避免通过状态反向持有宿主窗口。关闭预览只释放相应的消费需求，仍在共享的同一显示源继续采集。见[预览窗口释放与共享连续性](./testing/testing-strategy.md#预览窗口释放与共享连续性)。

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
4. `VoidDisplayInterface` 只依赖 DesignSystem 和系统框架。静态门禁检查依赖与显示写入、隐私、剪贴板等 API。界面只提交意图，不操作宿主、网络或采集资源。
5. 用户可见文案使用 Displays、Preview、LAN Web View 和 Diagnostics，内部 `DisplaySurface`、lease、intent 等术语不进入产品界面。

`Package.swift` 的 target 依赖图与编译器约束直接模块依赖。跨层调用、资源所有权和运行时行为由代码审查与对应 SwiftPM 测试共同验证。

## 诊断与隐私

Diagnostics 以 runtime snapshot 作为主要结构化状态来源。事件库、实时诊断快照和支持包使用同一 NDJSON 事件编码，每行一个事件，保留毫秒时间戳。健康摘要统计 24 小时内仍保留的问题记录，诊断列表最多展示最近 25 项。支持包在落盘前经过最终脱敏边界，调用方提供的内容不会被默认视为已清洗。新增诊断字段或附件时，需要同时扩展脱敏测试和支持包测试。

Runtime 的 lease 集合只保存仍受管理的 consumer。释放时先生成终态结果并解除等待，再移除条目；失败且可重试的 Preview 保留到用户重试或关闭。只有 attach 可以创建 lease，其他状态更新只能修改现存 ID。关闭后返回的异步结果使用 `invalidated`，不能恢复旧窗口或采集需求。历史排障信息由现有事件与事务诊断记录承担。

Runtime snapshot 使用 schema 9，记录事务 ID、操作来源、影响范围与原因、读回、消费者恢复和补偿结果。`latestFailure` 保存最近一次有效失败的代码与进程内递增序号。Runtime 在接受采集结果、独立 consumer 失败和事务终态时记录该值；过期结果、正常取消及同一失败的重复传播不推进序号，成功操作不清除最近失败。Diagnostics 直接读取该字段，禁止从显示器顺序或不同诊断集合的排列推断失败先后。

采集失败按当前 intent 内的失败码去重，其他 consumer 的成功或失败结果不会使旧通知重新计数。新 intent 替换旧 intent 时回收该显示源的去重记录，避免保存跨请求历史。

## 验证入口

小范围架构改动先运行对应 target 测试和 Debug build：

```bash
scripts/ci/unit.sh --filter '<test-filter>'
scripts/ci/xcode.sh --action build --configuration Debug \
  --destination "platform=macOS,arch=$(uname -m)"
```

跨模块、并发、持久化、网络、安全或发布相关改动按照 [测试策略](./testing/testing-strategy.md) 和根目录 [AGENTS.md](../AGENTS.md) 提升验证范围。
