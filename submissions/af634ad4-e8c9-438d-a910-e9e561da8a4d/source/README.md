# 禁止休眠源码

维护入口为本目录，投稿材料及唯一当前PHK在父目录。Swift实现系统和屏幕两项防空闲休眠断言，成功后发R，stdin EOF释放；异常退出由系统回收。

- native/：Swift源码及build2清单。
- scripts/phk.py：随材料提供的公开SDK打包器。
- tests/：真实macOS进程及包完整性验证。
- prototype/：交互原型，仅模拟，不控制系统。

在本目录运行：

```sh
python3 scripts/phk.py pack native ../af634ad4-e8c9-438d-a910-e9e561da8a4d-2.phk
python3 -m unittest discover -s tests -v
python3 tests/verify_package.py ../af634ad4-e8c9-438d-a910-e9e561da8a4d-2.phk
```

需要Python3、OpenSSL3和Swift命令行工具。使用工程外的原作者密钥，保持UUID；功能变化需递增build。屏幕与系统均保持唤醒，不承诺阻止合盖、手动或低电量强制休眠。
