# AirCodex 架构

## 运行形态

AirCodex 是一个非沙盒、单进程的原生 macOS App。AppKit 管理可靠的窗口和菜单栏生命周期，SwiftUI 负责主要 GUI；常驻输入服务是同一进程内的对象，不安装守护进程或系统扩展。

```mermaid
flowchart LR
    K["Air75 V3 / BLE"] -->|"IOHID input value"| H["HIDMonitor"]
    H --> M["InputMatcher"]
    M --> R["AppModel / Action Router"]
    E["CGEventTap"] -->|"time correlation"| R
    R --> S["ShortcutExecutor"]
    R --> A["CodexDirectService / CDP"]
    S --> C["Codex Desktop"]
    A --> C
    A -->|"模型: app-server / composer setter"| C
    A -->|"推理: editor semantic controller"| C
    C -->|"匹配响应 + 只读渲染状态"| A
    R <--> P["Atomic JSON Profile"]
    R <--> U["SwiftUI GUI"]
    R -->|"suppression snapshot"| E
```

## 状态所有权

| 状态 | 唯一真源 | 说明 |
|---|---|---|
| 硬件连接 | `HIDMonitor` 当前枚举结果 | 只接受 Air75 V3 的 Bluetooth LE 接口 |
| 控制签名与动作 | `MappingProfile` JSON | 原子写入，六个按键槽位与旋钮三种手势统一管理 |
| Codex 当前模型/推理强度/速度模式 | 当前本地任务或新任务编辑器的只读渲染状态 | 必须等设置调用完成并回验目标值；发送动作本身不是状态确认 |
| Codex 目标模式 | 当前可见编辑器的独立 Goal 控制器 | `onOpenGoalEditor` / `onClearGoal` 双向切换；不等同于 Plan Mode |
| 事件消费规则 | AppModel 生成的不可变快照 | Event Tap 回调不访问 SwiftUI 或执行异步操作 |
| 权限 | TCC 实时查询 | GUI 只展示查询结果，不自行伪造授权状态 |

## 输入路径

`HIDMonitor` 使用 `IOHIDManager` 的非独占打开模式，只注册设备加入、移除和输入值回调。设备筛选条件为 NuPhy Vendor ID/Product 名称，最终还要求 HID transport 为 Bluetooth LE。

学习时，App 捕获下一个非零 HID 值，以 usage page、usage、report ID、element cookie、value、逻辑范围和设备指纹组成签名。随后在 20 ms 相关窗口内查找最近的 CGEvent key-down，建立可选的系统事件签名，用于抑制音量、翻页等原始副作用。重复 HID 签名会被明确标红，不能被当作“六个独立控制已验证”。

运行时只对已学习的 HID 签名路由动作。普通按键使用 35 ms 去重，旋钮使用 8 ms 防抖并保留快速刻度；推理强度旋转动作另以 30 ms 窗口累计，只合并同一物理刻度的 HID 短突发。连续旋转采用“最新累计值优先”，不会为每个中间刻度排队等待长请求。

## 事件抑制安全性

Event Tap 使用 active tap 才能消费已映射事件。回调只执行解析、加锁读取小型快照和纯函数 `SuppressionEvaluator`，不会访问 Codex 渲染层或写文件。规则同时检查：

- 全局映射是否启用；
- 系统事件签名是否已由学习过程建立；
- 消费策略是保留、动作执行时拦截还是始终拦截；
- 作用域是 Codex 前台、Codex 运行或全局。

Tap 被系统因超时或用户输入禁用时会立即重新启用。暂停映射或退出 App 后，键盘恢复原行为。

## Codex 控制

公开快捷键优先，通过 `CGEvent` 发送到已激活的 `com.openai.codex`：新任务、Quick Chat、侧栏、Review、终端、任务搜索和当前任务查找。快捷键默认值来自 Codex Desktop 文档，Profile 支持将来覆盖。

模型按编辑器状态走两条明确路径：已有本地任务时，通过 `electronBridge.sendMessageFromView` 将 `mcp-request` 交给 app-server，调用 `thread/settings/update`；新任务尚无服务端 thread ID 时，定位 Codex 编辑器内部的直接模型设置函数，同时写入新任务草稿/默认配置并等待其 Promise 完成。

主对话与侧边对话可能同时挂载各自的 composer。Direct Bridge 为每个 composer 分配仅存在于当前渲染进程内的稳定 token，并从其 React 语义属性读取独立 conversation ID。目标解析优先采用最近一次 `pointerdown`/`focusin` 所属的 composer；首次连接没有交互记录时采用当前焦点，再回退主对话。点击消息区或切换侧边标签时，会通过唯一包含该 composer 的面板祖先和点击位置恢复目标；鼠标悬停不改变活跃态。

每次直接动作开始前都重新解析活跃 composer，随后把 token、主/侧位置和任务 ID 一起锁入本次控制上下文。模型、推理、速度与目标控制器都只在该 token 对应的 React 子树中查找；动作后的读取也显式指定同一 token。用户在动作执行期间切换界面不会把本次回验重定向到另一个对话，下一次物理输入才采用新的活跃 composer。原 composer 已卸载时动作失败关闭，不回退到第一个可见编辑器。

推理强度是高频旋钮动作，不再复用上述长请求链。AirCodex 直接调用当前编辑器自身的 `onSelectReasoningEffort` 语义控制器；切入 Ultra 时则改用同一编辑器的 direct setter，避开可能出现的权限确认弹窗。随后以 20 ms 间隔做最长约 220 ms 的只读回验。普通档位实测渲染状态通常在约 10–12 ms 内更新；即使 Codex 忙碌而错过短确认，也只报告该次超时并保留最后一次有效桥接上下文，不会把后续旋钮输入拖入约四秒的重新探测。整个过程只通过监听 `127.0.0.1` 的 Chrome DevTools Protocol 执行，不点击 DOM 或 Accessibility 控件，也不打开推理菜单。

速度模式复用同一编辑器的 service-tier 控制器，将 `priority` 与普通层级直接切换，并回读 `selectedServiceTier` 确认结果。目标动作动态定位 `onOpenGoalEditor`、`hasGoal` 与 `onClearGoal`：当前没有目标时开启，已有目标时清除关闭；若处于 Plan Mode，开启前先调用 Codex 自身的默认模式 setter。两者都只调用当前渲染树中的语义控制器，不点击菜单项。

AirCodex 不根据 Codex 版本号决定兼容性。启动和重新连接时会实际验证渲染层桥、当前活动的主/侧本地任务或 `home`/新任务草稿路由、`model/list`、Sol/Terra/Luna 目录、模型/推理 setter，并分别探测速度与目标控制器。模型、推理和速度动作必须在调用后回读状态；目标动作必须确认目标 composer 与目标控制器仍然有效。任何必需能力不成立时，对应动作进入 `incompatible`，在 GUI 中给出原因并停止执行。主任务 ID 优先来自当前 composer/路由与当前侧栏项的语义属性；侧边任务 ID 来自侧边 composer 自身，旧版 `/local/` 路由只作为主任务兼容读取路径。新任务识别不伪造 thread ID；设置值由首次发送创建的任务继承。不存在 AX 点击回退。Codex 若不是由 AirCodex 以本机调试参数启动，GUI 会先提示用户确认重启。

用户也可以显式开启自动接管。AirCodex 只响应自身已经运行后收到的 Codex `didLaunch` 通知，先给现有启动流程一个短暂的调试端口探测窗口；端口仍不可用时，才优雅终止这个刚创建的 PID 并带本机 CDP 参数重新打开。接管状态机按 PID 去重，并在托管重启期间关闭再次接管，避免 LaunchServices 通知形成循环。AirCodex 启动前已经存在的 Codex 进程不进入自动路径，仍由用户决定是否重启。

## GUI

主窗口使用 AppKit 强持有，关闭窗口不会结束输入服务；菜单栏只提供快捷入口，不是主交互。SwiftUI 页面包括：

- 控制台：深色工业风键盘舞台、设备与 Codex 状态、六个动态热点和旋钮状态；
- 设备诊断：九种物理控制的学习、清除、原始 HID/CGEvent 事件、重复签名与抑制测试；
- 权限与启动：Input Monitoring、Accessibility、开机启动、更新和隐私说明。

键盘使用透明 clean plate PNG；背景、边缘渐变、模糊、发光和热点均由 SwiftUI 代码绘制，不烘焙进底图。

设备诊断顶部还提供 Phase 0 GO/NO-GO 门禁。其证据是会话级状态，不从日志文案反推：必须检测到 BLE 设备、授予两类权限、学习九个唯一签名、建立至少一个 HID↔CGEvent 关联、实际由映射规则抑制事件、验证 Direct Bridge，并分别完成一次模型和推理强度的“匹配响应 + 渲染状态回验”。手动“拦截下一事件”只证明 Event Tap 在线，不计作映射抑制通过。

## 持久化和并发

`MappingRepository` 是 actor，负责 JSON 编解码与原子保存。AppModel 限定在 MainActor，HID/Event Tap 回调先采集最小记录，再投递到 MainActor。Event Tap 的同步决定只依赖锁保护的值类型快照，避免阻塞系统输入线程。

配置采用带 `schemaVersion` 的结构；当前版本为 1。用户没有要求旧版兼容，因此仅维护当前 schema，不引入历史迁移耦合。
