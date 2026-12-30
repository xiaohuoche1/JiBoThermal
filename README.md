# 季伯温控/120hz 0.2.6

## 功能
- **温控锁亮度**：户外发热时系统会压暗屏幕，插件把亮度拉回锁定值；可关自动亮度、伪装温度状态、直写背光
- **120Hz 锁定**：全局或按应用单独锁定；目标帧率 60/90/120 可选
- **设置页**：橙紫渐变头图（实时亮度/电池温度/温度状态/最高刷新率 + **运行状态心跳**）、应用勾选列表、赞助与源入口

支持 iOS 15.0–17.3.1，rootless / roothide 双包。120Hz 需 ProMotion 机型。

## 0.2.6 修复（相对 0.2.5）
| # | 症状 | 根因 | 修法 |
|---|---|---|---|
| 1 | 「关闭自动亮度」从不生效 | 方法名写错：`setPropertyForKey:value:` 不存在 | 改 `setProperty:forKey:`（BOOL 返回） |
| 2 | 改设置没有反应 | 只有 CurrentUser，设置 App 与 SpringBoard 各读各的容器 | 统一 `kCFPreferencesCurrentUser + AnyHost`（cfprefsd 标准通道） |
| 3 | 亮度不拉回 | `NSTimer scheduledTimer` 在 `%ctor` 里挂到未启动的 runloop，且非主线程 | 改 `dispatch_source` 挂主队列，锁屏/低电量不被挂起 |
| 4 | 亮度自己来回抖 | `setBrightness:` hook 内再写 brightness，通知回来又触发 | 差值阈值 0.01 + 回调 0.3 秒节流 + 0.25 秒结果缓存 |
| 5 | 视频/动画变卡 | `CADisplayLink` 把 24/30 帧也硬拉 120 | 只处理原本 `>= 60` 的请求 |
| 6 | 装完不知道有没有生效 | 全程无任何反馈 | SpringBoard 回写心跳到独立诊断域 `com.jibo.thermal120.diag`，头图显示 ✅/⏸/🔴 |
| 7 | 刷新率检测结果不可信 | 设置 App 也被 hook 了 | `com.apple.Preferences` 内不伪装温度、不改亮度、不改帧率 |
| 8 | 图标行错位、点击无效 | ① `_specifiers[row]` 当扁平索引（分组后必串行）② 自定义 cell 不是 `PSButtonCell` | ① 走 `specifierAtIndexPath:` ② 继承 `PSButtonCell` |
| 9 | 自保护误杀 | 60 秒清零把刚触发过的计数也抹了 | 触发过就不清零，设置页可手动清 |
| 10 | 恢复默认清不干净 | 逐键 `SetAppValue(key, NULL)` | 改整份替换：读出旧键 → 作为 keysToRemove |

## 核心实现要点
```
JBBrightnessAllowed  = 是SpringBoard && 温控开 && 锁亮度开 && 未静音
                     && !(安全阀 && 真热>=Serious)
                     && !(低电量不锁 && 低电量) && !(息屏不锁 && 息屏)
                     && !(仅插电 && 未插电)

JB120Target          = 120开 && (单应用配置 ?: 全局?目标帧率:0)
                     && !(只前台 && 在后台) && (低电量 ? min(,60) :)
                     && (发热降帧 ? Serious→min(,60) / Fair→min(,90) :)
```

## 出包
GitHub Actions → Build JiBoThermal（macOS 矩阵）：
```
JiBoThermal-0.2.6-test-rootless.deb
JiBoThermal-0.2.6-test-roothide.deb
```

源站：https://xiaohuoche1.github.io/jibo-repo/
