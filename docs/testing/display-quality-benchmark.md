# 显示质量与编码延迟基准

[基准工具](../../Tools/DisplayQualityBenchmark/BenchmarkMain.swift)用 CoreText 和 CoreGraphics 生成 SDR 图案，直接调用产品的 [ScreenVideoEncoder](../../Sources/VoidDisplaySharing/Web/ScreenVideoEncoder.swift)。它只测编码与本地解码后的画质，不采集桌面、不申请屏幕录制权限，也不启动应用、中继或浏览器。

## 执行

使用仓库现有 Swift / Xcode 工具链，不安装额外依赖。工具遵循当前进程的 `DEVELOPER_DIR`，不切换系统 Xcode 设置。

```sh
# 短测。默认预热 3 秒、测量 10 秒，比较 2 槽和 1 槽各一次。
scripts/dev/display_quality_benchmark.sh --size 4k

# 编码阶段的单次对照
scripts/dev/display_quality_benchmark.sh --size 5k --fps 60 --warmup 30 --seconds 90 --rounds 1
```

参数范围见 [启动脚本](../../scripts/dev/display_quality_benchmark.sh) 的 `--help`。`--size` 支持 1080p、4k 和 5k，`--fps` 支持 30 和 60，默认使用 4K60。`--warmup` 为 0–30 秒，`--seconds` 为 1–120 秒，默认每种槽位测一次，仅手动诊断时可用 `--rounds` 指定 1–5 次。

脚本默认在 `.ai-tmp/display-quality/` 下为每次运行创建独立目录。若用 `--output` 指定目录，请选择 `.ai-tmp/` 下尚不存在的路径，避免覆盖上一次运行或失败时的证据。环境记录与构建日志在输出目录，逐帧 JSON、图片及 `benchmark.json` 在其 `results/` 子目录。

Release 构建与测量分开计时。入口记录源码指纹、二进制 SHA-256、OS、CPU、Xcode / Swift 版本和图片校验和，测量前后检查源码一致性。记录远控、其他硬件编码、温度/供电与后台负载；顺序交错只能减少顺序偏差，不能消除这些变量。

## 样本与指标契约

图案固定物理像素字体大小（8、10、12、16 px），覆盖黑白小字、RGB 彩色文字、水平/垂直单像素线、滚动文字与变化标记。相同分辨率的八张 NV12 输入在测量前生成，计时阶段不绘图。每轮采样依次为静止、滚动、变化后保持；这仍是固定节拍的合成输入，静止段持续投递，不等同于 ScreenCaptureKit 的 idle 行为。

| 输出 | 起点与终点 / 含义 |
| --- | --- |
| `inputToCallbackMs` | 同一进程的单调时钟，调用产品 `encode` 前到编码输出回调入口；包含输入复制/缩放、提交和硬件等待及 Annex B 转换 |
| `encoderReportedMs` | 产品已有 `encodeStartMs` → `encodeFinishMs`，从输入复制后开始（含待送队列等待），毫秒精度；不能替代前一项 |
| `submissionMs` | 调用 `encode` 的同步耗时；不等于完整编码耗时 |
| `latenessMs` / `schedulerMissedFrames` | 输入节拍迟到与未投递的计划帧；迟到不补发成突发，不归因于编码器丢帧 |
| `outputFPS` / `bitrateBps` | 采样窗口内输入帧的成功编码数/Annex B 字节数除以窗口长度，含这些帧的尾部排空；是编码吞吐，不是浏览器 FPS 或 RTP 线上码率 |
| `capacityDrops` | 最新输入替换了尚未提交的旧待送帧；不是新输入被拒绝 |
| `deferredFrames` / `resumedFrames` / `pendingFrames` | 满槽暂存次数、由完成回调推进的次数、当前待送帧（最多 1） |
| `hardwareDrops` | VideoToolbox 输出回调明确标记的丢帧 |
| `inputFailures` / `compressionFailures` / `outputFailures` | 输入准备、VideoToolbox 提交/回调、输出转换/无回调的失败；同步和异步失败共用现有帧身份，避免重复计数 |
| `callbackRejections` | WebRTC 回调返回 false；不能据此断言发送背压或网络丢包 |
| `inFlightFrames` / `peakInFlightFrames` / `releasedFrames` / `releasedPendingFrames` | 当前、峰值与释放时回收的在途/待送输入；计数按编码 session 重置 |

`round-*-slots-*.json` 保留全部逐帧记录，包括预热、无输出输入、迟到和异常值。失败轮次保留原始帧、诊断及 `failureReason`，退出非零且不参与比较；`results/status.json` 区分测量程序的完成与失败，外层 `validation.json` 在最终源码一致性检查后才发布整体通过状态，两者均须成功。P50/P95/P99 使用 nearest-rank，不剔除长尾；统计 count 为 0 时结果缺失，不输出虚构零。汇总比较每种槽位各轮 P95 / FPS / 码率的中位数，单轮短测只能用于筛选。出现节拍丢失、硬件丢帧或低样本量时，先调查原因，不因脚本成功退出就宣称性能通过。

画质在独立的串行解码阶段测量，避免图像读回污染编码计时。系统 VideoToolbox 解码的是产品回调实际发出的 Annex B 字节，输出第一帧、滚动、变化首帧和保持帧的参考/解码 PNG。各区域分别报告 RGB PSNR、平均绝对误差、任意颜色通道误差大于 16/255 的像素比例、相邻像素梯度误差。无误差时 `exact=true`、PSNR 缺省，表示数学上的无穷大，不把缺省误读为零。

画质分为三组：`sourceToNV12` 衡量 sRGB → 4:2:0 输入转换损失，`sourceToDecoded` 衡量转换加压缩重建误差，`nv12ToDecoded` 单独观察压缩重建。该分解有助于发现彩色细字在 4:2:0 转换时已损失的细节。RGB 指标受色彩转换、字体和渲染版本影响，不是感知等价、可读性保证或不同编码器的等画质证明；必须结合区域 PNG 检查。画质通道使用默认 2 槽且串行输入，不用它宣称 1/2 槽在拥塞时画质相同。

## 静止末帧与诊断

基准另起编码 session 连续输入，直到观测到实际 `deferredFrames` 增加，然后立刻停止输入并排空在途和待送帧。`last-change-slots-*.json` 保存原始样本，报告区分“确实满槽暂存”“该次输入无需新输入自行恢复”“恢复帧执行关键帧请求”和“完全排空”。无法制造满槽时 `forcedDeferral=false`，恢复结论为 null，不能当作成功。该探针验证编码器边界，不代表真实桌面或网络不会丢帧。

编码器默认允许两帧同时在途。满槽时最多保留一张待送图像，SDR 使用 NV12，HDR 使用 10 位双平面 x420。新输入替换待送图像时保留尚未执行的关键帧请求。完成回调触发一次提交，无需定时重试。停止时释放待送和在途记录。帧 ID 跨重启不复用，旧回调和重复回调不改变新会话。编码会话、输入和完成处理共用串行执行器，原生回调只异步投递，避免会话失效时相互等待。

图像被复制到编码器自有缓冲，不长期占用采集池。在途加待送最多 3 张图像；替换复制过程中可短暂再持有 1 张，VideoToolbox 自身参考帧由其管理。与直接丢弃新输入相比，持续过载会增加待送等待和复制成本，需要正式对照测量；恢复末帧不等于零延迟代价。

当前报告的 `schemaVersion` 为 2。`capacityDrops` 统计被替换的待送帧，不能与旧报告中拒收的新输入数直接比较。

## 浏览器接收端诊断

在实际共享时，从观看页控制台读取最近一次采样。

```js
VoidDisplayBrowser.stats.getLatestDiagnostics()
```

该值是最近一条两秒采样，不积累历史、不上传，不包含地址、SDP 或访问凭证。`interval` 为 null 表示首次采样、报告/SSRC 更换、时间戳无推进或计数器复位。可选字段不支持时为 null；丢包计数的负增量保留，表示迟到包修正。当前画质状态按区间内丢包/解码丢帧判断，不再让历史累计值永久标记降级。

状态栏 FPS 与 `interval.framesPerSecond` 使用同一个完整采样区间。尚无完整区间或解码计数不可用时显示 `—fps`；`0fps` 表示完整区间内没有新增解码帧。连接启动时的浏览器瞬时估计可能反映短时解码突发，不能代表这段共享的持续帧率。

字段来自 [W3C WebRTC Stats](https://www.w3.org/TR/webrtc-stats/)：

- `packetsLost` 为区间丢包增量；`framesDropped` 为接收解码侧增量；`presentationDrops` 来自 video 元素 `getVideoPlaybackQuality()`，单独保留。
- `decodeMs` 是 `totalDecodeTime / framesDecoded` 的区间差分；`jitterBufferMs` 使用 `jitterBufferDelay / jitterBufferEmittedCount` 的区间差分。
- `receiveToDecodeMs` 使用 `totalProcessingDelay / framesDecoded` 的区间差分，包含接收到解码完成，不是显示等待。
- `roundTripTimeMs` 只取该 inbound transport 实际选择的 candidate pair，不混入未选中路径；RTT 不是单向画面延迟。

这些是不同阶段的观测，不相加成端到端延迟。当前没有完整的发送队列/网络丢帧因果归因；编码器统计和浏览器统计也没有跨进程同帧关联。

## 验证与边界

```sh
scripts/ci/unit.sh --filter 'BenchmarkMetricsTests|HEVCQualityDecoderTests|ScreenEncoderDiagnosticsTests'
scripts/dev/validate.sh --skip-ui-smoke
```

常规单元测试只验证纯指标、参数校验、NAL 边界、统计语义和不启动编码 session 的输入失败路径，不调用真实采集或硬件编解码。独立硬件回归需显式设置 `VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1` 并运行 `scripts/ci/unit.sh --filter 'ScreenEncoder.*HardwareTests'`，覆盖最后输入、回调重入、停止/重启及在途销毁；仍不请求采集权限。性能实验需显式调用基准入口，其缺失不是自动化测试通过后的隐含证据。

本基准未覆盖 capture-to-photon、浏览器预计呈现、跨设备时钟同步、网络背压、CPU/RSS 正式采样和接收端能力预算。真实应用验收继续遵循[测试策略](./testing-strategy.md)：签名副本、基线和候选各一次的 30 秒预热与 90 秒采样、同帧身份和时间边界验证，以及独立的接收设备矩阵。

## 热路径分配与计数回归

编码器在现有串行执行器内复用缩放临时缓冲，仅在容量不足时扩容；`scalingScratchByteCount` 返回当前会话保留的字节数。尺寸或裁剪变化仍逐帧计算所需容量，停止、重启以及重启失败均释放旧缓冲。同尺寸直接复制路径不分配缩放缓冲；这不改变 VideoToolbox 自有输入池、双在途槽、码率或 HEVC 契约。复用以会话内保留最大临时容量为代价，减少逐帧分配和清零，不能据此推断总 RSS 或端到端延迟下降。

Relay 的 `written` 只统计 `WriteRTP` 返回成功；普通错误及关闭管道错误均不计成功，也不混入表示队列溢出的 `dropped`。该成功仍不代表接收端已经显示。所有入队生产者持有同一把锁；消费者只移走包，队列不关闭，因此在锁内确认空位后可安全复制并入队。队列满时保留已有包、丢弃本次新包，关闭后拒收；每个接收端仍拥有独立的包副本。

```sh
VOIDDISPLAY_ENCODER_HARDWARE_TESTS=1 scripts/ci/unit.sh \
  --filter 'ScreenEncoderHardwareTests/(scalingScratch|failedRestart)'
go -C Tools/VoidDisplayRelay test -race ./...
go -C Tools/VoidDisplayRelay test ./internal/relay -run '^$' \
  -bench 'BenchmarkViewerWriter(Full|Available)Queue' -benchmem -count=3
```

硬件回归使用合成 NV12 输入，覆盖 1080p/720p 输出、最多 4K 输入、裁剪、容量复用与扩容、停止和失败重启，不采集桌面或改变显示器。Relay 微基准分别测量有空位和队列已满的单次入队操作；分配量与吞吐仅代表该代码段，不能替代真实网络、浏览器或 capture-to-photon 测量。

## 候选验收中的媒体对照

媒体变更运行 `scripts/dev/display_quality_benchmark.sh --size 1080p --fps 60 --seconds 10 --rounds 1`。这只测合成输入和编码器。采集到观看端的结果来自 `DesktopAcceptance` 的 `media` 阶段。

默认参考为上一公开版本。若该版本不具备相同的隔离、签名和测量能力，在可比的干净祖先版本中运行 `scripts/dev/build_signed_runtime.sh --out-dir "<候选仓库绝对路径>/.ai-tmp/signed-runtime/baselines/$(git rev-parse HEAD)"`。保留完整目录，在候选入口用 `--media-reference <祖先提交>` 指定该版本，先用 `--plan-only` 核对。`--base` 仍决定发布风险范围。拒绝自身、非祖先以及相同源码或应用散列。

如果要核对两轮未提交工作区之间的增量，且首轮因缺少参考已完成单次测量，可在签名副本被下一次构建覆盖前执行 `scripts/dev/accept_candidate.sh --stage media --media-reference measured:<首轮运行目录>`。可先追加 `--plan-only` 查看计划。入口核对该目录的 plan.json、media.json、清理结果和 signed-runtime/current 下的签名摘要。新副本单独构建到 signed-runtime/comparison。两轮均重新测量，拒绝相同源码或应用。该入口仅供定向调查，不能证明相对上次公开版本无退化，也不能满足完整候选的历史参考要求。

首次没有具备测量能力的公开祖先时，在后续产品改动前保留可审核的独立参考提交，确认采集、编码、Relay、播放及测量口径与预期对比起点一致。只报告实际比较的区间。无法等价还原旧版本时维持缺项。

没有可比版本时，保留候选单轮的原始样本和清理证据，标为 `missing_media_baseline`。后续可用具有相同测量能力的干净提交建立参考，届时重新配对采样。旧报告和日常应用均不能充当参考。对照通过后，验收工具从磁盘读回原始样本并重新计算结论。

基线和候选各运行一次，各自预热至少 30 秒，连续采样至少 90 秒。保持浏览器、模式、显示源、配置和远控负载一致。分别保存原始样本及清理结果，核实帧内标记、时间对应和采样间隔。直接比较同一负载下的指标，帧率降低超过 5% 或 CPU、RSS、延迟任一上升超过 10% 时需调查。浏览器预计呈现时间不能证明物理屏幕发光时刻。同机观看结果不外推到跨设备网络。
