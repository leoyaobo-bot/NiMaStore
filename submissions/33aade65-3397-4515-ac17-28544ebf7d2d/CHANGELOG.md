# 变更记录

## build 26 / 2026-12-26

- 新增应用图标，供应用市场和已安装列表展示。

## build 25 / 2026-12-26

- 输入框提示新增快手，并说明可以粘贴链接或分享文案。

## build 24 / 2026-12-26

- 支持粘贴快手公开视频分享文案或短链接，识别作者、封面和视频尺寸，同分辨率优先下载高码率 MP4。

## build 23 / 2026-12-04

- 放大视频和图片的列表预览，按原比例完整显示，窄窗口自动收窄预览位。

## build 22 / 2026-12-02

- 输入框按短视频、图文和长视频网站排列示例，帮助用户选择已有解析记录的平台。

## build 21 / 2026-12-02

- 修复带 VID 的腾讯视频手机网页返回图片，将已知分享路径映射到相同视频。微信小程序口令提示改用网页链接。
- 引擎失败时可从腾讯官方播放器取得可核对身份、权限和完整时长的 MP4。修复部分腾讯 HEVC 下载在 macOS 默认播放器无法打开的问题。
- 爱奇艺国内和国际版已知视频页会拒绝仅含图片的结果。

## build 20 / 2026-12-02

- Removed the third-party WeChat resolver website, its WebKit/signing client, and service-specific header-mask download path.
- No automatic external-resolver fallback. Other platform parsers, compact list, previews, progress and retry behavior retained.
- Independent no-login WeChat parsing remains unverified; no working WeChat download support is claimed for this build.

## build 19 / 2026-12-02

- WeChat Channels share links use the user-selected sph.miuistore.com online resolver in isolated, nonpersistent WebKit.
- Validate response, restore the bounded per-file header mask and check MP4 before publishing a saved file. No account cookies imported.
- Keep upload-size metadata out of displayed download sizes; actual CDN bytes drive progress.
- Exact HTTP restoration and cancellation regressions; supplied link fully downloaded and ffprobe checked.

## build 18 / 2026-12-02

- Video rows display their cover thumbnail; missing or failed previews fall back to the film icon.
- Douyin public-share fallback preserves cover URLs without adding cover download items.
- Reused rows refresh/reset preview when the cover URL changes. Compact row and progress layout retained.

## build 17 / 2026-12-02

- Douyin anonymous mobile share fallback parses requested video from public router data; no browser cookies required.
- TLS handshake failure may retry using verified TLS1.2; certificate errors do not bypass verification.
- Fresh-cookie errors classified as platform verification rather than mandatory login.
- Sample shortlink: full 1,460,004-byte MP4 saved; H.264 video + AAC audio confirmed.

## build 16 / 2026-12-02

- Shared HTTP redirect recovery: retry the final URL with the same extractor before native/HTML fallback.
- Reject image-only results for known video routes and video declarations; preserve actual image notes.
- Tests cover multiple redirects, final query preservation and four failed rounds/eight engine invocations.

## build 15 · 2026-12-02

- 修复b23短链未进入BV原生备用解析的问题，使用HTTP重定向后的地址保留分P信息。
- B站视频页无视频时拒绝图片降级，触发统一重试，避免显示无关图片。
- 补充视频页图片误判、裸主域名规范化及域名边界回归；真实用户短链故障注入验证备用解析。

## build 14 · 2026-12-01

- 统一解析自动重试：首次失败后最多重试3次，递增等待并展示次数；取消/无效输入不重试。
- 不支持与解析失败使用友好提示，下载及启动错误不再展示技术细节。
- 本地脱敏诊断日志保留域名、阶段和次数，1MiB轮转，不上传。
- 本地真实HTTP验证第四轮恢复、耗尽、取消；完整回归通过。

## build 13 · 2026-12-01

- 封面不再进入展示结果和下载队列。
- 有视频时仅保留视频；无视频时才展示正文图片。只有封面的结果明确提示无可下载视频或正文图片。
- 解析结果出口、列表、全选数量和下载队列统一规则，新增混合/纯图文/封面-only及真实混合网页回归。

## build 12 · 2026-12-01

- 将此前原型正式实现：标题与无文字全选框同排，标题/资源名称单行尾部省略。
- 56px紧凑资源行、最多约5行，列表可滚动，底部操作保留；下载顺序与显示顺序一致。
- 删除顶部独立进度条，实测进度/速度对应资源行，淡色整行背景填充；未知大小/合并不伪造百分比。
- 单项保存完成即提供打开文件与Finder定位图标，后续下载/部分失败/取消均保留已完成项。
- 新增实际本地下载到UI状态的完整测试、真实窗口长标题/滚动与界面渲染检查，保留无Esc和下载关闭确认。

## build 11 · 2026-12-01

- 输入框默认提示改为用户指定文案：“粘贴链接地址，支持抖音、快手、哔哩哔哩、小红书、视频号等链接”。

## build 10 · 2026-12-01

- 删除Esc按钮和所有应用级Esc退出监听/回调，仅保留关闭按钮和⌘Q。
- 下载中的关闭确认保持；回归验证空闲Esc不关闭、Command-Q实际事件退出和下载确认清理。
- 本次仅移除Esc，最新背景进度/完成项操作等原型尚未同步至正式版本。

## build 9 · 2026-12-01

- 下载区显示实测字节进度、百分比和速度，并为进度区域预留布局空间。
- 支持原生直链及yt-dlp结构化进度；未知总量不伪造百分比，视频/音轨分流与合并阶段分别标识。
- 本地延迟分块已知/未知长度测试、真实yt-dlp/HLS进度和文件字节一致性测试通过；保留下载退出保护。

## build 8 · 2026-12-01

- 按确认原型改为统一单行资源列表，固定小预览、名称、画质及大小，支持全选和窄窗布局。
- 去掉标题下重复的源链接。
- 下载中忽略所有Esc入口并禁用可见Esc按钮；关闭按钮和⌘Q显示确认，默认继续下载，确认退出才取消任务。
- 新增列表实际渲染、窄窗布局与AppKit下载退出保护测试，恢复PHK后执行同样验证。

## build 7 · 2026-12-01

- 修复宽幅/竖幅原始图片撑开缩略图网格，图片与大小标签限制在单元内部。
- 竖屏视频显示完整宽高，避免1080×1920误标为1920p。
- 默认选项明确为“自动 · 最佳可用”，保持原有最佳质量下载策略。
- 新增真实NSHostingView宽/竖大图尺寸回归及离线网格渲染检查。

## build 6 · 2026-12-01

- B站主域名自动规范化为www，保留协议、路径和查询参数；其他域名不盲目添加www。
- 引擎失败时增加B站BV公开视频的系统网络补救，校验分P、完整时长、单文件以及付费/试看/DRM限制。
- 视频行及图片缩略图右下角显示文件大小；未知值不伪造。
- 获得视频直链时不再显示部分解析失败；只有图片时明确提示尚未获取视频。

## build 5 · 2026-12-01

- 支持省略协议的域名链接与分享文本，优先HTTPS，解析失败再尝试HTTP；显式指定的HTTPS不自动降级。
- 保留路径、查询参数及单链接约束，兼容分享文本中转义的协议冒号。
- 新增协议候选顺序、参数保留、多链接拒绝和本地HTTPS失败→HTTP成功的回归。

## build 4 · 2026-12-01

- 将YouTube“Sign in to confirm you’re not a bot”人机校验单独识别，避免误报为视频本身必须登录。
- 新增弯引号/直引号人机校验及年龄登录校验分类回归；不自动读取浏览器账号，不承诺风控请求可下载。

## build 3 · 2026-12-01

- 修复输入辅助窗口关闭时误触发整个插件退出：浮动面板仅由关闭按钮、Esc或⌘Q显式退出。
- 新增真实AppKit窗口生命周期与Esc事件回归，并对PHK恢复出的应用执行同样验收。

## build 2 · 2026-12-01

- 资源镜像改用ULMO/LZMA压缩，安装包从82,458,662缩至72,006,059字节（减少12.7%）。
- 所有引擎文件逐字节哈希保持一致，无运行时删减或依赖升级。

## build 1 · 2026-12-01

- 原生浮动面板，单链接粘贴自动解析；Esc退出独立应用并清理后台任务。
- 网页标题、视频清晰度、正文图网格、封面独立展示，统一勾选下载。
- 真实混合资源、多视频精确选择、HLS合并、下载取消、同名文件不覆盖。
- 捆绑 yt-dlp 2026.11.23、Deno 2.9.8、官方签名源码构建的精简 FFmpeg 8.0.1。
- 本地开发版本，未投稿、未发布；平台实测与宿主UI待验范围见README。
