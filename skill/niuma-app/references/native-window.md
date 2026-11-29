# 把自己的 macOS 窗口工具装进快乐马

适用于已有窗口的应用，也适用于要从零开发的 PDF 转换、图片处理等工具。作者负责窗口、功能代码和运行所需资源；快乐马通过通用 `native.window` 协议安装和启动。所有操作都在作者自己的工作区完成。

可选图标放在**打包输入目录**，与 `manifest.json` 同级，文件名为 `icon.png`。使用正方形静态 PNG，建议 256×256，最长边 512 像素、文件最大 128 KiB。打包器自动将其纳入作者签名。带图标的包使用快乐马构建 23 或更高兼容版试装，面板和「已安装」离线显示同一张图；缺图使用默认图标。更新时替换或删除该文件并递增 `build`。 如清单为 `packaging/manifest.json`，就放在 `packaging/icon.png`。

## 准备清单

本地试装使用 Apple 芯片 Mac、macOS 15 或更高版本、快乐马构建 22 或更新的兼容版本。打包需要 Python 3 和 OpenSSL 3。使用 Swift 从源码构建时需要 Xcode Command Line Tools。把 `SKILL_DIR` 指向本次任务输出的 **skill_dir**。从作者工程运行：

```sh
python3 "$SKILL_DIR/scripts/phk.py" init packaging --native-window
plutil -extract id raw packaging/manifest.json
```

仅新应用初始化一次，`packaging` 是将要创建的目录。已有原生窗口清单的项目直接沿用其目录、UUID 和签名身份。填写 `manifest.json` 的中英文名称（各 1–24 字）、描述（各 1–120 字）、作者（1–32 字）及正整数 `build`。保留生成的 `type: native.window` 与 `permissions: ["native.application"]`。

## 构建并打包

使用作者工程原有的工具链构建可在目标 Mac 上独立启动的应用。以下用 `build/MyTool.app` 举例。将清单 UUID 填入应用自己的构建设置：

| 成品 .app 内的位置 | 要求 |
| --- | --- |
| `Contents/Info.plist` | `CFBundleIdentifier` 为 `local.niuma.plugin.<小写UUID>`，`CFBundleExecutable` 为 `PluginApp`。 |
| `Contents/MacOS/PluginApp` | 作者编译的实际 macOS 窗口入口。 |
| `Contents/Resources/` | 放入应用需要的资源，从应用包定位。承诺首次离线可用的转换工具还要随包提供引擎和数据。 |

构建 22 只恢复一个可执行入口。依赖额外可执行权限的文件或符号链接需要先调整作者应用的发布结构。已适配的离线引擎可随包放在资源镜像中，由工具自己加载。包内最多 256 个普通文件，每个最多 256 MiB，总计最多 512 MiB。路径分段使用 ASCII 字母、数字、下划线、减号或点，不能以点开头。

完成资源复制后使用作者项目原有的签名步骤。本地试用的未签名构建可运行 `codesign --force --sign - build/MyTool.app`。随后在作者工作区执行：

```sh
codesign --verify --deep --strict build/MyTool.app
python3 "$SKILL_DIR/scripts/phk.py" pack packaging MyTool-1.phk --app build/MyTool.app
```

macOS 代码签名用于校验 .app 完整性；打包器另外用作者的 Ed25519 密钥签署 .phk。首次打包默认在作者本机创建 `~/.happyhorse/author.pem`，已有作者可用 `--key` 指定原密钥。备份私钥，后续版本沿用此密钥、UUID 和入口名，并递增 `build`。

## 在快乐马验收

1. 在「设置 → 应用管理 → 从文件安装…」选择生成的 .phk，或拖入该页面。核对名称、作者和原生程序提示，确认安装。
2. 从快乐马菜单打开工具，首次运行时确认该应用的运行授权。其窗口按当前 macOS 用户权限运行，可访问文件和网络。关闭应用、退出其进程后可撤销授权、升级或卸载。
3. 用真实输入验证结果。例如承诺离线转换的工具，断网后首次从菜单打开，选择一份文档导出 PDF，并重新打开输出文件核对页数和内容。如果当前 agent 无法操作图形界面，交付包路径和待验步骤，将“已打包”和“已在快乐马运行”分别记录。

本机试装完成并取得作者同意后，可按[投稿说明](store.md)提交。审核通过后，用户可用构建 24 或更新版本从市场安装或更新。
