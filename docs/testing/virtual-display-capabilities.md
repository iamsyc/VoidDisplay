# VoidDisplay 内部虚拟显示能力目录

在仓库根目录运行 `swift run DisplayHostAcceptance --list-capabilities`。命令逐行输出接入级别、能力名和 Swift 入口，在启动 AppKit 事件循环前退出。也可以在代码中遍历 [`VirtualDisplayCapability.allCases`](../../Sources/VoidDisplayCapabilities/VirtualDisplayCapability.swift)，通过 `access` 筛选，用 `entryPoint` 定位实现。清单描述项目支持的操作，无法预测当前 Mac 的显示效果。

| 接入级别 | 能力 | 代码入口与验证范围 |
|---|---|---|
| `application` | 原屏更新、自动 HiDPI、竖屏、P3、HDR、参考 HDR | [运行描述与模式](../../Sources/VoidDisplayCapabilities/VirtualDisplayRuntimeDescriptor.swift)供应用和宿主共用。应用通过现有事务应用配置，随后核验选中模式。竖屏使用宽高互换。 |
| `hostRequest` | 旋转请求、合成刷新时限、扩展设备信息 | [时序与设备信息](../../Sources/VoidDisplayCapabilities/VirtualDisplaySettings.swift)可送入[宿主](../../Sources/VoidDisplayVirtualDisplayHost/VirtualDisplayHost.swift)并在 CG 对象上读回。界面未启用这些选项。请求成功无法证明桌面已旋转、延迟变低或元数据已发布。 |
| `skyLightRuntime` | 独立点数与像素尺寸、原生与首选及其他模式、自定义倍率、原屏更新倍率 | [SkyLightVirtualDisplay](../../Sources/SkyLightPrivate/SkyLightVirtualDisplay.swift) 可实际创建、更新和销毁显示器。仅供项目内部显式调用，未接入应用界面或默认宿主。 |
| `skyLightModel` | 旋转掩码、模式选项、其他设备级选项 | [SkyLight 模型](../../Sources/VoidDisplayCapabilities/SkyLightDisplaySettings.swift)保存参数，[SkyLightPrivate](../../Sources/SkyLightPrivate/SkyLightDisplayBridge.swift)负责字典与系统内存读回。各字段的实际显示效果需要分别验证。 |

## 在新功能中复用

在 [Package.swift](../../Package.swift) 将 `VoidDisplayCapabilities` 加入包内调用方的 `dependencies`。该模块只提供包内类型，不对外发布。构造参数无需启动应用或导入私有接口。需要显示副作用时沿用项目内的 `DisplayRuntime` 事务和 `VirtualDisplayRuntimeDriving`，避免从界面直接管理原生对象。

```swift
import CoreGraphics
import VoidDisplayCapabilities

let request = VirtualDisplayRuntimeDescriptor(
    name: "Example", serialNumber: 41, physicalSize: CGSize(width: 310, height: 174),
    maximumPixelDimensions: .init(width: 3840, height: 2160),
    modes: [.init(width: 1920, height: 1080, refreshRate: 60, isHiDPI: true)],
    colorMode: .displayP3,
    timing: .init(rotation: .allowed, refreshDeadline: 0.008),
    displayInfo: .init(manufactureYear: 2025, manufactureWeek: 19)
)
```

`timing` 可随模式更新传递。`rotation` 是允许旋转的请求，不能传角度。`refreshDeadline` 默认 0，实测合成时限的上限是 1/60 秒。`displayInfo` 只能在创建时写入。使用 `current.canUpdateModes(to: request)` 判断能否保留宿主。`automaticHiDPI` 打开时，用创建时的像素上限计算密度，传给宿主的每一项 `isHiDPI` 都应是已解析的倍率。应用在 `VirtualDisplayRendering.effectiveModes` 中完成这一步。

## 独立验证 SkyLight 配置

只构造模式时引入 `VoidDisplayCapabilities` 即可。需要检查私有字典及系统返回值时，在验证目标的 `dependencies` 中加入 `SkyLightPrivate` 并导入它。以下代码可在 `SkyLightPrivateTests` 中运行。

```swift
import SkyLightPrivate
import VoidDisplayCapabilities

let native = try SkyLightDisplayMode(
    sizeInPixels: .init(width: 3840, height: 2160),
    sizeInPoints: .init(width: 3840, height: 2160), refreshRate: 60
)
let preferred = try SkyLightDisplayMode(
    sizeInPixels: .init(width: 2880, height: 1620),
    sizeInPoints: .init(width: 1920, height: 1080), refreshRate: 60
)
let settings = SkyLightDisplaySettings(nativeMode: native, preferredMode: preferred, rotations: 7)
let requested = settings.dictionaryRepresentation
let readBack = try settings.systemRepresentation()
```

前者保留请求值，后者调用系统的字典构造方法和 `dictionaryRepresentation` 读取实际接受的字段。系统类或接口缺失时抛出 `SkyLightModelError.unavailable`，构造被拒时抛出 `.rejected`。`SkyLightDisplayMode` 和 `SkyLightDisplayConfiguration` 也提供相同的读回入口。模式的 `options` 和 `eotf` 与设备的 `options`、`type`、`subtype`、`uti` 分开保存。

在 macOS 27.2.1 上，1920 × 1080 点配 2400 × 1350、2880 × 1620、3360 × 1890 像素均能读回。原生和首选模式分开指定时索引分别为 0 和 1，相同时共用索引 0。直接给模式对象写入 0.008 秒后，导出的字典包含这个值，系统从该字典重新构造模式后读到 0。请区分请求值、系统模型读回与显示器实际状态。

## SkyLight 自定义倍率

**禁止在任何测试中使用低于 100% 的虚拟屏缩放，包括临时脚本和内存模型。** 系统的显示模式构造器与窗口事务有不同的下限。macOS 27.2.1 的 `SLSTransactionSetWindowResolution` 对正倍率要求至少为 1。低于下限可能让多个应用在更新窗口时同时退出，影响其他屏幕上的工作。只创建副屏无法隔离该风险。

[模式构造器](../../Sources/VoidDisplayCapabilities/SkyLightDisplaySettings.swift)统一限制在 1× 至 4×，检查横纵比例一致且像素尺寸为整数。这个范围限定项目允许提交的值。不同系统和设备的实际支持仍需读回。可以指定倍率，也可以直接指定目标像素尺寸。下面两种写法都得到 2880 × 1620 像素。

```swift
import VoidDisplayCapabilities

let desktop = VirtualDisplaySize(width: 1920, height: 1080)
let scaled = try SkyLightDisplayMode(sizeInPoints: desktop, scale: 1.5, refreshRate: 60)
let byPixels = try SkyLightDisplayMode(
    sizeInPixels: .init(width: 2880, height: 1620), sizeInPoints: desktop, refreshRate: 60
)
```

需要真正创建显示器时，在包内目标添加 `SkyLightPrivate` 依赖。主线程使用 `try SkyLightVirtualDisplay(configuration: configuration, preferred: scaled)` 创建并持有实例。用 `try display.apply(preferred: next)` 替换模式表，`alternatives:` 可附加其他可选模式。所有模式都受创建时的像素上限约束。结束时调用 `display.destroy()`。实际生命周期和独立进程核验见[倍率验收](../../Tools/DisplayHostAcceptance/SkyLightScaleAcceptance.swift)。

### 模式生效的条件

1. 设备配置 `options` 开启 `0x200`，进入严格模式列表。保留其他配置位，模式自身的 `options` 不承担此作用。相同参数关闭该位时，1920 × 1080 点配 2880 × 1620 像素的请求在本机得到 1×。
2. 对每个目标像素尺寸提供一档同尺寸、同频率的 1× 时序。以 1.5× 为例，原生模式为 2880 × 1620 点和像素，首选模式为 1920 × 1080 点、2880 × 1620 像素。不同点尺寸可以共用同一时序。一次对照中，提供了时序的 1.5×、1.75× 进入系统模式表，缺少时序的 1.25× 被跳过。
3. `applySettings:` 成功只说明请求被接收。检查 `CGDisplayCopyDisplayMode` 的点数和像素尺寸，按显示 ID 匹配 `NSScreen`，再在实际绘制内容的测试窗上检查 `backingScaleFactor`、图层比例和 [convertToBacking](https://developer.apple.com/documentation/appkit/nswindow/converttobacking%28_%3A%29)。默认枚举可能遗漏分数倍率，查看完整列表时传入 `kCGDisplayShowDuplicateLowResolutionModes`。

### 本机验收证据

macOS 27.2.1（26B131，arm64），60 Hz。在同一显示 ID 上先后完成 13 次独立读回，包括恢复到最初的 1.5×。下表列出部分样本。观察进程只绘制并缓存自己的 200 × 100 点窗口。

| 桌面点数 | 当前模式像素 | 屏幕与窗口倍率 | 测试窗位图像素 |
|---|---|---|---|
| 1920 × 1080 | 2400 × 1350 | 1.25× | 250 × 125 |
| 1920 × 1080 | 2880 × 1620 | 1.5× | 300 × 150 |
| 1920 × 1080 | 3360 × 1890 | 1.75× | 350 × 175 |
| 1536 × 864 | 1920 × 1080 | 1.25× | 250 × 125 |
| 1280 × 720 | 1920 × 1080 | 1.5× | 300 × 150 |
| 1280 × 720 | 2880 × 1620 | 2.25× | 450 × 225 |
| 1280 × 720 | 3200 × 1800 | 2.5× | 500 × 250 |
| 1280 × 720 | 3840 × 2160 | 3× | 600 × 300 |

1.2× 的窗口实际返回约 1.200000048，转换结果略大于 240 × 120，缓存位图向上取整到 241 × 121。另一次单独观察中，960 × 540 点配 3840 × 2160 像素读回 4×。这些数据仅说明当前模式和测试窗的渲染结果。预览、采集、编码、远端画面、长期稳定性与其他系统版本均需单独验证。

`DisplayHostAcceptance --verify-skylight-scale <evidence.json>` 是实屏实验入口。只在无未保存工作的隔离测试会话中运行。命令占用临时序列号 4020197，核对原有屏幕、主屏、模式与退出后的屏幕集合。各档观察保存至 `readings`。系统可能重排窗口，原屏集合恢复也无法证明窗口、应用和文档已全部恢复。

## 记录新发现

在 [`VirtualDisplayCapability`](../../Sources/VoidDisplayCapabilities/VirtualDisplayCapability.swift) 登记接入级别和入口。共享类型留在 `VoidDisplayCapabilities`，原生声明、私有键名和调用由对应框架的模块负责。参照[目录测试](../../Tests/VoidDisplayCapabilitiesTests/VirtualDisplayCapabilityTests.swift)、[宿主设置测试](../../Tests/VoidDisplayCGVirtualDisplayTests/VirtualDisplayHostSettingsTests.swift)和[SkyLight 模型测试](../../Tests/SkyLightPrivateTests/SkyLightDisplayTests.swift)保留可复核的结果。产品接入后同步更新级别。

## 复测入口

```bash
scripts/ci/unit.sh --filter 'VirtualDisplay(Capability|HostSettings|Process|ModeSelection)Tests|SkyLightDisplayTests'
scripts/dev/build_signed_runtime.sh
scripts/dev/verify_display_host.sh \
  .ai-tmp/signed-runtime/current/signed-runtime-summary.json \
  .ai-tmp/display-host-acceptance
```

后两条用于有人值守的本机验收。脚本只启动签名应用内的 VoidDisplayHost 和独立观察进程，不读屏幕内容。它临时创建序列号 4000932、4000933 的虚拟屏，执行前检查是否已占用，结束时核对原屏幕集合、主屏与模式。系统可能重排窗口、记住设备偏好或生成 ColorSync 文件。原屏幕集合恢复不能证明每个窗口的位置或焦点也已恢复。

| 记录 | 验收条件 |
|---|---|
| `native-acceptance.json` | 6 组宿主场景，包括 59.94 Hz、120 Hz、正常退出、意外终止、父进程退出。独立进程核对显示模式与下线。 |
| `native-driver-acceptance.json` 的 `scenarios` | 8 组双屏场景，先后创建的两块屏分别执行正常及意外退出。检查另一屏与原有屏幕的模式。 |
| 同文件的 `updates` | 一块 2× 屏在另一块屏在线时切换至 1920 × 1080 1×、同尺寸 2×、800 × 1000 2× 30 Hz，再回到 1920 × 1080 2× 60 Hz。每步用独立进程读取逻辑尺寸、像素尺寸、刷新率及其他屏幕，对照宿主 PID、显示 ID 和提交回读。 |
| 同文件的 `colors` | 自动模式下覆盖 sRGB、Display P3、HDR 与参考 HDR。1200 × 800 在 160 PPI 取 1×，高于阈值的对照取 2×。独立读取宽色域及当前、潜在、参考 EDR。 |

若需核验预览、共享或远端 HDR，还需在签名应用及接收端另行检查帧、图像格式、动态范围与连接状态。参考[测试策略](testing-strategy.md)及[显示画质与编码基准](display-quality-benchmark.md)。

## 采集、编码和浏览器验证

在创建或编辑界面选择色彩。sRGB 与 Display P3 保持 SDR。HDR 与参考 HDR 使用相同的 10 位共享链路，参考标志只改变原生屏幕能力。切换横竖屏会交换宽高，自动 HiDPI 保留原先的手动选择。自动模式先为能放下的 2× 候选预留像素，再计算密度，每边上限 8192 像素。

~~~bash
VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 scripts/ci/unit.sh \
  --filter 'ScreenEncoderHardwareTests|DisplayCaptureProfileStateMachineTests|RelaySessionHubTests|WebRTCSessionSupportTests'
~~~

硬编测试使用合成 10 位渐变并解码缩放后的 HEVC，验证位深与色彩信息。浏览器和中继测试覆盖两种档位、RTX、档位不符以及缺少 Main 10 能力时终止协商。实际采集需使用有录屏授权的开发签名程序，选独立测试屏播放动态图样，记录首帧格式与采集源规格，在接收端检查入站统计及 VideoFrame.colorSpace。不得仅以连接成功或 EDR 上限判定通过。

2026-12-13 在同一台 M4 上，用临时开发签名验收入口从 1280 × 720、30 Hz 的独立 HDR 虚拟屏采集动态图样。产品采集器收到 78 帧，首帧为 xf44、P3_D65、SMPTE_ST_2084_PQ。验收入口把采集帧交给产品发布器，经仅对测试开放本机回环候选的中继送到 Chrome 159，浏览器解码三帧后取样为 1280 × 720、bt2020、pq、bt2020-ncl。该实验没有覆盖普通应用的全部操作、跨设备网络、物理面板亮度或参考校色。单独的渐变硬编实验在 1080p 和 720p 解码出 875 和 869 个亮度值。

## 运行时约束

- [宿主](../../Sources/VoidDisplayVirtualDisplayHost/VirtualDisplayHost.swift)一进程持有一个原生显示器。第一行请求给出完整描述符以及其他屏幕模式，创建后按实际模式返回 `ready`。后续行提供模式列表、自动倍率选择与时序请求，`applied` 表示系统接收了新设置。输入结束时宿主退出。
- [父进程](../../Sources/VoidDisplayCGVirtualDisplay/Runtime/CGVirtualDisplayRuntimeDriver.swift)在有 AppKit 事件循环的进程中读取新模式。按逻辑尺寸、像素尺寸及取整的刷新率匹配，在新表中保留仍有效的原先选择，否则按配置顺序选择。原数字模式 ID 可能失效。用当前登录会话一次提交目标和同一驱动所持其余屏幕，再校验序列号与完整模式，结果一致后才更新生效记录。
- [更新约束](../../Sources/VoidDisplayCapabilities/VirtualDisplayRuntimeDescriptor.swift)要求名称、序列号、物理尺寸、色彩和扩展设备信息保持不变。手动倍率可以缩减像素需求，创建上限保持不变。切到自动或继续使用自动时，计算所用像素上限必须等于原值。超出这些条件时需重建。
- 竖屏通过相应的逻辑宽高和足够的像素上限实现。800 × 1200 的 2× 桌面需要至少 1600 × 2400 像素。此路径没有强制旋转已有内容。
- sRGB 使用原生描述符默认色度，其他三档使用 [Display P3 原色和 D65](https://registry.color.org/rgb-registry/displayp3)。两种 SDR 档走三参数模式构造器。HDR 请求只在四参构造器的末参编码为无符号整型时传入 1，参考 HDR 同时要求支持参考标记。接口不符时创建失败。

## 原生实验与静态依据

以下来自 2026-12-12 的 Apple M4、macOS 27.2.1（26B131）、arm64 本机调查。每次系统更新后需重跑上面的验收。Apple [开发者技术支持回复](https://developer.apple.com/forums/thread/853218)未给出创建当前登录会话独立显示器的公开接口。以下内部实现没有公开兼容承诺。

### 自动倍率和选中状态

固定 2400 × 1600 最大像素，单个 1200 × 800 @ 60 Hz 模式。使用 384 × 256、381 × 254、378 × 252 mm 时，自动模式实际依次为 1×、1×、2×。物理尺寸仍为 384 × 256 mm，只把上限改为 2496 × 1664 后变成 2×。

```text
PPI = hypot(最大像素宽, 最大像素高) / (hypot(物理宽毫米, 物理高毫米) / 25.4)
生成 2× 候选 = hiDPI == 1 或 (hiDPI == 2 且 PPI > 160)
```

开启候选后仍会剔除超出像素上限的模式。模式本身可能仅提供 1×。实验中有一次宿主认为选中了 2×，独立读回仍是 1×。带 AppKit 事件循环的控制进程重新选择后，独立读回才变为 2×。另有两轮更新中测试窗口仍在原屏，但缩小桌面后窗口位置有变化。不能保证零闪烁或采集不断流。

### 色彩和时序

在相同几何参数下分别采用默认色度和 P3。系统对 P3 报告宽色域。两组的 `transferFunction` 为 0 时潜在 EDR 都为 1，设为 1 后为 5，叠加 `isReference` 后潜在与参考上限均为 10。这些值是 [NSScreen 的动态范围指标](https://developer.apple.com/videos/play/wwdc2021/10161/?time=302)，无法据此得出显示设备的物理亮度、校准误差或远端画质。

`refreshDeadline` 为 0、0.008、0.012 时，本轮 60 Hz 的 CADisplayLink 周期中位数均约为 16.67 ms，改至 30 Hz 时约为 33.33 ms。该结果不能证明传输延迟有所改善。产品保留默认合成时限。

### 从 CG 到 SkyLight 的参数边界

下表以符号名和函数入口相对偏移定位，避免依赖本次启动的绝对地址。可在同版本镜像中核对 Objective-C 方法编码、ARM64 指令、字典键和浮点常量。应用只使用 CG 层进行创建和下发。`SkyLightPrivate` 提供的 `systemRepresentation()` 仅访问内存模型。独立验收工具通过 `SLVirtualDisplay` 对象管理实屏，未直接调用下表中的服务端函数。

| 模块与镜像 UUID | 核对位置与静态结论 |
|---|---|
| CoreGraphics `72e77a2c-c0e6-3871-b1ef-ec3d728c74de` | `-[CGVirtualDisplay initWithDescriptor:]` +0x254…+0x32c 将毫米宽高、像素上限、嵌套 displayInfo 和可选名称打包给 CDVirtualDisplayCreateWithOptions。`applySettings:` +0x138…+0x314 打包模式的宽、高、刷新率、EOTF 以及设置的 HiDPIMode、RotationMode、ModeList、RefreshDeadlineKey、IsReferenceKey，再调用 CDVirtualDisplayApplySettingsDictionary。 |
| CoreDisplay `d513002d-ad2f-3cc1-a371-81b9162d9939` | `CDVirtualDisplaySettingsIsValid` 检查非空列表及字段类型。`-[VirtualDisplayProxy applyProxySettings:]` +0x200…+0x3a4 解释自动阈值、旋转和参考标志。rotation 仅等于 1 时置真。CGXVirtualDisplayApply 将结果交给显示后端。 |
| SkyLight `1ad26afb-b313-3086-95f0-43fc18b8fbca` | `CAWSManager::virtualDisplayApplyWithDictionary` +0xbc…+0xd8 先尝试 SL 字典，再解析后端字典。+0x210…+0x238 和 +0xc08…+0x1098 生成 2×、1× 候选并检查表面尺寸。+0x1114 处有 512 个生成时序的数量检查。+0x2a0…+0x2c0 将合成时限限定在 0 至 1/60，+0x1438 写入 `SLCADisplay::composition_deadline` 读取的字段。 |

严格列表的判据可在相同 SkyLight 镜像中复核。`virtualDisplayCreate` +0x718 检查配置位 0x200。`GenerateModeListForDisplay` +0x21e4 与 +0x3c58 进入严格路径并优先匹配首选模式。`add_mode_for_slvd_mode` +0x74…+0xa4 匹配像素宽高，+0x244…+0x24c 计算像素宽度和点宽度的浮点比值。`Mode` 按同一个倍率计算两个轴的点数。`set_current_mode` +0x1c8…+0x1e4 将它们写入当前模式。

| 额外能力 | 可表达的信息与限制 |
|---|---|
| 原生与首选模式 | `SLVirtualDisplaySettings` 可分别表示 native、preferred、optional。后端转换 `settingsWithBackendSettings:` +0x40…+0x17c 将首项同时传给 native 和 preferred，其余项放入 optional。系统最终选中状态仍需实读。 |
| 点尺寸与像素尺寸 | `SLVirtualDisplayMode` 字典分别包含 SizeInPixels 和 SizeInPoints。后端转换 `modeWithBackendMode:` +0x74…+0x88 将相同宽高传给两者。系统模式构造器的上限为 4×、刷新率至少 24 Hz。窗口事务另有下限，项目统一要求至少 1×。CG 路径仍只选择 1× 和 2×。 |
| 旋转与选项 | 后端把旋转标志转成 7 或 0 的 rotations 掩码，参考模式标志转成 3 或 0 的 mode options。实测 rotation 输入 0、1、90 时 CGDisplayRotation 都返回 0°。SkyLight 的配置级 options 与每档 mode options 属于不同字段。 |
| 色彩与显示信息 | `CAWSManager` +0xf0c…+0xff0 中 EOTF 参数等于 1 的时序元数据为 Depth 12、EOTF 2，其他分支为 8、0。元数据无法证明实际传输位深。CoreDisplay 的 `displayInfoFromOptions` 会过滤嵌套键，包含 23 项的允许列表。测试写入制造年份、周次后描述符能读回，系统信息仍为零。不能通过该字典任意设置 SL 配置。 |
