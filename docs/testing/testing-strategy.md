# 测试策略

仓库的 Xcode 构建、UI 测试和完整回归入口不接受 `XCODE_XCCONFIG_FILE`。运行前需移除该环境变量；入口会在构建或复用成功证据前拒绝它，避免外部配置与已验证产物不一致。

## 本机候选验收

日常开发按改动选择[本地验证](#本地验证)。准备发布时，在解锁的本机图形会话执行以下两条命令。第一条只读版本历史，第二条重新固定当前输入并执行验收。

```bash
scripts/dev/accept_candidate.sh --plan-only
scripts/dev/accept_candidate.sh --destination "platform=macOS,arch=$(uname -m)"
```

- `--base` 只接受已核实的更早公开正式发布标签或对应提交。自动起点为最近的严格祖先，排除目标及其同提交别名。读取失败、历史不明确时保留原因并扩大到全部专项。计划包含中间提交、重命名两端和未提交文件。
- 性能参考通过 `--media-reference <祖先提交>` 单独选择，不改变发布差异范围。计划会说明有无可用摘要。首次无可比参考时执行单轮采样并保留缺项。进入媒体对照前才锁定并复核参考。参考目录占用、摘要变化或验签失败时，保留缺项并跳过本次对照，其他独立旅程和原生检查照常执行。配对验收的参考段写入 `media.json.partial`，仅供诊断。正式 `media.json` 中的 `media_sessions` 分段记录进入、观测、结果和清理，缺少终态或任一段清理未证实即停止后续桌面操作。详见[媒体对照](display-quality-benchmark.md#候选验收中的媒体对照)。
- 仅补验签名旅程时，使用 `scripts/dev/accept_candidate.sh --stage sharing`。可选 `single`、`dual`、`sharing`、`media`、`native`。若所有桌面旅程均未运行，可选 `desktop`，按风险带上媒体与原生检查。补验先按当前源码与工具链核对[配置保护、身份和清理用例](../../scripts/lib/verification.mjs)（`configuration` 和 `safeguards`）。已有通过记录且原结果散列一致时直接复用，缺证时仅运行这两组 Swift 用例。每段实机检查启动前复核相关失败，未解决时停止后续桌面操作。补验仍核验签名、输入与桌面锁，报告单列 `supplemental`，整轮 `local` 保留未完成。
- 默认结果在 `.ai-tmp/candidate/runs/run.*/`。`--out-dir` 改变候选输出根目录。先看 `plan.json`、`report.md`，再查 `report.json` 和 `results.json` 的执行身份、缺项、首次失败、复用阶段和清理结论。`.ai-tmp/test-evidence/candidate/` 关联同输入尝试。断言失败、进入后失败、原因未知均保留，简单重跑不能消除。UI 执行中断会阻止复用覆盖同一选择器的旧结果，已确认仍在等待桌面锁时取消可补验。Node TAP 或 Go JSON 截断时保留对应语言的失败范围，不影响独立 Swift 检查。采用回归结果和生成最终报告时均核对同输入下新出现的单测和 UI 失败。签名输出、覆盖率及原生会话的前置锁占用记录为受阻，释放后可定向补验。比较条件不兼容仅关联到该参考版本及其源码与应用散列，性能退化和清理失败仍需处理。图形权限或观看前路由受阻时保留首因，确认清理后可补验对应阶段。
- 发版前执行一次完整回归。Swift 单测同时采集覆盖率，四个并发与生命周期场景各执行一次，Go 测试直接启用竞态检测。完整 UI、arm64 Release、格式实验、签名验收和命中的风险专项各执行一次。检查[必测行为](../../scripts/lib/verification.mjs)和实际身份。Swift 同名用例按模块、套件和方法区分，关键参数组拆成具名方法。普通方法由框架发现。浏览器读 TAP，Go 读包与用例终态，UI 读 xcresult。媒体风险命中时，同次 Swift 测试会启用编码硬件套件并逐项核对[硬件方法清单](../../scripts/lib/verification.mjs#L81)。其他范围单列可选跳过。手动定位可用 `VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 scripts/ci/unit.sh --filter ScreenEncoderHardwareTests` 补验。
- 确保 Xcode 自动化环境、验收工具辅助功能、签名副本录屏和 Safari 远程自动化已经可用。脚本不授予权限。每次重新验证签名、路径、散列、启动身份及本轮请求。核心验收在一台 Mac mini 上分三段，首启核对并入单屏试用及重启，随后测试双屏菜单与启停、同机观看和撤销，共启动四次签名应用。两路同时播放时撤销 A，要求 A 的播放器移除视频流、旧地址返回 404，B 仍能取得新阶段的递增帧。第二路并发验证使用独立的 Chrome 进程。预览关闭及观看断开后分别生成新标记，接收端必须观测到递增帧。没有权限或画面证据时保留缺项。浏览器凭证和画面不写入汇总。
- 先在独立 Safari 会话读回合成画布，并执行观看页的 `receiverCodecPreferences`。只在 Safari 明确未声明 H.265 Main Level 6 时，改用本机 `/Applications/Google Chrome.app` 的独立隐私会话验证播放。校验浏览器签名与进程，只通过子进程管道控制临时页面，使用独立目录，退出后清理。报告保留 Safari 播放缺口、实际接收端与版本。权限不足、未知超时、页面失败或无新帧均不切换浏览器。两轮性能样本使用不同浏览器或版本时不可比较。
- Safari 明确拒绝远程自动化时，仍检查签名副本的合成画面预览、两路共享的 200、撤销后的 404、存活地址的 200 和监听端口释放。报告保留真实观看与新帧验证缺口。当旧会话在采集或观看开始前明确受权限或网络路由阻塞且清理成功，才允许新会话用实际采集、画布和接收端读回来补齐。授权后出现的断言失败、清理失败和未知原因不能用重跑覆盖。
- 双屏验收工具会短暂显示自己的短菜单，让小屏幕有空间显示状态项。系统托管的状态项在两次辅助功能命中检查、进程身份及鼠标按键状态核对后才点击，随后通过窗口中的控件身份及系统屏幕状态确认结果。合成标记只允许系统签名的 WindowServer 在菜单栏顶角绘制遮罩，遮挡内容区域的窗口会停止检查。
- 使用 `.ui-app` 与 `.acceptance` 独立身份、本轮目录与端口。只清理本轮进程、临时屏、观看会话和数据。每步复查原配置文件内容（包括原本缺失）、在线屏幕数量、主屏身份。清理异常时停止后续桌面操作。日常应用可以共存，不恢复共享、预览、窗口、焦点或观看连接。不得安装、覆盖或升级应用。
- 外接屏、真实插拔、镜像和危险的末屏操作使用受控模拟。无头 Mac 与 GitHub 托管 runner 不依赖实体显示器。原生和可选模式均遵守 1× 下限。实体设备与跨设备观看另列，不能从模拟或回环推断。

## 分层

| 层级 | 覆盖内容 | 入口 |
| --- | --- | --- |
| 静态门禁 | Shell、workflow、格式、lint、工程结构和项目静态约束 | `scripts/ci/static.sh` |
| 单元与集成测试 | SwiftPM、浏览器 JavaScript、Go relay | `scripts/ci/unit.sh` |
| Xcode build | App target、资源、工程配置和编译诊断 | `scripts/ci/xcode.sh --action build` |
| UI smoke | 按职责组织关键用户旅程，用实测耗时和启动次数控制成本 | `scripts/ci/ui_smoke.sh` |
| 完整回归 | 静态、单元、Debug build、UI、Go 竞态和 arm64 release smoke | `scripts/ci/full_regression.sh --destination "platform=macOS,arch=$(uname -m)"` |

Xcode 的 `VoidDisplay` scheme 用于 App build 和 run。UI test 必须通过 `scripts/ci/ui_smoke.sh` 或 `scripts/ci/xcode.sh` 启动，以便 wrapper 在完整 `xcodebuild` 生命周期持有本用户的 UI session lock。Scheme 会拒绝没有 wrapper token 的 Cmd-U。完整单元与集成测试入口仍是 `scripts/ci/unit.sh`。

仅在排查具体并发或生命周期问题时手动使用 `scripts/ci/stability.sh --iterations <次数>`，次数按问题选择，范围 1–100。首轮构建并发现测试，后续轮次使用同一次构建，每轮重新执行并独立核对结果。该入口没有默认次数，日常验证、候选及 CI 都不会调用。每个业务用例内部仍按契约验证多次事件、回收和资源上限。

## 测试设计

默认自动化测试应满足以下约束：

- 断言行为、状态转换、输出或用户可观察结果。
- 使用可控 provider、fake、fixture 和临时目录隔离系统状态。
- 不依赖真实局域网、真实桌面内容、人工点击系统弹窗或固定端口。
- 不新增只有渲染或启动、没有行为断言的弱测试。
- 同一契约优先在最接近所有权的层级验证，避免在多个 target 重复覆盖实现细节。

本地 SwiftPM 在独立进程组运行，构建上限 20 分钟，观察到构建完成或测试开始后，执行上限 5 分钟。超时保留日志并终止整组。普通方法的首次断言失败按方法身份关联，不受硬件套件开关、筛选器顺序或覆盖率模式影响。已进入测试但没有完整方法结果时，保留原筛选范围，后续运行或复用检查点时按实际方法求交。完整回归、覆盖率摘要及覆盖率报告必须与选中单测的运行 ID 和导出 SHA-256 一致。

并发测试以事件门、可观测状态和手动时钟决定操作顺序。先确认调用已进入，再发起并发请求，最后释放原操作并核实终态。超时须有截止时间、最后状态和实际耗时。失败和取消要解开所有等待，保留首个错误。不要用固定延迟、反复让出执行权或短暂静默证明调用没有发生。

Consumer 生命周期回归需要覆盖重复 attach/detach 后 lease、等待者与采集需求回到空状态，以及快照大小随历史轮数保持有界。使用可控异步挂起点验证启动、重试、重建期间关闭，重复关闭、等待取消和旧实例结果迟到；终态通知必须在 lease 移除前完成。失败排序测试需要交错事务、采集与独立 consumer 的失败，反转显示器排序，并确认取消、过期及重复通知不改变最近失败。

### 浏览器与 Go 用例完整性

完整单测和候选验收使用同一份[独立用例清单](../../scripts/lib/integration-tests.json)。Go 竞态重复验证也核对其中的包、测试和具名子用例。浏览器使用 TAP 顶层标题作为全局唯一身份。一个用例中的参数组合应在用例内单独核对。遗漏、重复、未登记、失败和跳过均不能通过。Swift 过滤执行不要求这两类结果。

新增、合并、删除或改名时，从已核对完整选择范围的单次运行日志生成清单草稿。只需浏览器和 Go 两份日志，可复用已有结果。使用实际输出目录设置 `OUT_DIR`。核对差异与测试源码，确认删除的行为有对应替代后，把审阅过的清单和测试一起更新。CI 不会自动更新清单。

```bash
mkdir -p .ai-tmp/inventory
node scripts/lib/test_results.mjs --integration-inventory \
  "$OUT_DIR/javascript-test.log" "$OUT_DIR/go-test.log" > .ai-tmp/inventory/proposed.json
diff -u scripts/lib/integration-tests.json .ai-tmp/inventory/proposed.json
```

过滤器契约检查在一次脚本调用内创建私有 Swift 包。覆盖率构建与普通构建分别执行。普通构建成功且独立发现测试后，后续选择器只复用该包的可执行文件和发现清单，每次都重新执行用例、解析结果并检查首次失败。该复用范围不跨脚本调用，也不适用于产品测试。

### 时序与状态探索

完整单元门禁默认执行下表的五项日常探索。每项有独立的测试标识和路径计数断言。四个 Swift 方法列入[必测行为](../../scripts/lib/verification.mjs)，浏览器重连列入 [TAP 清单](../../scripts/lib/integration-tests.json)。运行失败、漏跑、跳过或重复报告都会阻断门禁。路径数和测试方法数分开统计。

按需执行以下命令。前两条只运行 Swift 方法，第三条只运行浏览器重连。常规 CI 无需追加这些命令。

```bash
scripts/ci/unit.sh --filter StateExploration
scripts/ci/unit.sh --filter StateExploration --exhaustive-states
timeout -k 1 11 node --test --test-isolation=none --test-timeout=10000 Tests/BrowserRuntimeTests/reconnectStateExploration.test.js
```

| 测试 | 日常 | 完整枚举 | 校验内容 |
|---|---:|---:|---|
| [编码队列](../../Tests/VoidDisplaySharingTests/Web/FrameQueueStateExploration.swift) | 70,720 + 2 | 70,720 + 2 | 容量 1 和 2 分别覆盖 9,280 与 61,440 条四帧路径，核对关键帧传递、待提交帧替换、回调乱序和完成计数。每种容量另查一次会话边界，覆盖输入失败后保留关键帧请求、回调拒绝计数、停止时释放和重启后旧回调隔离。 |
| [浏览器重连](../../Tests/BrowserRuntimeTests/reconnectStateExploration.test.js) | 192 | 192 | 交错断连来源、两次请求的结果和返回顺序、停止时点。核对迟到响应、重试按钮和手动重试后的初始延迟。连接测试另查连续失败时的退避和恢复播放后的重置，直接读取模拟定时器的延迟。 |
| [显示器生命周期](../../Tests/VoidDisplayVirtualDisplayTests/DisplayLifecycleStateExploration.swift) | 20 | 80 | 五种停止方式、旧回调的四个到达时点、四种创建结果。日常覆盖任意两维的全部组合。检查释放句柄前的清理顺序、创建期间的序列号保留，以及更换序列号后新旧回调和另一台显示器的隔离。 |
| [共享会话](../../Tests/VoidDisplaySharingTests/Services/SharingSessionStateExploration.swift) | 91 | 720 | 六种事件均可先到。逐步核对并列序号、关闭后的迟到事件、跨会话重连、不同目标的统计和订阅通知。另查 512 条关闭记录的淘汰边界、取消订阅和重置。 |
| [异常恢复](../../Tests/VoidDisplayRuntimeTests/HostRecoveryStateExploration.swift) | 16 | 105 | [重建事务套件](../../Tests/VoidDisplayRuntimeTests/DisplayRuntimeRebuildTransactionTests.swift)串行执行恢复用例。主机与主屏共有 15 种可达组合。日常直接检查 10 条无消费者的回滚路径，另走 6 条带租约的完整事务，包括主机与两类租约同时恢复失败，以及主屏无法恢复时预览成功、共享失败。完整枚举将 15 种组合分别与 7 种消费者状态交叉，全部走重建事务，逐项核对主屏结果、失败阶段和原因、显示器身份、租约状态及补偿结果。 |

共享会话日常顺序离线选取。原会话只接受关闭前序号严格递增的事件，新会话独立计序。将每种排列中过期、重复和关闭后被忽略的事件去掉，720 种排列得到 38 种不同的已接受事件序列。日常样本覆盖这 38 种序列、全部 120 种相邻三事件组合和原先以 `offerReceived` 开头的样本里的 180 种相邻四事件组合。执行时仍逐步检查被忽略的事件。修改事件或序号规则后需重新对照完整枚举选样。

编码队列的日常探索复用相同状态的后续路径。缓存键同时包含完整队列值、独立预期状态和未来的关键帧请求，只有值相等才可复用。完整枚举关闭缓存并逐条重放。其余三项 Swift 探索在完整枚举中扩大输入范围。单元摘要的 `exhaustive_states` 记录深度，`scope_key` 随深度变化，日常重跑无法清除完整枚举的失败。

浏览器套件共用一个 Node 进程。每次载入脚本使用独立命名空间，退出时清理模块缓存并还原全局对象。用例超时为 10 秒。同步阻塞会使 Node 的计时器失效，因此外部 `timeout` 在 11 秒时终止进程，再过 1 秒仍未退出则强制结束。重连探索使用替身控制请求、套接字和时间。保留独立的真实套接字测试和实机验收。

比较成本时，在相同执行机上用正反顺序交错运行原有测试、另起进程和同进程三组。核对发现清单、实际执行标识、断言状态和可选硬件跳过。编码队列和共享会话共用一个测试包，需分别测量并核对两项同开时的开销。分开报告空构建、热运行、排队和故障重放。保留慢样本以及其他进程负载，按完整命令统计耗时、累计 CPU 与进程树峰值。

### 预览窗口释放与共享连续性

自动化用[窗口寿命测试](../../Tests/VoidDisplayCaptureTests/Rendering/CapturePreviewWindowLifetimeTests.swift)检查窗口和协调器释放，用[渲染器测试](../../Tests/VoidDisplayCaptureTests/Rendering/ZeroCopyPreviewRendererTests.swift)检查图层宿主关闭后的对象释放。两者均不需要录屏授权。

1. 在独立进程完成视觉检查，再重启签名应用测量对象寿命。只从主窗口开闭预览，避免工具选中、读取或截图预览窗口，以免测量工具延长视图寿命。
2. 仅在手动排查泄漏时，按复现需要开闭预览。每次通过诊断确认收到有效帧，关闭后核对会话与租约归零。分批检查堆快照中的窗口、协调器、图层和渲染器。若有残留，先用纯 AppKit 窗口排除工具干扰，再追踪强引用。单次对象计数或 RSS 变化不足以判定泄漏。
3. 单独验证共享期间开闭预览。保持同一接收页播放动态计数画面，确认关闭预览后共享租约仍在，接收端继续解码、呈现并更新计数。若出现黑屏，同时保留源端采集、编码和接收端统计。页面重连、物理断网和停用显示器分别记录。

### 显示质量与编码性能

本机性能对照固定源码指纹、构建配置、浏览器版本、显示源、性能模式与合成画面。基线与候选各测一次，各预热 30 秒并采样 90 秒，比较进程 CPU、RSS 和观看端分辨率、帧率、码率、掉帧及帧内时间标记延迟。必须先验证原始样本落盘和时间标记有效性；缺失或失效的样本不能计为通过。帧率下降超过 5%，或 CPU、RSS、延迟上升超过 10% 时，先查明可重复退化。本轮临时显示器与共享资源在验收后释放，结论限定为所测本机回环场景。

先测基线，再测候选。分别记录实际启动的签名应用路径、二进制哈希与对应源码；测旧构建时不能用当前工作区指纹代替其构建来源。资源采样需覆盖预热结束后的完整测量窗口，核对首尾时间；采样缺段的轮次只保留为诊断资料。验收副本启动参数统一请求 automatic，记录低电量模式及远控客户端类别。客户端进程不代表活跃会话。无法确认的外部编码与远控活动记为 unknown，结论限于可观测条件，不据此宣称等负载性能收益。

帧率调查同时核对原生显示模式、动态画面的实际呈现、有效采集帧、编码帧和浏览器解码帧。定时器或绘制回调执行 60 次不能证明显示源每秒呈现 60 个不同画面；基准优先使用随显示刷新提交的 Metal 动态画面，并验证帧内标记持续更新。采集 idle 回调不计作新帧。区分网络 RTT、帧组装与接收缓冲、解码和呈现等待，不能将 RTT 直接与画面端到端延迟比较。

Relay 低延迟播放回归覆盖真实 SDP offer/answer 协商、每个 viewer 的扩展 ID、未协商时省略扩展、`0/0 ms` 线上载荷，以及 publisher 原包与媒体时间戳不变。调整播放策略后需实际读取浏览器 WebRTC 统计和同帧时间标记，分别检查接收缓冲、解码后呈现等待及实际呈现帧数；WebRTC 的解码丢帧不能替代 video 元素的呈现丢帧统计。更小的合成队列仍须通过整链路实测，不能仅凭上游参数含义认定延迟会降低。

编码配置回归须检查原生工厂的实际能力、relay SDP 与浏览器统计共同指向 H.265，按 SDR 和 HDR 分别验证 HEVC Main 与 Main 10、Level 6、SRST 和对应 RTX。覆盖关键帧 VPS、SPS、PPS 与每个 NAL 的 Annex B 转换，以及不支持所需 profile、tier、level 时的明确提示；默认 SDK 编解码器列表不代表应用注入编码器后的实际发送能力。真实签名应用验收核对 VideoToolbox、硬件编码标记、4K 与 3840×2400 HiDPI 首帧，持续采样确认没有编码 CPU 限速，并检查节能缩放与重连；只验证 SDP 中的编码名称不足以证明能够按源分辨率和帧率出画面。

等级边界回归同时检查每帧像素、每秒样本和最终码率预算，包含 8192×8192 自定义源、较高刷新率及编码尺寸填充。4222×4222@60 的可见像素处于 Level 6 上限内，但 VideoToolbox 填充后需要 Level 6.1；硬件探针须读取真实 VPS/SPS 或 hvcC 等级，确认缩放后的码流不高于 SDP 声明。观看端低等级、不同 profile 或 tier、缺省等级、混合能力及 RTX 关联均需回归，relay 不得仅凭 H.265 名称接受不满足约束的 offer。

使用真实硬件参数集回归 Main tier 与 Level 6 声明转换，验证防竞争字节往返、PPS 与图像载荷不变、带内参数集同样处理，以及超等级或不同 profile、时间层被拒绝。签名应用验收直接读取浏览器接收的 VPS/SPS，要求 profile=1、tier=0、level=180 与 SDP 一致，不能以浏览器成功解码推断码流声明合规。硬件编码器的软平均码率不足以证明 Main tier 上限，必须保留 60 Mbps 的 DataRateLimits 硬限制。

硬件编码队列验收需要主动制造繁忙状态，核对在途帧上限、被丢弃输入携带的关键帧请求在恢复后仍被执行，以及释放后待处理记录归零。像素缓冲所有权和降分辨率路径必须在真实硬件上验证。独立编码探针只用于定位编码耗时，不能替代含采集与观看端的整链路比较；不同编码格式的耗时和码率也不能直接解释为等画质优劣。

帧内时间标记测量必须明确终点。定时读取视频得到的帧年龄包含读取时机偏差，仅作为诊断指标；评估浏览器预计呈现延迟时，冻结读取帧并核对其 RTP 时间戳与回调元数据属于同一帧，使用 `performance.timeOrigin + expectedDisplayTime - sourceTimestamp`，单独记录读取耗时，及时释放冻结帧。跨设备测量还需校准时钟。记录有效样本、帧身份重试、丢帧和原始超阈值结果；修正仪器后按相同条件核对修改前后的结果，并用受控实验验证偏差来源。浏览器预计呈现时间不等于屏幕实际发光时间，报告必须保留该限制。

拆分原生阶段时用帧内标记关联采集、编码与观看端。WebRTC 可平移采集时间戳并随机化 RTP 起点，不能直接按原始时间戳连接两端记录；先验证同一连接内的对应关系，再统计同帧阶段耗时。画面生成至采集回调之间还包含源画面的 GPU 提交与呈现，不能全部计作采集开销。合成图案的重建误差包含颜色转换、边缘采样及压缩损失，单次 RGB PSNR 不足以证明两种编码达到相同画质。

### 界面测试

UI smoke 复用 [SmokeTestHelpers.swift](../../UITests/VoidDisplayUITests/Smoke/SmokeTestHelpers.swift)。通过启动参数 `-sharing.preferredPort <port>` 注入共享端口，避免直接写入硬编码的偏好设置域。

UI 用例按用户旅程组织，分为 Home、VirtualDisplay、Preview、Diagnostics、MenuBar 和 Settings。独立前置条件保留独立启动；同一前置状态下的连续操作合并，并用 `performSmokeStep` 标记阶段。预览和设置使用真实窗口、控制器及运行时，模拟边界放在采集与系统 provider。纯文本映射、状态转换、按钮可用性和组件固有尺寸在 Swift 单元测试中验证；UI 层只保留真实窗口、布局、点击结果和关键辅助功能路径。UI 测试禁止使用 `.typeKey`、`.typeText`、`XCUIKeyboardKey`、`CGEvent` 或 System Events 合成键盘输入，空导出后检查错误与输入框同时可见可操作。

## 本地验证

显示画质、编码槽位对照与分阶段指标的可执行入口见[显示质量与编码延迟基准](./display-quality-benchmark.md)。其合成硬件结果与真实采集/跨设备验收分开报告。

日常按改动选择下面的定向命令。`validate.sh --ui-selector` 只构建并运行指定 UI 旅程，不启动静态、SwiftPM、JavaScript 或 Go 套件。无参数和 `--skip-ui-smoke` 是明确要求综合验证时使用的入口，均包含完整单测，无参数还包含 Home 核心旅程。不要在候选之前顺序叠加这些命令。

```bash
scripts/dev/validate.sh
scripts/dev/validate.sh --skip-ui-smoke
scripts/dev/validate.sh --ui-selector 'VoidDisplayUITests/VirtualDisplaySmokeTests/testCreateEditAndRebuildJourney'
```

小范围改动使用最窄的相关门禁：

```bash
scripts/ci/unit.sh --filter '<test-filter>'
scripts/ci/xcode.sh --action build --configuration Debug \
  --destination "platform=macOS,arch=$(uname -m)"
scripts/ci/ui_smoke.sh \
  --only-testing '<test-identifier>' \
  --destination "platform=macOS,arch=$(uname -m)"
```

`unit.sh --filter` 只运行匹配的 Swift 测试，跳过浏览器和 Go 套件。可以重复传入 `--filter`，也可以写 `'FirstTests|SecondSuite'`。以 `Tests` 或 `Suite` 结尾的单个名称和名称列表按模块名或套件名匹配，避免同一 Swift 文件里的其他测试被误选。方法路径和其他正则按原表达式匹配。每个 `--filter` 都要命中用例，执行结果按完整身份与独立发现清单核对。`--only-testing` 用于 Xcode/UI 入口。

SwiftPM 只在确认 `Tests/` 中没有 XCTest 引用时关闭额外的 XCTest 运行器，执行和发现使用同一设置。普通测试发现复用构建阶段的环境，只有采集覆盖率时才为发现进程隔离原始覆盖率文件。独立的 Xcode UI 自动化仍使用 XCTest。CI 的 `unit.sh --qualify-results` 用独立测试包并行校验同名方法、参数化失败和跳过状态，任一校验失败都会阻止通过。

[结果校验包](../../scripts/ci/fixtures/result-identity/Package.swift)用两个模块定义相同方法名。SwiftPM 在 `.build/result-identity` 中单任务增量编译该包，与产品构建目录分开。每次仍执行两组用例，独立检查成功、跳过、参数化失败三种结果。只有编译产物可复用，xUnit 文件每次在私有临时目录重新生成。检查冷构建时单独记录编译成本，对比试点增量时固定同一份已构建产物，并分别记录校验包、Swift 测试和发现阶段的时间。

测量耗时时分别记录命令总耗时、编译耗时和用例耗时。用同一选择器、相同工具链和相同构建缓存状态比较，并核对 `test-results.json` 中的身份及跳过项。网络超时测试使用手动时钟推进到期限前后，端口占用测试记录重试间隔，两者都保留真实的本地套接字。

构建使用 Xcode 27.2 和 Swift 6.4，Swift 语言模式为 6。每个必需的本地门禁均须零编译错误、零编译警告。修改产品文字后同步多语言资源，检查源语言与译文的插值参数。每次调整断言都要保留原有行为契约，对应产品契约改变时应明确新的可观察结果。

### 显示业务回归

固定对照使用 13 英寸独立屏 R13 作为主屏，A、B 为两块同规格的 14 英寸独立屏，R27 为另存且停用的 27 英寸独立屏配置，P27 为临时直连的 27 英寸物理副屏。以下场景按风险选择定向测试，真实硬件和客户端观察另行记录。

| 场景 | 操作和必须核实的结果 |
| --- | --- |
| S1–S3 身份与偏好 | 重建 A 后让旧终止回调迟到，核实 A 的新代次和 B 的原实例仍在线。B 运行时关闭登录恢复，R27 停用时开启恢复，主窗口和菜单栏仍按实际状态操作。交叉验证立即启用与登录恢复四种组合，重开临时仓库并注入单屏启动失败，其他配置仍继续恢复。 |
| S4–S5 写入边界 | 仅保存时运行规格不变，过期草稿与保存后被覆盖的版本均不能误应用。分别注入应用失败、写回失败和恢复失败，核对持久值与活动模式。文件缺失时为空，不支持的格式保留原字节，写入失败不发布成功状态。试用中复制真实配置文件，另开仓库模拟进程中断，核对重启恢复的模式、其他屏修改、列表顺序和主屏。确认落盘失败、撤销落盘失败、恢复写入失败分开验证。 |
| P1–P3 主屏和排列 | 在非水平布局中重排列表，核实未写主屏及坐标。明确指定 B 后，分别模拟系统拒绝、读回偏差、偏好写入失败。核对原布局、实际主屏与保存偏好。停用、重建、改选、重新启用、删除首选分别验证替代输出、新意图和引用清理。 |
| P4 直连副屏 | 模拟接入 P27，开启增强后拔线。核对 R13 主屏、A 和 B 实例保持，R27 未启用，未自动开启共享。 |
| T1–T3 安全确认 | 无头双屏并发停用以及停用与删除交错时保留末屏确认。配套屏不算独立安全输出。分别模拟宿主尚存但系统已经离线、不活动、镜像从属、身份未知或未读回模式，停用和删除均须保护末屏。保留可用双屏无需确认的对照。确认前换宿主，旧决定失效。用可控时钟交错确认、超时、关窗与回退期间的新请求，核实只有一个终态，冲突操作等到恢复读回。 |
| T4–T6 异常恢复 | 配套屏创建中拔线，重连时改变或复用显示 ID，迟到宿主应释放。身份不唯一时不套用偏好。注入关闭增强和缩放还原失败，核对真实状态及恢复提示。手动解除镜像、换源和同编号换设备后检查重新增强、停用、预览和共享。首选主屏恢复被拒时，核对实际主屏、终态、补偿及原始失败原因。退出期间不提交未确认值，诊断能关联操作与补偿且不含画面或原始凭证。 |
| U1–U3 共享入口 | Studio、紧凑列表、菜单栏的等价动作指向同一目标与业务结果。重试、设主屏或结束一路共享均保护其他屏，旧链接失效。拒绝录屏权限不影响建屏增强，授权期间换屏后不重放旧请求。 |
| U4–U6 界面与并发 | 试用期间替换视图或刷新数据，确认继续，预览和共享不重启，开窗与复制不重复。离线数据、主题切换、窄窗、中英文与键盘可达性分开检查。启屏失败不启动监听，最后一路停止与新请求交错时不关闭新会话。 |
| M1–M2 适配与模式 | 对比同英寸不同宽高比、横竖屏、未知尺寸和精确手动输入。分别核实工作区、渲染像素与面板像素。切已注册档和原地更新均检查宿主身份、实际模式与刷新率。 |
| M3–M4 重建影响 | 重建 A 时让 B 持有预览或共享，核对 B 的宿主和会话。更换主屏宿主时记录预检依据、受影响配置和实际暂停范围。向目标注入重建和补偿失败，核对未受影响的其他实例仍在线且不重建，保留逐屏结果。使用同一签名宿主从一致拓扑分别测改名和扩大容量，对照主屏离线、归位及同伴的模式与进程。 |
| M5 远程观看 | 在无头 Mac mini 上核实单屏、三屏与不同客户端交替访问。主机输出、客户端实际映射和观看体验分别留证。 |

定向测试入口按上述五组风险排列。检查日志中的实际 suite 和用例，特别是多个筛选条件组合时。筛选结果只覆盖命中的部分。

```bash
scripts/ci/unit.sh --filter 'VirtualDisplayConfigManagerTests|VirtualDisplayConfigRepositoryTests|VirtualDisplayAndResolutionTests|VirtualDisplayRuntimeTrackerTests|VirtualDisplayOrchestratorLightTests|DisplayRuntimeStartupRestoreTests|DisplayRuntimeEditRebuildTransactionTests|DisplayWorkspaceDraftTests|DisplayEditPersistenceTests|EditPersistenceTests'
scripts/ci/unit.sh --filter 'MainDisplayPolicyResolverTests|DisplayRuntimePrimaryTests|StudioPrimaryDisplayTests|DisplayTopologyTests|TopologyHealthEvaluatorTests'
scripts/ci/unit.sh --filter 'DisplayRuntimeQueueTests|DisplayRuntimeRemovalTests|DisplayRuntimeRemovalReadbackTests|DisplayRuntimeRemovalRecoveryTests|DisplayRuntimeSafetyNetTests|DisplayRuntimeLifecycleTransactionTests|DisplayRuntimeCreateDeleteTransactionTests|ExternalHiDPICompanionTests|DisplayRuntimeEnhancementSessionTests|DisplayChangeIntegrationTests'
scripts/ci/unit.sh --filter 'DisplayThemeTests|InMemoryDisplaySourceTests|StudioReplacementTests|StudioDisplayChangeTests|MenuBarQuickActionsTests|DisplayWorkspaceLifecycleTests|DisplayWorkspaceMediaTests|SharingControllerTests|CaptureSharingIsolationTests'
scripts/ci/unit.sh --filter 'ViewingTargetTests|DisplayModePolicyTests|VirtualDisplayModeSelectionTests|ManagedDisplayReadbackTests|VirtualDisplayProcessTests|DisplayRebuildCoordinatorTests|DisplayRuntimeUpdatePlanTests|DisplayRuntimeRebuildTransactionTests|DisplayRuntimeAdapterTests'
```

停用与删除的最小检查命令由 `verification.mjs` 中的 `removalSuites` 生成，静态检查核对文档与清单。

```bash
scripts/ci/unit.sh --filter 'DisplayRuntimeRemovalTests' --filter 'DisplayRuntimeRemovalReadbackTests' --filter 'DisplayRuntimeRemovalRecoveryTests'
```

UI 变化期间从下表选受影响的 `--only-testing`，每项加 `VoidDisplayUITests/` 前缀。测试程序通过隔离数据和授权提供方演练行为，不能据此推断系统真实授权、屏幕排列或远程画面。

| 验证路径 | 选择器 |
| --- | --- |
| 主窗口选择与重扫、窄窗权限恢复 | `HomeSmokeTests/testHomeCoreJourney`、`HomeSmokeTests/testScreenRecordingRecoveryActionsFitAtNarrowWindowSize` |
| 已运行且为主屏时双向拖动，排序不改变主屏和启停 | `VirtualDisplaySmokeTests/testReorderDoesNotChangePrimaryOrRunningState` |
| 创建并启用、目标规格、编辑保存、应用和试用，末屏取消 | `VirtualDisplaySmokeTests/testCreateEditAndRebuildJourney`、`VirtualDisplaySmokeTests/testLastOutputWarningCancelsWithoutDisablingDisplay` |
| 菜单栏、预览恢复、诊断证据 | `MenuBarQuickActionsSmokeTests/testPanelActions`、`PreviewSmokeTests/testPreviewRecoveryRetryRestoresCapture`、`DiagnosticsSmokeTests/testDiagnosticsEvidenceJourney` |
| 预览关闭、设置转诊断后关闭设置窗口 | `PreviewSmokeTests/testPreviewRecoveryCloseReleasesWindowState`、`FeedbackSettingsTests/testSettingsOpensDiagnosticsAndClosesSettingsWindow` |

排序旅程单独启动，用固定身份的两块运行屏设置主屏和交换位置，避免受到创建、编辑或停用用例的配置变化影响。窄窗用例先确认 720 点起始宽度，按本次 UI 启动的隔离标识通知 AppKit 将同一个窗口收窄到 580 点。XCTest 独立读回窗口尺寸，再核对权限按钮的中文标题、边界与可操作性。该用例覆盖真实窗口的布局变化，不依赖跨窗口的鼠标拖动。

源码稳定后执行一次完整 UI 目标。若完整目标暴露某个失败用例，先修复并单独复测该选择器，定向通过后再跑完整目标。下面的写法可直接用于本机架构。

```bash
scripts/ci/ui_smoke.sh --only-testing 'VoidDisplayUITests' --destination "platform=macOS,arch=$(uname -m)"
```

### 构建复用与完整回归

源码指纹使用各文件内容的定长摘要、路径、类型和可执行位，不包含提交哈希；二进制内容中的分隔符不会改变文件记录边界。Xcode 指纹纳入共用端口分配器，排除文档、其他单元测试和 workflow。产品源码、UI 测试、资源、依赖与构建脚本变化会使构建失效。提交相同文件或只改文档不会导致 UI 重建。完整回归中的单测排除 UI 测试和文档，Release 排除两类测试和文档。UI 与预构建共用 Xcode 指纹。静态规则通过 `scripts/ci/static.sh` 执行，脚本契约夹具另加 `--contracts`。

`validate.sh`、`full_regression.sh` 和 `ui_smoke.sh` 共用受管构建缓存。前置阶段调用 `ui_smoke.sh --build-only`，先检查完整证据，再校验或构建产物，随后直接复用。

DerivedData 按仓库、工具链、目的架构和配置保留，源码改变后仍使用 Xcode 增量编译；产物清单必须与当前源码匹配才可跳过构建。完整测试证据额外区分 macOS 版本。

`ui_smoke.sh` 默认按源码指纹、Xcode 版本、目标架构和配置复用 `build-for-testing` 产物，定向 selector 每次执行 `test-without-building`。完整 `VoidDisplayUITests` 通过后会复用有效结果；`--rerun` 强制重新执行，`--rebuild` 同时重建受管测试产物。相同源码和 selector 已在运行时会立即拒绝；共享同一构建键的其他 selector 通过生命周期锁串行执行完整性校验、重建、构建和测试，任何运行中的 selector 都不会被并发 `--rebuild` 删除测试产物。

每次运行的构建日志及测试结果写入独立的 `OUT_DIR/runs/<run_signature>/invocation.*/`，顶层 `ui-smoke-summary.json` 保留本次入口汇总。使用同一 `OUT_DIR` 的入口串行写入，定向运行和预构建不会覆盖完整测试证据或删除正在发布的报告。取得构建生命周期锁后及发布通过证据前，均验证源码未变化；发生变化时记录 `source_changed` 并废弃结果。预构建失败同样写入顶层失败汇总，保留实际原因，并遵循 `--enforce-failure` 的退出语义。Xcode 尚未启动时，失败汇总的日志和结果路径为空，不计入历史运行的用例或启动次数。

根据改动所影响的调用方选择相关用例。仅在明确需要单独验证完整自动化且本机支持目标架构时，使用以下命令。发版前由候选入口调用它。

```bash
scripts/ci/full_regression.sh \
  --destination "platform=macOS,arch=$(uname -m)"
```

该入口先并行运行静态门禁、全部单元与集成测试和 `build-for-testing`，随后复用同一 DerivedData 串行执行 UI target。UI 完成后运行 arm64 release smoke。每个并行 lane 的完整输出保存在本次 `OUT_DIR/lanes`，最终 summary 记录前置、UI、后置和总耗时。Nightly core 使用 `--skip-ui-tests --skip-xcode-preflight --skip-release-smoke` 跳过已由独立 runner 承担的完整 UI target、Debug 预构建和双架构 Release dry run。完整命令选择规则见根目录 [AGENTS.md](../../AGENTS.md)。日常修改和失败修复仅验证受影响的旅程。

完整回归会在指定 `OUT_DIR` 写入 `full-regression-checkpoint.json`。同一源码指纹、目的架构、UI selector 下再次使用该目录时，已通过且产物仍完整的项目会直接复用。静态、单测、Xcode、UI 及 Release 各自核对输入和原始记录。即使选择器不同，已执行用例中的未解决失败也会阻止复用。替换同名 xcresult 或删除 xUnit、覆盖率原始数据或日志都会使对应记录失效。检查首因并修复后，可以从仍有效的阶段继续。强制诊断重跑使用 `--restart`。

### 本机并发边界

- 同一用户 GUI 会话只允许一个 XCUITest wrapper 运行。`xcode.sh` 在启动 `xcodebuild` 前获取 `DARWIN_USER_TEMP_DIR` 下跨工作树共享的 `lockf`，并在 `xcodebuild` 及其子进程完全退出后释放。`ui_smoke.sh` 的每次 attempt 委托给该入口。
- 自动化脚本最多等待活动 UI session 10 分钟。Xcode 中直接执行 Test 会提示使用脚本入口；直接执行 Run 时会非阻塞检查锁，若测试正在运行，会在终止 App 之前拒绝本次动作。
- UI 测试使用独立的应用标识 com.developerchen.voiddisplay.ui-app 和单实例锁。Scheme 的 Test 前置动作校验 wrapper 令牌与测试包标识，保留用户正在运行的 VoidDisplay 和虚拟屏宿主。
- [单元测试脚本](../../scripts/ci/unit.sh)通过一次 `swift test` 调用运行所选 Swift 测试。不同测试目标可能分别输出结果，统计时需要汇总各目标。完整门禁先运行 Go 测试，结束后再并行启动 SwiftPM、浏览器测试和可选的结果校验包。这一顺序避免 Go 链接器与 Swift 构建工具的内存峰值叠加。浏览器测试复用同一个 Node 进程，每次加载都重新创建运行时命名空间。第一阶段失败时仍执行 Swift 测试并汇总失败证据。Swift 定向测试跳过第一阶段。UI 运行期间不并发执行其他 Xcode 重任务。
- static lane 使用本次验证目录下独立的 `AI_TMP_DIR`。默认 artifact 目录包含进程 ID，避免多个 Agent 在同一秒启动时共享输出目录。

### 隐私权限敏感的真实应用验收

屏幕录制等 macOS 隐私权限会识别应用的代码签名身份。需要验证真实权限状态时，使用 Xcode Personal Team 自动管理的本机 `Apple Development` 身份构建验收副本：

```bash
scripts/dev/build_signed_runtime.sh
```

默认输出目录固定为 `.ai-tmp/signed-runtime/current`。只启动该目录下 `signed-runtime-summary.json` 中 `app_path` 指向的应用，验收入口在输出锁内检查 app 和宿主签名。只退出本轮副本，保留日常实例。需要保留每轮证据时，复制日志与摘要到本轮验收目录，继续从固定位置启动应用。显式指定 `--out-dir` 时，也应持续复用同一目录。

该流程只用于当前 Mac 上的开发验收，不进入 CI、Release 或公开分发。普通自动化测试继续使用隔离 provider，普通 Xcode 门禁继续关闭签名。固定位置与签名有助于稳定系统对应用身份的识别；录屏预检通过仍可能出现直接访问屏幕的额外系统确认，应分别记录预检状态、弹窗类型和用户选择，不得据此宣称所有系统确认已消除。

免费 Apple Account 提供的 Xcode Personal Team 足以完成该流程，不要求 Developer ID、付费会员或公证。缺少可用 `Apple Development` 身份时，应在 Xcode 的 Accounts 设置中恢复 Personal Team 开发身份并重新构建；不得改用未签名或 ad hoc 副本声称权限验收通过。开发身份更新后，macOS 可能要求重新授予屏幕录制权限。

### 虚拟显示能力目录与私有接口

运行 `swift run DisplayHostAcceptance --list-capabilities` 可查询代码入口。运行 `scripts/ci/unit.sh --filter 'VirtualDisplayCapabilityTests|VirtualDisplayHostSettingsTests|SkyLightDisplayTests'` 可检查声明、宿主序列化、CG 设置对象及系统 SkyLight 对象的字段读回。两条命令均不创建屏幕。[目录测试](../../Tests/VoidDisplayCapabilitiesTests/VirtualDisplayCapabilityTests.swift)只依赖共享类型，[SkyLight 测试](../../Tests/SkyLightPrivateTests/SkyLightDisplayTests.swift)另行导入 `SkyLightPrivate`。详见[接入级别与验证范围](virtual-display-capabilities.md)。

**禁止测试低于 100% 的虚拟屏缩放。** 内存模型、临时探针、自动化与人工验收均受此限制。下限检查只断言范围边界并验证 1×。SkyLight 的[分数倍率验收](virtual-display-capabilities.md#skylight-自定义倍率)由独立命令显式触发，会变更桌面布局。它不属于常规回归，也不在日常工作会话中运行。

### 原生显示模式与进程回收验收

`VirtualDisplayModeSelectionTests` 覆盖尺寸、HiDPI 和刷新率选择；`VirtualDisplayProcessTests` 使用无显示器副作用的子进程覆盖 EOF、提前退出、无效响应、超时、取消和管道断开，并用模式提供者替身验证正常/意外退出只恢复存活屏幕、保留用户所选模式、恢复先于终止通知。`VirtualDisplayRuntimeTrackerTests` 覆盖创建中的序列号占用、取消、reset、配置删除和 generation 竞争。

实际创建原生显示器前，先通过隔离和清理测试，再完成[开发签名构建](#隐私权限敏感的真实应用验收)。将本次构建的摘要交给验收脚本。使用默认目录时，运行以下命令。

```bash
scripts/dev/verify_display_host.sh .ai-tmp/signed-runtime/current/signed-runtime-summary.json
```

脚本默认在 `.ai-tmp/display-host-acceptance/` 下按次保存结果，具体读回要求见[能力目录](virtual-display-capabilities.md#复测入口)。

该验收创建序列号 `4000932`、`4000933` 的临时显示器。6 个宿主场景覆盖小尺寸普通模式、HiDPI、同序列号重复创建、59.94 Hz、120 Hz、进程终止和父进程退出，结果写入 `native-acceptance.json`。随后构建并运行 `DisplayHostAcceptance`，在 AppKit 事件循环中使用产品的 `CGVirtualDisplayRuntimeDriver`，启动同一签名 App 内的宿主。8 个双屏场景分别在 1080p 和 4K 下关闭先创建或后创建的屏幕，覆盖 EOF 和意外终止。双屏、原地更新及色彩结果分别见 `native-driver-acceptance.json` 的 `scenarios`、`updates` 和 `colors`。逐次核对实际逻辑尺寸、像素尺寸、其他屏幕模式和回收结果，任一测试序列号已在线时中止，失败时也等待本轮测试输出退出并核对三项恢复条件。测试不改应用保存配置。这个入口有真实显示副作用，不加入普通单元或 UI 自动化门禁。应用内的编辑、重建、预览和共享仍需通过签名 App 验收。

### 专用设备上的可选补验

以下涉及物理设备、主屏改动和远程客户端的场景仅供独立实验环境。无头开发机不执行危险操作。

1. **先确认恢复条件。** 使用有人值守、能独立恢复的测试会话。记录原配置文件摘要、在线屏数和主屏身份。不得在唯一远程通道主动拆除显示器、拔线或复现失联。设备不足时用可控提供方验证末屏保护和超时回退，实机部分保持未验证。
2. **核对真实应用。** 从签名摘要指定的应用启动。记录授权前后建屏与增强、预览和共享的实际行为。分别测试目标是副屏、主屏、唯一输出以及另有可用直连屏的情形。对比仅保存、切已注册模式、原地更新和换宿主，记录配置 UUID、宿主 PID、代次、显示 ID、模式、坐标和主屏。检查其他屏离线、模式漂移、窗口重排、预览首帧与共享重连。记录试用确认、超时、退出、P27 拔插和恢复失败后的实际状态。每组独立清理测试资源，结束后只核对原配置、在线屏数和主屏身份。
3. **逐台观察客户端。** 单屏先在 Mac mini 侧核实输出和有效模式。三屏分别给 R13、A、B 放置不同内容标记，主机核对三路输出后，在 MacBook Pro 内建屏和双折叠屏逐一核对内容、工作区、实际画面和切换后的可用性。再用 Windows 笔记本和台式机分别连接并选用保存的规格。将客户端映射限制、设备缺失和主机未创建输出分开记录。局域网浏览器观看不能代替远程桌面映射。
4. **按证据分别判定。** 每项记录系统和设备、客户端版本、源码或构建依据、操作前后实测值及证据路径。自动化、本机签名应用、跨设备客户端、远端 CI、参与者验收分别标为通过、失败、环境阻塞或未执行。主屏更换只能操作目标。独立进程核对受管屏的厂商、产品、序列号、模式、坐标与镜像，用宿主 PID、消费会话 ID 和帧计数交叉核验。宿主持续在线不能证明远程客户端画面不断流。

### 待补的实机验证

[显示业务回归](#显示业务回归)中以下四项仍缺真实环境证据。补验时分别核对系统读回和使用者能观察到的结果，记录环境、版本与证据后移除对应的待验条目，保留上方的回归要求。

| 场景 | 尚需核实的行为 |
| --- | --- |
| P4 直连副屏 | 在运行 R13、A、B 的 Mac 上接入 P27，开启增强后拔出再重连。确认只恢复 P27 的偏好，原主屏、独立屏的运行状态和排列保持不变，未自动开启共享。 |
| T4 创建时拔线 | 配套屏仍在创建时拔出 P27，再重连。记录连接身份、系统显示 ID 和宿主退出情况，确认迟到结果不影响新连接。 |
| U3 录屏授权 | 在能独立管理系统授权的测试环境中实际拒绝录屏请求，核实建屏与增强仍可用。另测预览请求等待授权时换屏，确认授权完成后旧请求不会作用到新屏。 |
| M5 远程观看 | 主机侧已核对单屏和三屏输出。仍需在 MacBook Pro 内建屏和两块折叠屏逐一确认不同内容标记，并在 Windows 笔记本、台式机交替连接时核对所选输出和实际画面。 |

## 环境故障分类

测试宿主在 bootstrapping 前被 macOS 隐私自动化、Accessibility、Input Monitoring、Gatekeeper 或签名策略终止时，应记录为环境设置失败。先通过 `.xcresult` 和统一日志确认宿主未进入测试，再处理机器环境并复测最小目标。

产品代码或测试代码触发了本可避免的 Screen Recording、麦克风、摄像头、键盘输入等授权弹窗时，应视为测试隔离缺陷并修正 provider 或测试模式。任何 `totalTestCount == 0` 的结果都不能计为通过。

## 远程 CI

远程 runner、变更分类、job matrix 和 artifact 由 workflow 决定。PR 中，文档和明确列出的独立配置只运行静态检查，单元测试变更执行单元门禁，产品、依赖、构建与测试运行脚本变更执行相关构建及 UI 门禁；混合变更取所需门禁的并集。触发 CI 的 main push 保留完整门禁，为发布恢复提供完整目标验证。仓库分支保护或 ruleset 与实时 PR check suite 共同决定哪些 check 属于外部必需门禁。本地通过不能替代远程 CI 结果。详细说明见 [CI Workflows](./ci-workflows.md)。

PR 与 Nightly 运行 UI 测试前通过 [prepare_ui_display.swift](../../scripts/dev/prepare_ui_display.swift) 检查桌面，必要时选择至少 1280 × 900 的受支持显示模式，为测试窗口、菜单栏和 Dock 留出空间。变更仅应用于当前登录会话。没有可用模式时报告环境准备失败。各旅程在此桌面内独立设置窗口尺寸，窄窗用例用绑定当前启动身份的测试事件调整窗口，核对实际宽度和按钮可用性。

## 耗时与覆盖率报告

`ui-test-report.json` 和 `ui-test-report.md` 从 xcresult 和执行日志提取每例耗时、启动次数、阶段及失败 selector 的复跑命令，重试保留每次尝试的成本和结果。启动次数只统计测试专用标识 `com.developerchen.voiddisplay.ui-app`，分别核对每个用例和整轮总数。用例开始前的测试应用启动也计入总数。缺失日志或耗时显示为不可用，复用历史证据时分别显示历史启动次数和本次零启动。新增旅程需说明独立启动原因，合并时保留原行为断言，评审实测总耗时及慢用例变化，不以固定用例数量限制覆盖。耗时比较需记录同一主机、Xcode、selector 和是否复用构建，编译与排队时间单列。

候选和 Nightly 通过 `scripts/ci/coverage.sh --from-unit <单测输出目录>` 校验本次单测的输入、执行范围和原始文件摘要后解析 LLVM JSON。数据缺失直接报错。仅在独立检查覆盖率时使用不带此参数的入口，它会执行带插桩的 SwiftPM 测试。解析入口把仓库根目录解析为真实路径，使符号链接入口与编译器记录的源码路径一致。`coverage-report.json` 保留各模块行、函数、区域覆盖率以及每个文件的未覆盖区域起始行，Markdown 列出模块变化和缺口最大的文件。这里只度量 SwiftPM 执行到的源码，UI、JavaScript、Go 属于独立证据。不存在统一百分比阈值。

SwiftPM 6.4 默认导出的 JSON 只包含首个测试产物。单测脚本从本轮发现清单提取测试模块，在同一次 `llvm-cov export` 中读取各模块的测试二进制与合并后的 `default.profdata`。这一步不重跑测试，也不扫描可能有残留的构建目录。缺少测试产物或重复出现同一源码文件时，覆盖率检查失败。

通过后的报告保存为 `.ai-tmp/test-evidence/coverage/all-targets/latest.json`。Nightly 只恢复同分支、同一统计范围的成功基线，并把覆盖率与 UI 报告写入 job summary。首次运行和新增模块没有可比基线，旧版单一测试产物的报告不参与比较。

覆盖缺口按业务风险处理。先从 JSON 的文件和区域定位控制器、状态机、持久化及模块适配边界，再检查现有断言。SwiftUI `body` 和窗口布局使用 UI 证据，不因整个模块的百分比偏低而重复启动页面，也不从原始覆盖率中移除这些文件。

| 关键风险 | 主要验证位置 |
| --- | --- |
| 无效端口、服务启动失败时不得创建共享会话 | `DisplayWorkspaceLifecycleTests`、`DisplayWorkspaceMediaTests` 和 `SharingControllerTests` |
| 排序、重置失败保留配置并显示持久化错误，重试可完成 | `DisplayWorkspaceLifecycleTests`、`VirtualDisplayControllerTests` 和 `VirtualDisplayConfigManagerTests` |
| 预览与共享的租约释放、显示器替换后身份连续性 | `DisplayRuntimeAdapterTests` 及 Runtime、Capture、Sharing 对应测试 |
| 反馈诊断授权、导出失败重试、历史恢复及复制状态 | `AppSettingsFeedbackControllerTests` |
| 菜单栏、编辑保存、窗口和布局的真实交互 | 对应 UI smoke 旅程 |

## 本地测试产物保留

在同一 Git 仓库的不同 worktree 中运行默认的 `scripts/ci/xcode.sh --action build --configuration Debug`，编译结果会共享到主工作区的 `.ai-tmp/xcode-cache/current`。创建工作区时保留相同的末级目录名，例如 `agent-a/VoidDisplay` 和 `agent-b/VoidDisplay`。Swift 会用它生成本地包名，包名不同会导致 Swift 编译缓存失效。独立 clone 各自维护缓存。

Xcode 27.2 并发写入同一缓存键时，Swift 的输出可能包含不同的工作区路径。每次构建从已验证的缓存复制独立副本（APFS 上使用写时复制），仅复制和发布时加锁。以同一份缓存开始的构建中，最先通过验证的构建更新共享副本，其他工作区保留自己的增量产物。首次并发构建可能重复编译，后续构建才能复用这些结果。

普通 Debug 构建在各自工作区的 `.ai-tmp/xcode-local/` 下按工程、scheme 和目标复用 DerivedData，日志和汇总每次独立生成。同一目录已有构建时，后来的进程使用本次输出目录下的 DerivedData。该模式关闭构建时索引，保留编译诊断。直接在 Xcode 中开发的设置不变。指定 `--out-dir` 或 `--derived-data-path` 可按原方式独立构建。CI、签名验收、Release 和 UI 测试保留各自的构建策略。

一次性诊断指定独立 DerivedData 后，任务完成且构建进程退出时应删除该目录；保留所在运行目录中的汇总、日志、覆盖率和 `.xcresult`。不要为每次重跑复制整套构建产物。共享编译缓存只在所有关联工作区都停止构建后清理，下次构建会重新生成。

保留当前受管 UI 构建、SwiftPM `.build`、覆盖率基线和最近一次完整回归证据。未解决失败的日志及结果保留到问题关闭；成功历史证据完成交接后保留 7 天。签名验收 app、发布包、截图和含源码的 worktree 按各自任务管理，不随构建缓存清理。

大范围回归前使用 `df -h .` 检查可用空间，使用 `du -hd 1 .ai-tmp` 定位旧运行。空间不足时先列出待清理目录，确认没有运行中的构建或测试、目标位于 `.ai-tmp` 内且属于可再生产物，再清理已结束运行的 DerivedData。清理清单及前后空间记录放在本次 `.ai-tmp` 任务目录；禁止整体删除 `.ai-tmp`。可用空间低于 10 GiB 时先处理旧产物，再开始完整回归。


## 创建与共享的验证

自动化覆盖按观看设备填写目标像素、选择建议工作区和手动输入。创建只返回新配置目标，预览由独立操作按当前运行实例打开。核对预览失败后配置保留、二维码解码、重连计时器与过期响应，以及单个显示器生命周期和消费者恢复。

UI 使用隔离 fixture 验证创建表单、更多菜单、菜单栏入口及宽窄布局。所有新增产品路径沿用权限隔离。完整 UI 与本机 Debug、全量单元、Release smoke 分别保留结果；界面截图及测试 URL 使用测试凭证。

真实验收独立记录，自动化通过不代表完成以下检查：

- 从隔离空配置创建并预览，将固定演示文档移入扩展虚拟屏，另一台设备看到文档更新，同时主屏可独立编辑工作文档。首次成功目标 2 分钟，外部准备单独计时。
- 接收端矩阵包含 Mac Chrome/Safari、Windows Chrome/Edge、iPad Safari、Android Chrome。至少一个真实接收端完成全流程，其余未测组合保持明确标记。
- 手动排查具体问题时按需观察首帧、生命周期及单屏或双屏双接收端长时间运行。启动恢复、睡眠唤醒、物理屏插拔、断线和撤销链接分别记录。
- 同一负载下 30 秒预热、90 秒采样，基线与候选各一次。FPS 下降超过 5% 或 CPU/RSS/延迟增加超过 10% 需要调查。
- 5 名独立参与者，至少 3 名新用户；4 人独立完成。5 类故障各 2 次，自助恢复目标 9/10。人工提示记为未独立完成。

缺少设备、参与者或环境时记录验收缺口，不能以本机打开共享页面代替跨设备证据。
