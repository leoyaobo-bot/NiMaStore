# PDF 转换工具工程约定

- 从本目录开发、打包及验证 PDF 工具。平台源码不作为编译输入。
- 首次转换即支持离线。清理产物时保留 Resources/OfflineOffice.dmg 和 Resources/LegacyOffice.dmg。用户本地样稿已移出投稿目录，位于工作区 work/local-project-data/pdf-conversion/work/local-fixtures/pdf；独立构建与默认测试不得依赖这些样稿，请勿上传。
- 修改界面前阅读 DESIGN.md。运行 scripts/test.sh 验证转换。
