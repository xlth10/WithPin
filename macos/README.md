# macOS

macOS 原生客户端使用 Swift、SwiftUI 和 AppKit。

- `Sources/WithPin/`：菜单栏入口、侧栏窗口和界面状态。
- `Sources/WithPinCore/`：SQLite 存储、备份、提醒数据和 WithType Unix Socket 联动。
- `Tests/WithPinCoreTests/`：存储、备份和联动测试。
- `Info.plist`：应用包配置。
- `build.sh`：构建 `../dist/WithPin.app`。

在本目录运行：

```bash
swift test
bash build.sh release
```
