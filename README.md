# WithPin · 续页

WithPin 是一款贴在桌面边缘的待办与便签 App，优先支持 Windows。待办可回车快速添加，截止和提醒时间可以单独设置。便签会自动保存，选中文字可以转成待办。

## 项目结构

- `windows/`：Windows Electron 客户端、测试和构建脚本。
- `macos/`：macOS Swift 客户端、测试和构建脚本。
- `common/`：两端共用的 WithType 联动协议和数据格式约定。
- `docs/`：产品文档、设计稿和验收记录。
- `dist/`：本地构建生成的安装包和预览产物。

## Windows x64 试用

完整解压 `dist/WithPin-Windows-x64.zip`，打开 `WithPin.exe`。软件首次启动会为当前用户注册开始菜单快捷方式和 WithPin 任务链接。点屏幕边缘的小把手或系统托盘图标展开侧栏。点图钉保持展开，点右上角的 × 隐藏到托盘。

- 设置支持左右贴边、登录时启动、导出和恢复备份。
- 待办和便签存放在 `%LOCALAPPDATA%\WithPin\WithPin.sqlite`。自动快照放在同目录的 `Backups`，保留最近七份每日备份。导入备份前另存当前数据。
- Windows 试用版的到点提醒需要 WithPin 保持运行。隐藏到托盘后继续提醒，退出程序后暂停。重开应用会恢复未来提醒。

## 与 WithType 联动

1. 打开 WithPin，在「设置」开启「允许本机 WithType 创建待办」。
2. 打开含联动功能的 WithType，在「服务设置 → 与 WithPin 联动」点击「连接 WithPin」。
3. 在语音结果卡或历史记录点击「存为待办」，核对标题和时间，按需附上原文摘录，再确认保存。
4. 用「打开待办」进入 WithPin 的任务详情。随历史记录带来的原文链接可返回 WithType 对应条目。

联动通过当前电脑完成。Windows 版在本机回环上提供接口，用当前用户目录里的临时令牌验证连接。macOS 版用私有 Unix 套接字。WithPin 会记录已保存的提交编号。保存结果待确认时，用原草稿重试会返回同一条待办。两款 App 重启后手动重新创建草稿会分配新的编号。

## 构建与验证

- 在 WithPin 根目录运行 `bash windows/build.sh`，生成 Windows x64 解压试用包。已下载官方运行时的情况下可把对应 ZIP 路径作为参数。脚本检查运行时的 SHA-256。
- 在 Windows 的 WithType 工程根目录运行 `npm ci` 和 `npm run desktop:build`，生成包含联动功能的 Windows 构建。
- macOS 原生版可运行 `bash macos/build.sh`，产物为 `dist/WithPin.app`。数据库位于 `~/Library/Application Support/WithPin/WithPin.sqlite`。
- 在 WithPin 根目录运行 `node --test windows/tests/core.test.cjs` 验证 Windows 备份恢复和本机联动。需要支持 `node:sqlite` 的 Node 版本和本机回环访问。在 `macos/` 目录运行 `swift test` 验证 macOS 存储和连接。

Windows 实机验收依次检查首次打开时的贴边位置、托盘展开、不同显示器缩放、提醒点击跳转，以及两款 Windows App 之间的待办与原文往返。
