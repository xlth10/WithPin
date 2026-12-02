# Windows

Windows 客户端使用 Electron 和 JavaScript。

- `app/`：窗口、侧栏、通知、存储和 WithType 回环联动。
- `tests/`：本地存储、备份和联动测试。
- `build.sh`：下载并组装 Electron x64 运行时，生成 `../dist/WithPin-Windows-x64.zip`。
- `使用说明.txt`：随 Windows 试用包分发的使用说明。

在项目根目录运行测试：

```bash
node --test windows/tests/core.test.cjs
```

构建 Windows 试用包：

```bash
bash windows/build.sh
```
