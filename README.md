# AppsWatch · ONES

macOS 14+（Apple Silicon）原生菜单栏应用与守护工具。通过选择的 `appwatch` CLI 查看托管状态和日志，并注册、启动、停止、重启及移除应用；被托管程序异常退出后会自动拉起。

## 应用内更新

AppsWatch 内置 Sparkle 2 更新检查，可在菜单栏底部点击更新图标、管理器底栏或「设置 → 版本与更新」中手动检查并安装新版本。

- 更新源：`https://github.com/cod7ce/AppsWatch/releases/latest/download/appcast.xml`
- 默认关闭自动后台检查、后台下载与系统信息上报，仅在手动点击「检查更新」时联网验证 Ed25519 签名并安装更新。
- 安装更新会重启 `AppsWatch · ONES` 界面，已托管的应用会继续在后台运行。

## 本地开发

```sh
./build.sh dev
```

构建产物位于 `dist/development/AppsWatch · ONES.app`；正式构建运行 `./build.sh release`（或 `bash scripts/build-app.sh release`），输出位于 `dist/AppsWatch · ONES.app`。打包与发版流程详见 [docs/RELEASING.md](docs/RELEASING.md)。

## GUI 与终端

配置共用 `~/.config/appwatch`，日志位于 `~/Library/Logs/appwatch`。设置中可选择终端正在使用的 CLI。列表、状态、注册、启动、重启、关闭和移除操作都调用该可执行文件。

可选的终端管理程序可以通过包内 `Contents/MacOS/appwatch install-cli` 安装到 `/usr/local/bin`，或通过 `install-cli --prefix <绝对路径>` 指定其他安装前缀。不同版本的已有文件不会被覆盖。
