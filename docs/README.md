# 项目文档

`docs/` 记录产品定位、当前行为、架构约束和验证方法。

## 产品方向

- [产品定位](./product-positioning.md) 说明无头 Mac 远程单屏与多屏适配、直连外接屏增强，以及两类虚拟显示器的职责和使用边界。

## 用户文档

- [中文 README](../README.zh-CN.md) 和 [English README](../README.md) 提供安装、使用和常见问题说明。

## 安全文档

- [LAN Web View 安全契约](./security/lan-web-view.md)：访问凭证、路由、资源限制、诊断脱敏和威胁模型。

## 开发文档

- [当前架构](./architecture.md) 说明组件职责、显示器生命周期、变更与恢复、[可替换界面](./architecture.md#可替换界面)和媒体资源的依赖边界。
- [虚拟显示能力目录](./testing/virtual-display-capabilities.md)提供包内模块说明、Swift 入口、宿主请求示例、SkyLight 内存验证和原生验收步骤。
- [显示质量与编码延迟基准](./testing/display-quality-benchmark.md)：合成图案、槽位对照、画质误差和阶段诊断。
- [测试策略](./testing/testing-strategy.md) 说明测试分层、环境隔离、本地验证入口和[待补的实机验证](./testing/testing-strategy.md#待补的实机验证)。
- [CI Workflows](./testing/ci-workflows.md)：远程门禁、工作流矩阵和发布验证。
- 根目录 [AGENTS.md](../AGENTS.md)：分支、交付、验证和自动化约束。

## 设计源文件

- [AppIcon PSD](./design/AppIcon/AppIcon_1024x1024.psd)：当前 Icon Composer 应用图标的可编辑源文件。运行时图标使用 `Apps/VoidDisplay/AppIcon.icon/Assets/AppIcon_1024x1024.png`。
- [屏幕画廊（备选方案）](./design/DisplayGallery/README.md) 包含主窗口交互原型、屏幕封面和编辑说明，供后续设计迭代使用。
- [主窗口设计备选汇总](./design/README.md) 可对照查看屏幕画廊、[落日](./design/Sunset/index.html)、[方案 A · 空间布局](./design/DisplayDirections/index.html#map) 和 [方案 C · 多屏总览](./design/DisplayDirections/index.html#list) 的预览图与交互原型。

## 维护规则

1. 文档描述当前事实或长期约束，执行期进度放在 issue、PR 或任务工作区。
2. 路径、命令和工作流名称必须能在当前仓库中解析。
3. 验证日志、提交号、行数快照和阶段完成记录不作为长期文档正文。
4. 行为变化必须同步更新对应文档。安全边界、公开使用流程和验证入口需要在同一变更中保持一致。
5. 英文 README 与中文 README 共享同一套产品事实，功能、系统要求、安装流程和公开链接需要同步更新。
