# NiuMaStore · 快乐马应用市场

[第三方作者快速开始](docs/quick-start.md) · [English author guide](docs/quick-start.en.md)

| 工具 | 独立作者 | 构建 | 安装包 |
| --- | --- | --- | --- |
| 购物清单去重 / Shopping List Cleaner | 清单小屋 · List Studio | 1 | [下载 .phk](https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/fbc96964-30e3-4a81-8486-be0728a3f788-1.phk) |

此工具在快乐马构建 20 的窗口内离线处理输入。兼容客户端本轮由维护者本地提供。应用市场清单为本仓库根目录的 catalog.json。

## 作者投稿

在自己的 Fork 创建 submissions/应用ID/ 目录，附上签名的 .phk、可读源码、作者公钥指纹、版本说明和试用步骤，再向本仓库发起 Pull Request。维护者也可代收独立作者的签名包。本次「购物清单去重」为维护者代收的首次样例。后续更新由原签名身份提供。

## 维护者收录

核对首次投稿人的账号和签名身份，更新时与原投稿记录核对；检查包内全部 HTML、权限、支付和广告披露，并在兼容宿主测试。仅在审核通过后，从可信 checkout 使用 sdk/review.py，将原包加入目录并为 catalog.json 签名。市场私钥在仓库之外。只有维护者可以合并并分发。当前采用人工审阅及签名、摘要校验。
