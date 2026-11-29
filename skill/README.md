# NiuMaStore · 用 AI 给快乐马做工具

在一个空的作者工作区开启对话，把这句话发给新 agent：

> 请安装这个 GitHub 链接中的 NiuMaStore 技能：https://github.com/leoyaobo-bot/NiuMaStore/tree/main/skill/niuma-app

安装后在技能选择器里搜索 **NiuMaStore**，或在 Codex 输入 `$niuma-app`。例如：

> 用 NiuMaStore 把我已有的 PDF 工具打成 .phk。我用快乐马构建 22 本地试装，请沿用我的独立工程和离线资源。

网页工具从构建 20 起可试装，Swift 菜单开关从构建 21 起可试装。[原生窗口应用](niuma-app/references/native-window.md)从构建 22 起可试装。技能目录内含配套的 scripts/phk.py、作者指南和 Swift 示例。三个类型共用图标规则：在打包输入的 `manifest.json` 旁放置 `icon.png` 即可，带图标的包使用构建 23 或更新的兼容客户端。首次制作工具时再检查依赖。这里的 .phk 由作者自己签名，原型和源码都放在独立工作区。

[可安装的技能目录](niuma-app/) · [技能说明](niuma-app/SKILL.md) · [可选 ZIP 包](https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/skill/niuma-app.zip)

## 希望 AI 以后自动找到这个技能？

挑你正在用的工具操作一次。表中的目录均相对于该工具打开的项目或工作区。

| 工具 | 安装方式 |
| --- | --- |
| OpenClaw | 将整个 niuma-app 文件夹放到当前智能体的 skills/ 下。[官方说明](https://docs.openclaw.ai/help/faq/skills-and-automation) |
| OpenCode | 将文件夹放到项目的 .opencode/skills/ 下。[官方说明](https://opencode.ai/docs/skills/) |
| WorkBuddy | 在「技能 → 添加技能 → 上传技能」选择本地技能包。使用本地代码项目时，也可把解压的文件夹放进 .codebuddy/skills/。[技能上传](https://www.codebuddy.cn/docs/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Skills-Market) · [项目目录](https://www.codebuddy.cn/docs/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Project) |
| Qoder IDE | 将文件夹放到项目的 .qoder/skills/ 下，重启 IDE 后可输入 /niuma-app。[官方说明](https://docs.qoder.com/extensions/skills) |
| QCode 或其他工具 | 如果工具能读工作区文件，可以直接用上面的提示词。QCode 的原生技能入口待确认。 |

写原型只需要 AI 能创建文件。签名打包需要在作者控制的电脑上运行 Python 3 和 OpenSSL 3。若 AI 运行在云端，可让它交付源码，再在自己的 Mac 上完成签名和试装。原生开关使用 Apple 芯片 Mac、macOS 15 或更高及快乐马构建 21。
