# 让 AI 做一个能装进快乐马的工具

这条路线适合整理清单、字数统计、计算器等**离线单页工具**。作者写自己的 HTML、CSS 和 JavaScript；快乐马负责打开窗口、验证签名和管理应用。本轮兼容客户端是 **macOS 15+、Apple 芯片、构建 20**，由维护者在本机提供。公开构建 19 仍使用旧格式。

## 只想先试一下

打开构建 20 的快乐马，进入「设置 → 应用管理 → 应用市场」，找到作者 **清单小屋 · List Studio** 的「购物清单去重」，点「安装」。也可以[直接下载同一个 .phk](https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/fbc96964-30e3-4a81-8486-be0728a3f788-1.phk)，通过「从文件安装…」导入。在快乐马菜单点击工具，输入三行“牛奶、苹果、牛奶”，点「整理清单」，应留下两行。清空输入，再点一次，结果也应清空。

如果你之前选过别的市场，到「市场来源 → 设置线上市场…」粘贴以下清单地址，然后检查应用更新。

```text
https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/catalog.json
```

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
| MyTool/index.html | 放入自己的完整网页，CSS 和 JS 均内联。想先照例子跑一遍，可执行 `cp NiuMaStore/examples/shopping-list/index.html MyTool/index.html`。 |
| MyTool/manifest.json | 保留生成的 UUID；填写 `name`、`summary` 的 `zh-Hans` 和 `en` 两种语言，以及 `authorName`。名称最多 24 字、介绍 120 字、作者 32 字；`build` 从正整数 1 开始。 |

现在打包：

```sh
python3 NiuMaStore/sdk/phk.py pack MyTool MyTool-1.phk
```

成功时会打印安装包路径与作者指纹。首次打包会在本机创建个人签名身份，默认私钥位于 `~/.happyhorse/author.pem`，仅当前用户可读写。备份原工程和私钥，公开分享安装包即可。需要隔离不同作者身份时使用 `--key /安全目录/author.pem`，把私钥放在工程和 Git 仓库之外。

在快乐马「设置 → 应用管理 → 从文件安装…」选择自己的 .phk，确认名称和用途，随后从菜单打开应用。**在快乐马窗口**运行自己的验收用例，再关闭窗口，检查停用、重新启用与卸载。更新时沿用应用 ID 和同一私钥，把 build 加一，重新打包并导入；更换签名或使用相同构建号会被拒绝。

## 分享给其他人

1. 在 [NiuMaStore](https://github.com/leoyaobo-bot/NiuMaStore) 发起投稿。可以从自己的 Fork 提交 Pull Request，将新版本 .phk、可审阅的源文件、作者指纹、应用 ID、更新说明和两条试用步骤放入 `submissions/应用ID/`。已有作品有人代收时，也可将相同资料交给维护者。作者不需要市场写权限。
2. 维护者核对投稿归属和签名、审阅源文件与包内页面，在兼容客户端试装。通过后收录原签名包，并用市场身份签署 catalog.json。当前为人工审核。更新时须保持原作者身份、递增 build，并说明变化。
3. 请另一位使用兼容客户端的人打开应用市场，检查应用更新，安装并运行你提供的用例。上架成功应能从市场下载、在快乐马窗口运行，并显示你自己的作者名。

**当前能力。** 该格式只接受单个自包含 HTML 页面（最多 512 KiB），签名封装最多 1 MiB。用户可以输入或粘贴文字，程序可在页面内计算和展示结果。没有宿主文件、终端、相机或网络授权接口。带转换引擎的 PDF 工具仍走受信任的原生包路径；本次开放的 .phk 无法承载这种程序。防止休眠的旧示例仍可从客户端制作，其后台运行能力不属于网页插件。

[完整示例源码](https://github.com/leoyaobo-bot/NiuMaStore/tree/main/examples/shopping-list) · [打包工具](https://github.com/leoyaobo-bot/NiuMaStore/blob/main/sdk/phk.py)
