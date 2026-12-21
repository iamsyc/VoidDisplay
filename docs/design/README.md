# VoidDisplay 主窗口设计备选

以下设计均为备选，尚未定稿。原型使用模拟数据，独立于 Swift 应用运行，不会更改系统显示设置、录制屏幕或启动共享服务。

| 方案 | 设计重点 | 交互原型 |
| --- | --- | --- |
| 落日 | 侧栏选屏，用不同封面辨认设备，集中调整当前屏幕 | [打开落日](./Sunset/index.html) |
| 方案 A · 空间布局 | 按位置选屏，在右侧调整显示模式和主屏设置 | [打开空间布局](./DisplayDirections/index.html#map) |
| 方案 C · 多屏总览 | 在同一列表比较清晰度、启停屏幕、预览和共享 | [打开多屏总览](./DisplayDirections/index.html#list) |
| [屏幕画廊](./DisplayGallery/README.md) | 在画廊和紧凑列表间切换，比较多屏和无头 Mac 场景 | [打开屏幕画廊](./DisplayGallery/index.html) |

在本地用浏览器打开对应的 HTML 文件即可体验。A 和 C 共用一个文件，通过顶部选项或数字键 `1`、`2` 切换，当前屏幕的配置和共享状态会保留。A 中拖动屏幕只模拟位置交换。

## 落日

[![落日的侧栏、屏幕封面与显示模式](./Sunset/preview.png)](./Sunset/index.html)

## 方案 A · 空间布局

[![空间布局的屏幕位置和右侧设置面板](./DisplayDirections/map.png)](./DisplayDirections/index.html#map)

## 方案 C · 多屏总览

[![多屏总览的显示模式、预览和共享操作](./DisplayDirections/list.png)](./DisplayDirections/index.html#list)

## 屏幕画廊

[![屏幕画廊的多屏视图](./DisplayGallery/gallery.png)](./DisplayGallery/index.html)
