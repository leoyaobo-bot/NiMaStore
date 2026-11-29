# NiuMaStore · 用 AI 给快乐马做工具

在一个空的作者工作区开启对话，把这句话发给新 agent：

> 请安装这个 GitHub 链接中的 NiuMaStore 技能：https://github.com/leoyaobo-bot/NiuMaStore/tree/main/skill/niuma-app

安装后在技能选择器里搜索 **NiuMaStore**，或在 Codex 输入 `$niuma-app`。例如：

> 用 NiuMaStore 帮我做一个 Swift 专注计时开关，先给我能点的原型，确认后再打成 .phk。我用本地快乐马构建 21 试装。

网页工具支持构建 20 和 21，作者自写 Swift 菜单开关使用本地构建 21。技能目录内含配套的 scripts/phk.py、作者指南和 Swift 示例。首次制作工具时再检查依赖。这里的 .phk 由作者自己签名，原型和源码都放在独立工作区。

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
