# 应用架构：同一个应用，明确的接线点

NEU-Lumen 保持现有的 UIKit、SwiftUI、Observation、主应用 target 和 WidgetKit 扩展。不引入第三方框架，也不靠多加一层转发来证明“分层”。这个约定回答三个问题：新代码放哪、谁持有状态、怎么防止依赖倒流。

## 运行时地图

| 责任 | 入口及边界 | 不负责 |
| --- | --- | --- |
| 启动与场景 | `App/NEULumenApp.swift` 创建进程级 `AppEnvironment`、注册 App Intent 依赖；`CampusRootController` 管登录/主界面的切换和场景生命周期。 | 目录检索、网络协议、页面内筛选。 |
| 应用装配 | [AppEnvironment](../NEU-Lumen/App/Composition/AppEnvironment.swift) 维持既有 session、repository 和系统服务身份；[CampusTabAssembly](../NEU-Lumen/App/Composition/CampusTabAssembly.swift) 接出首页、课表、服务、学习、我的五个根；[CampusActivityAssembly](../NEU-Lumen/App/Composition/CampusActivityAssembly.swift) 构造系统入口打开的具体页面。 | 再造一个会话、页面缓存或“什么都能调用”的新容器。 |
| 导航 | [CampusActivityRoute](../NEU-Lumen/App/Routing/CampusActivityRoute.swift) 只解释 URL、返回选栏/学习分区/目的页的值，`AppTab` 定义五个 tab 的稳定顺序。外部 scene 入口先校验，App Intent 走原来的内部通道。`MainTabView.swift` 中的控制器仍执行滚动恢复、弱引用、关闭回调与展示。普通页面间导航继续用 `AppDestination`、`CampusHostedNavigation`。 | 路由解析时读 session、调服务、构造控制器或展示界面。不要把内部 URL 消费规则误作外部 URL 放行规则。 |
| 功能与 UI | `Features/Home, Schedule, Services, Grades, Profile` 对应主 tab；`Login, Academic, Card, LiveActivity, Web` 拥有各自的体验。`Features/Shared` 只承载已有跨功能业务视图；可重用且不懂业务流程的控件属于 `Components`。 | 功能代码直接构造另一个功能的内部页面、HTTP 客户端或账号仓储。不要把导航写进通用控件。 |
| 业务状态/用例 | `Core/Services` 保存活动账号下的状态、刷新、取消、缓存有效性和系统适配。已有完整的存储者无需包一层新缓存。例如 `PortalRepository` 仍负责业务快照；后台刷新弱持有自己的 `CampusBackgroundContext`，而非反向查找应用容器。 | UI 布局和跨功能展示。不要仿造历史大仓储，把无关用例继续追加到同一类。 |
| 值、I/O | `Core/Models` 放可独立运算或解码的值和规则，`Core/Support` 放与功能无关的少量原语；网络读写属于 `Core/Networking`，钥匙串、数据库、文件属于 `Core/Persistence`。门户基础地址由模型端的 `CampusPortalOrigin` 给出，模型不再依赖网络客户端。 | 纯模型不得操作文件/网络/界面；一个网络解码器也不应知道哪个 tab 展示它。 |
| 扩展 | `NEU-LumenLiveActivity/` 是独立 target。Xcode 显式编入 `CampusWidgetSnapshot`、`DynamicIslandActivityAttributes`、`LiveActivityPresentation`、`LiveActivityExpandedContent` 和 `OpenCampusPageIntent`。扩展通过既有摘要、活动数据和 intent 合同与 app 协作。 | 在扩展创建 app 的仓储、持有页面、扩大共享数据范围。新增共享源需单独审查 target membership、隐私和兼容性。 |

### 状态与依赖怎么定

- **进程/账号：** AppEnvironment 只负责把同一个 SessionStore 交给仓储、注册原有回调；SessionStore 持有身份和 epoch。异步操作照旧校验账号/epoch，不能单靠页面仍在屏幕上判断是否该写回。
- **场景：** scene phase、tab 选择、tab bar 隐藏请求和展示中的控制器各自归既有场景对象。装配器不保留第二份导航状态。相同路由再次到达也不能擅自去重。
- **页面：** 搜索词、筛选和选中行可由页面持有；网络事实及持久化设置不得复制为页面的权威状态。UI 要写数据，只向注入的能力对象发送动作。
- **接口跟随消费者要求。** 需要替代或隔离的边界才建协议。协议声明在相应的 Core 层，业务接口保持窄；在 App/Composition 为现有实现做绑定。纯值直接传，非必要不要引入通用 Container、事件总线或全局 ServiceLocator。

## 可以照着写的真实功能：小组件共享设置

1. **定义需求而非抽象整个仓储。** [WidgetSharingSettingsAccess](../NEU-Lumen/Core/Services/WidgetSharingSettingsAccess.swift) 只提供 `widgetSharingEnabled`、`widgetSharingError`、`setWidgetSharingEnabled(_:)` 和异步的 `ensureLoadedForCurrentUser()`，遵守主线程隔离。
2. **绑定现有所有者。** [WidgetSettingsBinding](../NEU-Lumen/App/Composition/WidgetSettingsBinding.swift) 声明现有仓储符合该协议；无需再建仓储、转发状态、迁移 key 或写新缓存。
3. **注入、观察、执行动作。** [WidgetSettingsController](../NEU-Lumen/Features/Profile/CampusWidgetSettingsView.swift) 只持有协议。装配器把原来的 repository 引用传入，UI 监听开关与错误；用户操作仍到同一个对象。主应用仍按原时机加载账号数据。
4. **新增入口时在正确位置接线。** 现有 `neulumen://activity/widget-settings` → `CampusActivityRoute.Destination.widgetSettings` → `CampusActivityAssembly` → 控制器。个人页的既有内页入口继续使用相同构造器，不改返回栈。
5. **固定验收。** [Swift 用例](../Tests/WidgetSettings/main.swift) 检查同一个对象收到读写及 Observation 通知；[路由用例](../Tests/AppRouting/main.swift) 检查入口、缺失参数、重复参数和错误路径。界面与系统授权仍要经过原来的 Xcode/模拟器门禁。

## 下一个改动怎么落地

| 下一处 | 建议切入点 | 完成标准 |
| --- | --- | --- |
| 教务、成绩、课表 | 每次只从一个界面抽出它读取/修改的真实能力。按已有账号、学期、周键隔离；先不移动仍同时被几个用例持有的异步任务表。 | 查询是否合并、空数据、账号切换、旧任务迟到、缓存回退有可执行前后对照。 |
| 服务目录、Web、校园卡 | 把跨功能展示请求送到装配边界；保留 WebKit 实例、cookie 域、下载账号、支付查询和安全确认链。不要以扩大成员访问范围代替拆分。 | 每条既有导航和错误路径等价；观察顺序、返回栈和输入状态不变。 |
| 仓储、适配器与后台 | 从触发方定义能力，一段完整业务状态只移动一次。只有具备覆盖登录恢复、取消、写回与失败的测试，才拆 `PortalRepository` 内的状态和写操作。 | 一个权威持有者，没有额外 I/O，落盘格式与已发布版本兼容，并减少一条有名字的旧依赖。 |
| 扩展及设备能力 | 保持 target 共享白名单；新增字段先核对可选值/旧数据兼容，再测活动、快照、控制项。 | 设备与模拟器构建及已有扩展合同测试通过；不把主机单测当作真机验证。 |

本次已迁移全局接线、五 tab 根、系统活动入口、后台上下文、门户地址和上面的小组件用例；**没有重写每个功能内部，也没有拆散登录/支付的状态机**。旧的跨功能引用已逐条记在 [边界债务清单](../scripts/architecture/legacy-edges.json)。触碰相应业务时顺带消除已知逆向依赖，不能把例外搬到新文件或提高额度。分层是同一 Swift module 里的约定和自动守门，不是编译器访问隔离。

## 验证与评审

从仓库根目录运行；两项原生测试需要 `swiftc`，没有编译器的跳过不算原生通过：

```sh
python3 scripts/architecture/check.py
python3 -m unittest discover -s scripts/architecture -p 'test_*.py'
swiftc --version && python3 scripts/test_app_routing.py && python3 scripts/test_widget_settings_boundary.py
python3 -m unittest discover -s scripts -p 'test_*.py'
```

[守门规则与盲区](../scripts/architecture/README.md) 说明了可执行检查的范围。发 PR 时写清：状态所有者、依赖方向、变更前后同一批输入的结果、哪些平台尚未实测。原有包、夜间构建与正式发布仍由原工作流决定；架构门禁不发布产物。
