# NiuMaStore · 快乐马应用市场

快乐马打开「应用市场」时读取 [apps/catalog.json](apps/catalog.json)。这里收录已审核的第三方应用。点安装或更新时，客户端才下载所选应用的签名包。当前仓库的根清单供旧版客户端读取。

[给快乐马做工具](skill/niuma-app/) · [提交我的应用](submissions/)

## 目录约定

| 目录 | 用途 |
| --- | --- |
| `apps/` | 已上架的签名清单及清单列出的版本包，文件名为 `<应用UUID>-<构建号>.phk`。 |
| [`submissions/<应用UUID>/`](submissions/) | 作者通过自己的 GitHub 账号提交签名包、变更说明、试用步骤及源码位置（固定提交链接或可选的 `source/`），供维护者审核。 |
| `docs/` | 中英文接入指南，也是快乐马「快速接入」中的文档入口。 |
| `sdk/` | 作者打包工具与维护者的市场清单签名工具。 |
| `skill/` | 供 AI 开发工具使用的接入技能。 |

作者投稿、更新或下架时，请用自己的 GitHub 账号从 Fork 提交 Pull Request，附作者公钥指纹。网页应用、原生菜单开关和原生窗口均可投稿。普通原生工具从构建 24 起可通过市场安装。[托管窗口应用](skill/niuma-app/references/native-window.md)需要 NiMa 构建 27 或更高版本。维护者核对提交人与签名归属、审阅源码和权限，并在 macOS 上试装原生工具。通过审核后，在仓库根目录运行 `python3 sdk/review.py <已审核的包.phk> apps --key <市场私钥路径>`，将原包和签名清单一起提交。新增文件只有写入签名清单后才会出现在客户端。私钥保存在仓库之外。

[第三方作者指南](docs/quick-start.md) · [English author guide](docs/quick-start.en.md) · [AI 接入技能](skill/)

## 维护者一键上架

先审核、试装并合并投稿 PR。在配置好 GitHub 推送权限、Git 提交身份、Python 3.9+、OpenSSL 3、curl 和已有市场密钥 `~/.happyhorse/niumastore/catalog.pem` 的 Mac 上运行。

```bash
./scripts/publish.sh
```

脚本读取远端 `main`，按 UUID 选择已合并且高于市场版本的最新投稿，列出新增应用、版本变化、文件名及作者指纹。请对照审核记录核实整批内容，尤其是首次上架的作者。仅输入大写 `Y` 后才会签名并推送整批，直接回车取消。没有待发布版本时不提交。

签名、图标提取和提交在临时副本中完成，只推送 `apps/` 的变更。本地工作分支不会自动切换或合并。远端在确认期间变化时，重新运行并核对列表。推送后自动比对 GitHub 的清单、新包及图标摘要。CNB 由 GitHub Actions 异步同步，脚本不等待镜像。同步状态可在 [Actions](https://github.com/leoyaobo-bot/NiMaStore/actions/workflows/sync-cnb.yml) 查看。

- `./scripts/publish.sh --dry-run` 仅预览待上架版本并验包。
- `./scripts/publish.sh --verify` 仅复核GitHub 市场的当前清单及全部在架安装包和图标。
