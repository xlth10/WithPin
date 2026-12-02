# WithPin「纸页续签」设计对照

源文件：[设计稿 PNG](cluade-design/style-direction.png)（1480 × 860 像素）与[设计稿 HTML](cluade-design/style-direction.html)。[逐屏并排对照](../../dist/design-preview/comparison.png)采用相同的示例状态和 1 倍像素密度，截取设计稿中的面板范围后与浏览器截图对齐。

| 界面与状态 | 设计与实测尺寸（CSS 像素） | 实现截图 |
| --- | --- | --- |
| 今天待办，已完成折叠，显示新增回执 | 384 × 680 | [今天](../../dist/design-preview/today.png) |
| 便签列表，首张便签置顶 | 384 × 330 | [便签列表](../../dist/design-preview/notes.png) |
| 便签编辑，选中文字并显示「存为待办」 | 384 × 340 | [便签编辑](../../dist/design-preview/note-editor.png) |
| 收起的右侧页签，显示 1 项逾期 | 30 × 96 | [收起页签](../../dist/design-preview/collapsed.png) |

## 对照结果

- 直接使用设计稿中的 Noto Sans SC 字体、配色、图标路径和布局样式。调整后对照了标题与标签字重、控件间距和圆角、筛选与状态色、置顶卡片、选区底色和按钮位置。
- 首轮对照发现无截止但有提醒的事项排得过早，已调整排序并重新截图。便签星标已对齐右侧并恢复稿件中的字号，选区背景和转待办按钮按原稿的位置复核。
- 日期、任务数、来源标签和字数由内容计算。原稿展示「42 字」，同一示例在编辑器里按字符计算为 34。外部桌面背景和面板外阴影受宿主窗口边界影响。按相同尺寸对照面板内部，保留了稿件的视觉层级和位置。
- 待办详情、设置和暗色配色沿用稿件设计变量。补充检查了[紧凑窗口](../../dist/design-preview/compact.png)、[设置](../../dist/design-preview/settings.png)、[深色](../../dist/design-preview/dark.png)和[浏览器高对比度模拟](../../dist/design-preview/high-contrast.png)。

## 交互验证

- Chromium 示例验证了今天与逾期分组、提醒状态、回车新增和改时间、切换任务时保留草稿、完成折叠、便签搜索、选区转待办和置顶。渲染器控制台无错误。
- 本地 macOS Electron 用隔离的 SQLite 数据验证了实际窗口尺寸、待办写入和完成、便签使用键盘输入换行与空行后自动保存，以及收起后回到原编辑界面。核心测试 3 项通过。
- Windows 实机的 DPI、页签拖动、系统通知和跨应用联动待验证。

final result: passed
