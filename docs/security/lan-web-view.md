# LAN Web View 安全契约

## 访问凭证与路由

每次显示器开始共享时，[共享路由](../../Sources/VoidDisplaySharing/Web/HttpRouting.swift)使用系统安全随机源生成 256 位临时凭证，将其编码为 64 个十六进制字符。界面只展示指定显示器的页面地址。

| 目标 | 页面 | WebSocket 信令 |
| --- | --- | --- |
| 指定显示器 | `/display/{shareID}/{capability}` | `/signal/{shareID}/{capability}` |
| 当前主屏 | `/display/{capability}` | `/signal/{capability}` |

[共享协调器](../../Sources/VoidDisplaySharing/Services/DisplaySharingCoordinator.swift)在每次授权时解析目标，再核对该显示器活动会话的凭证。主屏切换后，主屏别名解析到新的主屏，原主屏的凭证不能用于观看新主屏。指定显示器的地址仍按原 `shareID` 解析。

停止共享会撤销凭证，再次开始时生成新凭证。主动[轮换链接](../../Sources/VoidDisplaySharing/Services/SharingService.swift)也会断开目标的现有客户端。未共享的目标、缺失或错误的凭证、附带查询参数或多余斜杠的路径均返回 `404`。

## 请求与资源边界

- [HTTP 入口](../../Sources/VoidDisplaySharing/Web/WebServer+HTTPRequests.swift)只接受带完整 `\r\n\r\n` 终止符的 `HTTP/1.1` 请求头。请求行必须包含 method、path 和 version 三个字段，header 名必须合法且非空。畸形请求返回 `400`，非 GET 返回 `405`，超出 32 KiB 上限的连接直接关闭。
- HTTP 层只建模 method、path 和 headers，不接收或转发请求体。
- 页面通过一次 MainActor 授权解析完成主屏别名解析、恒定时间 capability 比较和活动 SignalSessionHub 获取。WebSocket 在路由决策时执行相同授权，并在 `101 Switching Protocols` 发送完成后、注册客户端前重新验证 capability 和 SignalSessionHub identity，避免停止或重新分享期间的授权竞态。
- WebSocket upgrade 要求 `Origin` 与请求 `Host` 完全同源。
- 页面响应禁止缓存和 Referrer 传播，并启用 MIME sniffing 与 frame embedding 防护。
- 每个共享目标最多接纳 16 个信令客户端。[发送队列](../../Sources/VoidDisplaySharing/Web/RelaySessionHub+SignalDelivery.swift)为每个客户端最多暂存 256 条待发信令，溢出时断开该客户端。
- 每个客户端最多提交 3 次 offer。单个 offer SDP 最大 128 KiB。
- [每个客户端](../../Sources/VoidDisplaySharing/Web/RelaySessionHub.swift)最多提交 64 条 ICE candidate。单条 candidate 的内容上限为 4 KiB，`sdpMid` 上限为 256 字节。两项共同计入 128 KiB 的累计限额。
- Swift 信令入口负责每个浏览器客户端的精确配额。Go relay 保留 HTTP 请求体、房间数和连接数等进程级硬上限，避免维护两套相同的每客户端预算状态。
- relay 控制密钥通过标准输入注入，不进入进程参数。relay 进程拒绝非 loopback HTTP 监听地址，App 也拒绝非 loopback ready URL。控制 API 只接受 `X-Control-Token`，空密钥启动会失败。

## 诊断与导出边界

- 诊断事件写入、快照生成和支持包落盘前都执行脱敏。支持包导出器是最后一道强制边界，不信任调用方已经完成清洗。
- [脱敏器](../../Sources/VoidDisplayObservability/Diagnostics/ObservabilitySanitizer.swift)处理由 64 个十六进制字符组成的分享凭证、Bearer 凭证、具名的 token/secret/password/capability、relay 控制密钥、IPv4、IPv6 和用户主目录前缀。
- `displayName`、`windowTitle`、`desktopContent`、`userText`、`shareID`、`viewerID` 和 URL 凭证字段按字段名整体清除。单段诊断文本限制为 16,384 个字符。
- 支持草稿与导出历史在持久化前清洗，加载旧记录时会迁移并重写其中残留的 capability、LAN 地址和凭证。
- 配置附件最多读取 2 MiB。无效 JSON 或超限文件只导出包含来源类型、原始字节数和原因码的脱敏占位对象。
- 每个支持包使用独立 report ID 生成文件名，同一秒重复导出不会覆盖已有包。压缩失败会删除 staging 和半成品，成功归档权限固定为当前用户读写。
- 支持包直接导出到本地 ZIP，manifest 不包含恒定的传输 capability 字段。

## 威胁模型

临时 capability 用于阻止未获得分享链接的普通局域网设备直接枚举或打开共享内容。链接本身是 bearer credential，持有完整链接的设备具备观看权限，因此不要把链接发送给不受信任的人。

当前 LAN Web View 使用明文 HTTP 和 WebSocket。它不抵御能够被动监听局域网流量、控制网关或执行中间人攻击的对手。只应在可信局域网内使用，不应通过端口映射、反向代理或公网隧道暴露。需要对不可信网络提供传输保密时，必须另行引入浏览器可验证的 TLS 身份与 HTTPS/WSS 部署方案。

VoidDisplay 不提供观看账号、访问密码、互联网中继、NAT 穿透、远程输入、剪贴板或浏览器控制能力。

## 跨入口共享与恢复

Studio 和菜单栏通过同一个 App 执行器管理共享。二维码、复制、打开或轮换链接时，只按有效目标与当前路由解析 capability URL。关闭视图保留会话，停止共享只撤销目标路由。链接不写入通用展示快照、日志或支持包。

外接屏共享绑定物理连接。使用配套屏采集前核对当前镜像源、连接和宿主。解除镜像后只能切回同一连接的活动面板，无法确认新来源时停止旧采集。显示编号复用不能继承旧会话，旧会话收尾也不能停止新连接的共享。

授权重试使用原操作 ID。启屏或授权失败不启动服务。异步完成时重新核对目标连接或实例代次，取消和迟到结果只释放本次获得的租约。共享流程自行启动的监听服务在最后一路共享结束且没有待启动请求时停止。预先运行的服务保持原有所有权。没有观看者不触发停止。

主机计数表示信令连接，不能据此推断设备数或播放成功。浏览器手动重试复用同一连接控制器，清理旧 timer、peer 与 socket；HTTP 检查、协商成功和失败、SDP 等待及首帧超时均须核对所属连接，过期回调不得覆盖新请求。受保护页面 GET 返回 404 后停止重试。格式不支持和链接终止状态不提供重试。首帧超时或媒体连接失效时，浏览器释放当前 peer 和信令连接，按退避策略重新连接。服务端返回 `codec_pending` 时，该信令连接仍在等待首个有效 offer，浏览器可以在同一连接上重新协商。
