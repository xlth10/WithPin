# Common

这里放 Windows 和 macOS 都必须遵守的产品契约。

WithPin 的两端使用不同的运行时：Windows 是 Electron/JavaScript，macOS 是 Swift/AppKit。因此，能稳定共享的内容放在这里：WithType 联动协议、待办字段、提醒状态、备份数据约定和跨端兼容规则。平台目录保留各自的界面、系统通知、窗口管理和存储实现。

修改联动字段或数据格式时，先更新 `contracts/`，再同步修改 `windows/` 和 `macos/` 的实现与测试。

- `contracts/withtype-bridge.json`：WithType 创建待办时使用的本机桥接协议。
- `contracts/storage-format.md`：两端共享的待办、便签、文件夹和备份字段约定。
