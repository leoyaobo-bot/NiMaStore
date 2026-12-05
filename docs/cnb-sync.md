# CNB 发布镜像

2026-12-05：现行自动镜像仅为 GitHub → CNB。Gitee 工作流已关闭并移除，不再自动同步。

主源保持 GitHub leoyaobo-bot/NiMa、leoyaobo-bot/NiMaStore；目标为公开 CNB MR.Y/NiMa、MR.Y/NiMaStore。仅发布同步，客户端/市场的镜像选择和地址映射由其负责人实现。

`Sync to CNB` 在 main/标签推送、Release 发布/编辑时运行，也支持 Actions → Run workflow 手动补同步。仅需两个 GitHub 仓库各自的 CNB_TOKEN Secret；日常任务不依赖 agent。令牌只需对应 CNB 仓库的 Git 代码推送与 Release 读写权限（repo-code、repo-release），不授予删除仓库、组织管理权限。CNB_TOKEN 使用环境变量、临时 Git askpass 或 CNB API Authorization，不写源码、URL、命令行参数；GitHub token 只读。

普通推送 main 与原 Git 标签，不强推或删除已有内容。NiMa 按当前 channels 正式/测试版本及 Release 事件对应的版本同步 DMG；NiMaStore 从签名 apps/catalog.json 规划所有已上架完整 .phk，不发布投稿目录内的试验包。复用 sync-gitee.py 中的清单规划和匿名下载/摘要函数，在 CNB 入口独立使用64GB规划上限，不沿用 Gitee 的100MB附件上限或市场源码快照方式。

CNB API 采用 JSON 创建 Release → 获取临时上传地址 → 不携带 CNB Token 的 HTTPS PUT → 确认附件（ttl=0，永久保留）。临时上传 URL 仅经 curl stdin，不进入日志或 argv；不跟随带凭据 API 的重定向。每包上传最多90分钟，总任务200分钟；失败可修正原因后补跑，重跑先检查现有附件，不盲目重复创建。已有同名附件只读回校验，不覆盖；不同内容立即失败。

安装包、目录、签名清单均保持原始字节，不导出签名私钥，不修改签名清单内的 GitHub 地址。每个附件通过公开 cnb.cool 下载地址匿名下载校验 SHA-256 和大小，全部通过才输出 PASS；上传成功不等于客户端已支持 CNB。首次和重复运行证据记录在本地 work/cnb-sync-20261205/REPORT.md。

CNB 当前社区版每顶级组织 Git 与附件等对象存储分别100GiB免费额度，下载流量未在当前官方定价表单列收费。该说明不是永久免费或无流量限制承诺；保持免费额度内，不因同步自动购买预算或开通付费服务。
