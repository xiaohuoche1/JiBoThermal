# 季伯温控/120hz 0.2.1

- 温控锁亮度：户外发热时系统压暗屏幕，插件把亮度拉回锁定值，并可关闭自动亮度、伪装温度状态、直写背光
- 120Hz 锁定：全局开关，或只对选定应用锁定；目标帧率 60/90/120 可选
- 设置页：橙紫渐变头图卡片（实时温度状态 / 亮度 / 最高刷新率）、应用勾选列表，底部附季伯软件源、QQ 群入口

## 出包
GitHub Actions → Build JiBoThermal（macOS 矩阵）。产物：
- JiBoThermal-0.2.1-test-rootless.deb（无根）
- JiBoThermal-0.2.1-test-roothide.deb（隐根）

源站：https://xiaohuoche1.github.io/jibo-repo/
支持 iOS 15.0–17.3.1（120Hz 锁定需 ProMotion 机型；锁亮度全机型可用）。
