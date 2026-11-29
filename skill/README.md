# NiuMa-app/skill

第一次使用，打开一个专门放第三方应用的空工作区，直接把这句话交给 AI：

> 请从 https://github.com/leoyaobo-bot/NiuMaStore/tree/main/skill 获取 NiuMa-app/skill，在当前独立工作区按技能做一个购物清单去重工具。先给我一个能点的原型，我确认后再制作。

[下载技能 ZIP](https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/skill/niuma-app.zip) · [查看技能正文](niuma-app/SKILL.md)


把压缩包解压，将整个 niuma-app 文件夹放进 AI 能打开的工作区。第一次可以直接说：

> 请读取 niuma-app/SKILL.md，帮我给快乐马做一个购物清单去重工具，保留原来的顺序。先给我一个能点的原型。

把“购物清单去重”换成你的想法就行。满意后再请 AI 制作，想分享时再决定是否投稿。请保留文件夹里的 scripts 和 references，制作安装包时会用到。技能包给 AI 使用，生成的 .phk 在快乐马里安装。

## 希望 AI 以后自动找到这个技能？

挑你正在用的工具操作一次。表中的目录均相对于该工具打开的项目或工作区。

| 工具 | 安装方式 |
| --- | --- |
| OpenClaw | 将整个 niuma-app 文件夹放到当前智能体的 skills/ 下。[官方说明](https://docs.openclaw.ai/help/faq/skills-and-automation) |
| OpenCode | 将文件夹放到项目的 .opencode/skills/ 下。[官方说明](https://opencode.ai/docs/skills/) |
| WorkBuddy | 在「技能 → 添加技能 → 上传技能」选择本地技能包。使用本地代码项目时，也可把解压的文件夹放进 .codebuddy/skills/。[技能上传](https://www.codebuddy.cn/docs/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Skills-Market) · [项目目录](https://www.codebuddy.cn/docs/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Project) |
| Qoder IDE | 将文件夹放到项目的 .qoder/skills/ 下，重启 IDE 后可输入 /niuma-app。[官方说明](https://docs.qoder.com/extensions/skills) |
| QCode 或其他工具 | 如果工具能读工作区文件，可以直接用上面的提示词。QCode 的原生技能入口待确认。 |

写原型只需要 AI 能创建文件。签名打包需要在作者控制的电脑上运行 Python 3 和 OpenSSL 3。若 AI 运行在云端，可让它交付源码，再在自己的 Mac 上完成签名和试装。当前已验证的快乐马宿主为 Apple 芯片 Mac、macOS 15 或更高、构建 20。
