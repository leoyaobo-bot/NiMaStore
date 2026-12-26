# 资源下载器 · 源码

macOS 原生浮动面板：粘贴一条 HTTP/HTTPS 链接或分享文案后自动解析，显示真实网页标题；有视频只展示视频，否则展示正文图片，封面忽略，统一勾选下载。视频或正文图片使用单行列表，96 pt 资源行，最大 112 × 80 pt 的等比预览、名称、清晰度及大小对齐；标题与无文字全选框同行、过长尾部省略，不重复显示链接；最多约5行，列表可滚动且底部操作保持可见；默认保存至本机 Downloads，可改目录。封面从结果与队列排除。

**无Esc按钮或Esc退出快捷键；仅通过关闭按钮或Cmd+Q主动退出。下载中提示确认（默认继续下载），确认退出才取消后台任务并退出。不退出快乐马。** 不占用系统 Command+Space。

## 构建

普通使用者不需要安装 Python、Homebrew、ffmpeg 或 Deno，引擎在资源镜像中随包提供。开发构建需要 Swift 命令行工具、Python3、OpenSSL3。

```sh
./scripts/build.sh --app         # build/ResourceDownloader.app
./scripts/build.sh               # build/UUID-build.phk
./scripts/test.sh                # 真实引擎、本地HTTP、混合资源及布局测试
python3 scripts/verify_package.py # 验证签名、恢复.app并实际自检随包引擎
```

从本 source/ 目录执行。打包默认使用仓库根目录的 `sdk/phk.py`。单独复制源码时，请把 `SKILL_DIR` 设为包含该文件的 SDK 目录绝对路径。默认沿用作者设备的 ~/.happyhorse/author.pem 签名，不复制私钥进工程。可使用 MEDIA_BUILD_DIR、MEDIA_PACKAGE_OUTPUT 指定临时验证输出。自定义包路径时运行 `python3 scripts/verify_package.py 包路径`。测试默认只读挂载随附镜像，也可用 `MEDIA_ENGINE_DIR` 指定引擎目录。

Resources/MediaEngines.dmg 已包含可执行引擎。若要从官方来源重建资源镜像，还需要 curl、gpg、make，运行：

```sh
python3 scripts/prepare_engines.py
```

脚本核验 yt-dlp、Deno 发布校验值；FFmpeg 从官方 PGP 签名源码构建最小 LGPL 版本，不使用系统 Homebrew 库或之前试验的 nonfree 构建。详见 THIRD_PARTY.md、scripts/engines.lock.json 和镜像内 FFmpeg.README。资源镜像使用ULMO/LZMA压缩，以私有临时挂载点只读挂载，退出时卸载。

## 边界

- 首版用 yt-dlp 解析视频，并扫描网页公开资源及小红书公开 note state 补充图片；两种结果合并，支持同页多个视频的精确选择和 HLS 实际下载合并。
- 不承诺任意平台、任意链接成功。平台改版、登录、地区/网络及 DRM 会影响结果。没有读取浏览器账号、Cookie 或解密 DRM 的能力；快手支持公开作品短链接和分享文案，红果尚未编写专用适配器。
- 网页中的播放器嵌入页面不作为可下载视频；未知错误页不伪装保存成图片/视频。文件名规范化，同名文件自动避让，不覆盖用户已有文件。
- 解析资源数量、响应体和运行时间设有上限。默认最高可用质量，选择其他清晰度后仅下载对应资源。
- 应用具有 native.application 权限，以当前用户权限访问网络及所选目录。只对拥有或获授权保存的内容使用。
- 不读取或修改快乐马宿主源码、应用包和私有安装记录；不随本次开发自动投稿或发布。

本地用户链接、实际下载样本、完整探测记录只保存在工作区 work/media-capture/，不进入源码。

窗口启动回归：`python3 scripts/verify_window.py`。需要本机图形会话；验证面板存活、Esc不退出及实际Command-Q事件退出，包验证也覆盖恢复后的窗口路径。

B站BV视频在引擎失败时可走系统URLSession公开接口补救，限完整单文件、非付费/试看/DRM。可选在线片段验证：显式编译`Tests/BilibiliPublicSmoke.swift`，参数为引擎目录、视频链接、片段文件；仅读取1MiB，不保存签名URL或Cookie。

下载退出保护：`python3 scripts/verify_download_exit.py`。需要图形会话，以模拟下载状态驱动真实AppKit窗口/确认框，覆盖Esc忽略、继续下载、确认退出和挂载清理；PHK验证也执行该测试。

下载进度：MediaService.download可选transfer回调上报DownloadTransfer，原生fetch按0.2秒节流（64KiB检查点）计算字节/秒，引擎增量读取progress-template事件；未知总量返回nil，后处理阶段不显示网络百分比。界面按当前文件/媒体流展示，非整批累计百分比。

当前build12已将背景行进度/完成文件操作正式实现：DownloadTransfer.resourceID对应资源，download的didSave回调在单项最终文件移动完成后、下一项开始前await通知，UI按资源保存状态与真实路径；迟到进度不覆盖完成状态，取消/部分失败保留已完成文件。默认应用打开与Finder定位在用户点击图标时调用，不在测试中打开外部应用。

build13统一优先级：MediaAnalysis.orderedResources有视频时仅返回视频，否则仅返回正文图片；analyzeCandidates在结果出口应用同一策略，封面-only抛出明确错误。原始解析器仍识别封面，供排除与去重使用，不将其返回给正式界面。

build14：`MediaSupport.swift`统一解析重试和UserMediaFailure文案。MediaService.analyze包裹完整引擎/公开接口/HTML降级流程，初次+3次重试，等待1/2/3秒；取消令牌阻止等待后的旧请求。引擎解析层重试设为0，避免叠加。MediaDiagnostics记录脱敏技术原因，默认Library/Logs/ResourceDownloader，目录700/文件600，1MiB+一个备份；测试通过MEDIA_DIAGNOSTICS_DIR隔离。AnalysisRetryTests与真实HTTP集成覆盖成功恢复/耗尽/等待期取消和日志脱敏/权限/轮转。

build15：bilibiliVideoURL严格识别B站BV路由并规范化主域名；引擎失败后对fetch返回的实际重定向地址再次尝试原生备用解析，保留p参数。preferredAnalysis/htmlFallbackAnalysis拒绝明确BV视频页的图片-only结果，使失败进入统一重试。原生失败诊断写入脱敏日志。实际短链故障注入及回归见work/media-capture/bilibili-shortlink-fix（工作区私有记录）。

build16：analyzeEngine 共用引擎调用；analyzeURL 在原链接失败后，用 fetch 的 HTTP 最终地址重新调用一次引擎，再走原生备用与 HTML 扫描。每轮原始与最终地址各至多一次，外层仍首次加3次重试。pageExpectsVideo 对严格域名边界的视频路由或页面视频声明拒绝图片-only结果；明确视频失败不误归为Unsupported URL。真正图文保留图片。
本地HTTP回归验证多跳、p参数、最终地址恢复，以及视频声明无视频时4轮/8次引擎调用。实际平台结果见工作区 work/media-capture/unified-shortlinks/live.log 和 REPORT.json。

build17：douyinFallback以手机User-Agent读取公开iesdouyin分享页，parseDouyinShare仅取videoInfoRes/item_list中aweme_id匹配的条目；status非0、无匹配视频、私有/试看/DRM及非HTTP播放地址均拒绝。复用平衡JSON扫描解析_ROUTER_DATA，不执行脚本。平台提供的play_addr按原样直下，大小未知不虚构。
MediaOperation额外拥有TLS1.2兼容会话，fetch只有URLError.secureConnectionFailed才尝试，取消/证书错误不触发；全部使用系统默认信任校验。engineFailure区分fresh cookies与必须登录。单测覆盖解析、ID/域名边界、受限状态、安全URL与TLS错误分类。实际短链完整下载/ffprobe证据在工作区work/media-capture/douyin-fix。

build18：ResourceListRow视频与图片共用Thumbnail，ThumbnailCanvas支持film占位；task绑定previewURL并清空旧图。parseDouyinShare只从cover.url_list选择HTTP预览，资源仍只有视频。VideoCoverTests使用真实HTTP图片与真实NSWindow/NSHostingView检查像素，验证视频缩略图、同ID更换URL/清空封面和56px高度；像素按颜色占优而非精确RGB判断以适配macOS色彩配置。

build19历史（build20已删除本节相关代码）：WeChatOnlineResolver.swift使用隔离WKWebsiteDataStore.nonPersistent，仅针对合法视频号短链/预览id；调用用户指定站点自己加载的签名库与正常quick解析，未复制其实现。75秒单轮超时，外层仍首次+3次重试；MediaOperation.onCancel取消在线Task，resolver清理WebKit/消息处理器防循环引用。主框架和securityOrigin校验防跨站消息。失败仅日志通用阶段，不记原始payload或签名URL。

在线响应必须error0、HTTP资源、Base64且<=256KiB头部掩码；额外enurl/DRM/试看/私有标记拒绝。MediaResource.headerMask仅内存携带，直下后原位还原文件头且验证ftyp，再移动到最终路径；资源仍为单视频。未使用接口file_size作为实际大小。WeChatResolverTests和真实HTTP掩码视频回归验证与原始电影字节一致；实际服务完整下载及ffprobe证据在工作区work/media-capture/weixin-video。

build20：删除WeChatOnlineResolver.swift、服务专用headerMask/restoreVideoHeader及在线取消回调；视频号回归原有通用解析入口，未加入其他解析网站。删除该服务专用测试，保留所有有效下载/解析/重试/UI回归。工作区work/media-capture/weixin-direct/remove-vendor/check.py检查正式源码和构建可执行文件无该站点/quick/AlgoSign/旧类残留。自研免登录视频号暂未成功，后续仅以可重复直连证据推进。

## build21 腾讯视频与手机分享

`Sources/TencentVideo.swift` 识别腾讯手机分享 VID。官方网页备用解析使用临时 WebKit 会话，仅读取原始 VID、当前视频、下载标志、完整时长匹配的未加密 MP4。仅打开匹配视频的腾讯网页，退出时释放页面。没有第三方解析服务配置。主引擎产生的腾讯 HEVC MP4 若以 hev1 标记而无法由系统播放，会使用随包 FFmpeg 流复制为 hvc1，再验证可播放性。下载中的取消行为及同名文件处理适用于这一步。

`Tests/TencentVideoTests.swift` 覆盖手机链接、近似域名、错误 ID、试看长度、DRM、CDN、微信口令和混合分享文本。
