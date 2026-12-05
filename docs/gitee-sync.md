# Gitee 发布同步（已停用）

2026-12-05：按用户要求关闭 Gitee 同步，移除 GitHub Actions 工作流并取消存量任务。后续仅保留 GitHub → CNB 自动同步，见 [cnb-sync.md](cnb-sync.md)。Gitee 已有仓库和附件保留；下文仅为历史流程，不再执行。

GitHub 主源自动同步到 https://gitee.com/leoyaobo/ni-ma-store 。工作流 `Sync to Gitee` 在 main/标签推送、Release 发布或编辑时触发，也可从 Actions 页面手动 Run workflow。任务在 GitHub 执行，日常无需 agent。

## 凭据与范围

在 GitHub Actions repository secrets 配置 `GITEE_TOKEN`，或兼容现有 `GITEE`。该令牌只通过环境变量交给任务，Git 推送使用临时 askpass，Gitee API 写操作使用请求体，不把令牌写入仓库或 URL。GitHub token 权限仅 contents:read；不在 Pull Request 上运行带凭据同步。

NiMa 普通推送 main 与原标签。市场因 Gitee 社区版 Git 单文件50MB限制，使用独立 main 源码快照：复制50MB以内的源码、文档与清单；.phk/.dmg等已打包二进制不进入Git快照，保留原始清单/签名字节；在 .gitee-mirror.json 记录 GitHub 源提交、文件摘要及未放进 Git 的大资源清单。市场不推含大文件的原 Git 历史/标签，已上架完整 .phk 仍通过 Release 附件提供，包本身不裁剪。作者工程的原始二进制资源仍保留在GitHub，本次不会声称它们也已进入Gitee Git。两种模式都不强推、不删除历史；若镜像被手动修改则停止，避免覆盖。

## 附件与验证

NiMa 按原版本标签同步当前 channels 正式/测试清单使用的 Release，以及触发发布/编辑事件的 Release；不在每次提交时重传全部历史安装包。NiuMaStore 依据 `apps/catalog.json` 的已上架条目，为每个应用版本创建 `app-应用UUID-构建号` 的 Gitee Release，上传原 .phk；投稿目录不会被作为上架发行包发布。

Git 仓库中的目录、清单、审核凭据和签名字节完整保留；同步不会改写清单内的 GitHub 下载 URL，不导出本机签名私钥。客户端/市场的镜像选择、地址映射由访问逻辑负责人实现，不能仅靠同步宣称客户端已支持 Gitee。

上传前校验摘要和大小，遵循当前普通仓库单附件100MB上限。上传后匿名下载并比对SHA-256；已存在同名不同内容附件时停止，不覆盖。实测 GitHub runner 至 Gitee 上传约36KB/s，大附件上传允许每包最多90分钟等待；市场任务整体上限200分钟；任务仅在所有目标附件验证通过后显示 PASS。失败可在修正原因后重新运行；POST失败可能已创建对象，重跑会先检查现有Release/附件。

Gitee可通过标准公开API读取Release及其附件：`/api/v5/repos/leoyaobo/ni-ma-store/releases/tags/标签`，再按发行ID查询 `releases/ID/attach_files`，使用附件中的 `browser_download_url`。同步任务日志逐个输出已校验的附件名、摘要与公开下载地址；token不输出。

手动补同步：GitHub仓库 → Actions → Sync to Gitee → Run workflow → main。令牌过期、超出附件/仓库配额、网络失败等会使运行变红，需要维护处理；不会让agent自动改产品代码。
