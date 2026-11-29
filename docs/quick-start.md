# 让 AI 做一个能装进快乐马的工具

这条路线适合整理清单、字数统计、计算器等**离线单页工具**。作者写自己的 HTML、CSS 和 JavaScript；快乐马负责打开窗口、验证签名和管理应用。本轮兼容客户端是 **macOS 15+、Apple 芯片、构建 20**，由维护者在本机提供。公开构建 19 仍使用旧格式。

已有 PDF 等 macOS 窗口工具，可用[构建 22 原生窗口指南及技能打包器](../skill/niuma-app/references/native-window.md)本地试装。

## 做自己的应用

把下面这段给能在你电脑上创建文件的 AI，并将第一句话改为你自己的想法。

> 我想做个购物清单工具，按行去重、去空行并保留顺序。请用下方的快乐马打包工具初始化独立工程；把全部页面、样式和 JavaScript 写进 index.html。不要使用远程脚本、联网接口、原生程序或系统权限。保留生成的应用 ID，填自己的中英文名称、介绍和作者名。用本机作者身份打包 .phk，把文件路径和两条操作用例交给我。缺少运行环境时请具体指出。不要代我投稿。

**在 Mac 上准备一次环境。** 使用 Python 3、Git 和 OpenSSL 3。已用 Homebrew 的作者可用 `brew install openssl@3` 安装 OpenSSL；若安装在自定义目录，通过 `PHK_OPENSSL` 指向可执行文件。新建空工作目录，然后执行：

```sh
git clone https://github.com/leoyaobo-bot/NiuMaStore.git
python3 NiuMaStore/sdk/phk.py init MyTool
```

初始工程会生成两个文件：

| 文件 | 需要做什么 |
| --- | --- |
| MyTool/index.html | 放入自己的完整网页，CSS 和 JS 均内联。可以先用初始化生成的页面试装。 |
| MyTool/manifest.json | 保留生成的 UUID；填写 `name`、`summary` 的 `zh-Hans` 和 `en` 两种语言，以及 `authorName`。名称最多 24 字、介绍 120 字、作者 32 字；`build` 从正整数 1 开始。 |

现在打包：

```sh
python3 NiuMaStore/sdk/phk.py pack MyTool MyTool-1.phk
```

成功时会打印安装包路径与作者指纹。首次打包会在本机创建个人签名身份，默认私钥位于 `~/.happyhorse/author.pem`，仅当前用户可读写。备份原工程和私钥，公开分享安装包即可。需要隔离不同作者身份时使用 `--key /安全目录/author.pem`，把私钥放在工程和 Git 仓库之外。

在快乐马「设置 → 应用管理 → 从文件安装…」选择自己的 .phk，确认名称和用途，随后从菜单打开应用。**在快乐马窗口**运行自己的验收用例，再关闭窗口，检查停用、重新启用与卸载。更新时沿用应用 ID 和同一私钥，把 build 加一，重新打包并导入；更换签名或使用相同构建号会被拒绝。

## 分享给其他人

本地使用到试装就完成，源码和安装包都可以留在自己的电脑上。决定上架时，用自己的 GitHub 账号 Fork NiuMaStore，向主仓库提交 PR。一个应用使用一个固定的小写 UUID，投稿目录为 `submissions/<应用UUID>/`。

| 投稿文件 | 放什么 |
| --- | --- |
| `README.md` | 应用 UUID、构建号、作者公钥指纹、源码位置、打包步骤，以及两条带预期结果的试用步骤。 |
| `<应用UUID>-<build>.phk` | 此次在快乐马试装过的签名包。 |
| `CHANGELOG.md` | 本次构建号与更新内容，首版可写「首次发布」。 |
| `source/`（可选） | 有独立仓库时，在 README 中给出构建该包所用的完整提交链接，例如 `https://github.com/OWNER/REPO/commit/<完整提交SHA>`，可省略此目录。没有可供审核者访问的固定提交链接时，把该版本的源码放在这里。 |
| `icon.png`（可选） | 正方形市场图标。缺图时快乐马显示默认图标。 |

提交链接应能让审核者直接打开打包时的源码。每次更新都核对该链接，沿用原投稿账号、UUID 和签名密钥，递增 `build`；私钥保存在作者设备上。申请下架时用同一账号引用原投稿记录。

维护者核对归属和签名、审阅源码并试装，通过后发布 `apps/<应用UUID>-<build>.phk`，将可选图标放入 `apps/<应用UUID>/icon.png`，并签署 `apps/catalog.json`。客户从市场选择安装时只下载签名包。当前线上审核支持离线网页应用，原生开关和窗口可在兼容客户端本地试装。

**当前能力。** 该格式只接受单个自包含 HTML 页面（最多 512 KiB），签名封装最多 1 MiB。用户可以输入或粘贴文字，程序可在页面内计算和展示结果。没有宿主文件、终端、相机或网络授权接口。

[打包工具](https://github.com/leoyaobo-bot/NiuMaStore/blob/main/sdk/phk.py)
