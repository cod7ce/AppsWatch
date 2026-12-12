# AppsWatch · ONES macOS 发布

AppsWatch 的本地发布脚本用于在 Apple Silicon (`arm64`) Mac 上构建 macOS 14+ 应用包、内嵌 Sparkle 2.10.0 框架、对更新安装包进行 Ed25519 签名，并在 `dist/releases/<版本>/` 下生成发布产物。脚本本身不会启动应用、创建 Git 标签或上传 GitHub Release。

版本号以根目录 `Info.plist` 中的 `CFBundleShortVersionString` 和 `CFBundleVersion` 为准，两者必须保持一致。运行 `python3 -I scripts/version.py` 可校验元数据并输出版本号。保留应用标识 **`local.appswatch.app`**，确保更新前后使用相同的应用身份。

## Sparkle SDK

```sh
bash scripts/fetch-sparkle.sh
```

脚本固定下载并校验官方 Sparkle **2.10.0** 压缩包：

```text
https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-2.10.0.tar.xz
SHA256: c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c
```

提取后的 SDK 缓存于 `.build/sparkle/`，并记录路径于 `.build/sparkle/sdk-path`。如需使用已有本地 SDK，可通过 `SPARKLE_SDK_DIR='/absolute/path/to/sparkle-sdk'` 指定。

## 更新签名密钥

应用只信任与 `SUPublicEDKey` 匹配的 Ed25519 私钥签名的更新包。`scripts/update-key.swift` 使用 Apple CryptoKit 实现 Ed25519 签名，并将私钥种子保存在本机钥匙串中，服务名为 **`local.appswatch.app.sparkle`**、账户名为 **`ed25519`**（独立于其他应用的密钥）。

首次初始化密钥并写入公钥到 `Info.plist`：

```sh
PUBLIC_KEY="$(xcrun swift scripts/update-key.swift public)"
/usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $PUBLIC_KEY" Info.plist
unset PUBLIC_KEY
python3 -I scripts/version.py --release
```

后续发版请继续使用同一份密钥，已安装版本已信任对应的 `SUPublicEDKey`。无人值守环境下可通过环境变量 `SPARKLE_PRIVATE_KEY`（base64 编码的 32 字节 Ed25519 种子）传入密钥，脚本会通过标准输入传递给签名工具并在签名后清除。

## 构建应用

```sh
bash scripts/build-app.sh debug
bash scripts/build-app.sh release
```

也可继续使用 `./build.sh dev` / `./build.sh release`。

- `debug` 输出至 `dist/development/AppsWatch · ONES.app`
- `release` 输出至 `dist/AppsWatch · ONES.app`

默认使用 ad hoc (`-`) 签名；如需使用 Developer ID 签名，可传入 `CODE_SIGN_IDENTITY='Developer ID Application: ...'`。

## 打包发布产物

应用内置的固定更新源为：

```text
https://github.com/cod7ce/AppsWatch/releases/latest/download/appcast.xml
```

以 `0.1.0` 为例，运行打包脚本：

```sh
bash scripts/package-release.sh \
  'https://github.com/cod7ce/AppsWatch/releases/download/v0.1.0'
```

产物位于 `dist/releases/0.1.0/`：

- `AppsWatch-ONES-0.1.0-arm64.zip`：使用 `ditto` 打包的 `AppsWatch · ONES.app`
- `appcast.xml`：Sparkle 更新源，包含版本、签名、字节数、最低 macOS 14.0 与 `arm64` 要求
- `SHA256SUMS`：ZIP 压缩包的 SHA256 校验值

## 发布到 GitHub Release

将 `AppsWatch-ONES-<版本>-arm64.zip`、`appcast.xml`、`SHA256SUMS` 一起上传到 `cod7ce/AppsWatch` 对应的 `v<版本>` GitHub Release 并设为最新正式版，固定 `SUFeedURL` 才会指向新版本。

## 校验命令

```sh
bash -n build.sh scripts/build-app.sh scripts/fetch-sparkle.sh scripts/package-release.sh
plutil -lint Info.plist
python3 -I scripts/version.py --release
xcrun swift scripts/update-key.swift self-test
codesign --verify --deep --strict 'dist/AppsWatch · ONES.app'
(cd dist/releases/0.1.0 && shasum -a 256 -c SHA256SUMS)
```
