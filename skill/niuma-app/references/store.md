# 以作者身份投稿

离线网页、原生菜单开关（如防止休眠）和原生窗口（如 PDF 转换）均可投稿。托管窗口需要 NiMa 构建 27。其他原生应用在快乐马构建 24 起可从市场安装或更新；审核者在 macOS 上核对源码、权限、签名及实机试装结果。作者明确决定分享当前版本后再执行。在 NiuMaStore 的[投稿入口](https://github.com/leoyaobo-bot/NiMaStore/tree/main/submissions)核对目录规则。作者可以只准备材料，稍后自行发起投稿。[NiuMaStore](https://github.com/leoyaobo-bot/NiMaStore)

1. 使用小写 UUID，在 `submissions/<应用UUID>/` 准备以下材料。
   - `README.md` 写明应用 UUID、构建号、公开作者指纹、打包步骤和两条带预期结果的试用步骤。
   - **已有独立仓库**：在 README 中填写审核者可访问的固定提交链接（如 `https://github.com/OWNER/REPO/commit/<完整提交SHA>`），省略 `source/`。核实该提交包含构建此包用到的改动。指向仓库首页、分支或浮动标签的链接无法定位本次构建。
   - **没有可审阅的固定提交**：将对应版本源码和所需构建文件放入可选的 `source/`。两种方式择一即可；作者只想本地使用时，跳过整个投稿步骤。
   - 附上实际试装的 `<应用UUID>-<build>.phk` 和 `CHANGELOG.md`。市场图标随签名包提交。作者在打包前将 `icon.png` 与 `manifest.json` 放在同一目录。私钥和个人测试数据留在本机。应用涉及广告或支付时如实披露。
2. 核对参与投稿的 GitHub 登录身份。使用 CLI 时运行 `gh api user --jq .login`，网页投稿则查看当前头像下的账号。以作者本人的账号创建 Fork、分支和指向 leoyaobo-bot/NiuMaStore 的 Pull Request，改动范围限本应用。只有维护者账号登录时，交给作者切换身份或自行提交。作者署名可以是笔名；修改 Git 提交署名不会改变 PR 的账号归属。
3. 核对 PR 页面上的作者、目标仓库、包和构建号，把链接交给用户，标明“已投稿，待审核”。通过后由维护者发布 `apps/<应用UUID>-<build>.phk`、从已验签的包提取可选图标到 `apps/<应用UUID>/icon.png` 并签署 `apps/catalog.json`。确认上架时，在兼容宿主中刷新市场、找到对应作者与版本并实装，再报告结果。
4. 后续更新由原投稿账号发起，复用 UUID 与签名，增加 build，附更新说明并核对源码链接或快照与新版一致。申请下架也引用原投稿记录。
