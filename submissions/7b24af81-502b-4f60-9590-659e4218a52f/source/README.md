# PDF 转换工具

面向快乐马的独立 macOS 窗口插件。预览、选页、水印与文档转换由本工程实现。首次使用也能离线转换。

在 macOS 15 或更高版本的 Apple 芯片 Mac 上安装 Xcode Command Line Tools。从本目录运行以下命令即可构建独立窗口程序并测试。保留本地提供的 `Resources/OfflineOffice.dmg` 和 `Resources/LegacyOffice.dmg`，两者分别用于新旧 Office 文档。

```sh
./scripts/build.sh --app
PDF_TEST_APP="$PWD/build/PDFConversion.app" ./scripts/test.sh
```

运行 `./scripts/build.sh` 生成 `build/PDFConversion.phk`。本工程内含通用打包器 scripts/phk.py，可在快乐马源码目录之外独立构建。通过构建 22 的「设置 → 应用管理 → 从文件安装…」安装。新版使用 manifest.json 中的独立 ID、作者 leoyaobo-bot 及本机作者密钥（默认 ~/.happyhorse/author.pem，或用 PHK_AUTHOR_KEY 指定）。更新请递增 manifest.json 中的 build 并沿用同一密钥。原官方 .hhplugin 与第三方包可分别卸载。

`Sources/` 放界面、转换代码和中英文资源，`Tests/` 放功能测试，`DESIGN.md` 记录交互规范。个人本地对照样稿移至工作区 `work/local-project-data/pdf-conversion/work/local-fixtures/pdf/`，不随投稿材料提供。测试脚本可追加多组「文件路径 预期页数」，在禁止联网的环境中执行转换并检查结果。
