# 0002 - 图形界面与系统扩展

- **状态**: Implemented
- **作者**: Mx-Iris
- **创建日期**: 2026-12-24
- **最后更新**: 2026-12-25
- **所属愿景**: 无
- **关联提案**: [0001](0001-mass-kill-guard-initial-design.md)（初始设计：命令行加后台服务），本提案换掉它的安装形态，拦截规则不变
- **实现分支 / PR**: `feature/app-and-system-extension`，已快进合进 `main`
- **配套文档**: [使用指南](../Guides/UsingMassKillGuard.md)、[实现说明](../Internal/MassKillGuardImplementation.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

把 MassKillGuard 做成一个 app：菜单栏图标看状态、放行一次、限时暂停；窗口里看每次拦截的详情、改设置。拦截改由系统扩展来做，用户在系统设置里允许一次，之后由系统负责开机启动和崩溃恢复。放行、暂停、改设置都要输密码，agent 做不到。命令行保留。先只给用户自己的两台 Mac 用，两台都关了 SIP（系统完整性保护），临时签名就够。

## 动机

第一版（0001）在虚拟机里试用没有问题，但用户认为日常使用还缺两样：

- **看不见**：在不在运行、拦过什么，只能敲 `mass-kill-guard status` 和 `log`；通知由「脚本编辑器」代发，点了没有反应，也不能从那里放行。
- **装法不正规**：`install.sh` 直接往 `/Library/LaunchDaemons` 放一个服务，系统设置里看不到它是什么、也没有像样的开关。系统扩展是 Apple 为这类程序准备的形态：要用户亲自允许，停用要密码，崩溃后由系统拉起。

## 前期调研

**现状代码**

- 拦截逻辑只有 `Daemon.run()` 一个入口（`Sources/mass-kill-guard/Daemon.swift:43`）：建 `GuardContext`，用 `EndpointSecurityClient` 注册 `.exec` 与 `.signal`，兜底都是放行。它和命令行混在同一个可执行 target 里，别的 target 用不了。
- 设置、放行、日志、状态都是 root 才能写的文件（`GuardPaths.swift`），改了立即生效，命令行直接写文件，不和服务通信。
- 比对正则的子进程是「启动自己、带 `evaluate` 参数」（`Evaluation.swift`），可执行文件路径取自当前进程。
- 通知经 `launchctl asuser … osascript` 发（`UserNotifier.swift`）。

**Apple 的规定**（出处：Installing System Extensions and Drivers；Debugging and testing system extensions；`com.apple.developer.endpoint-security.client`）

- 扩展放在 `Contents/Library/SystemExtensions/<bundle id>.systemextension`，app 必须在 `/Applications`，由 app 用 `OSSystemExtensionRequest` 激活，第一次要用户在系统设置里允许。
- Endpoint Security 权限要向 Apple 申请；关了 SIP 时系统跳过签名与公证检查。
- app 与扩展的 Team ID 必须一致。

**签名现状**：用户的钥匙串里有 Developer ID 证书，没有带 Endpoint Security 权限的描述文件。0001 已经实测：用 Developer ID 签名、没有描述文件的程序一启动就被杀，临时签名的可以运行。

**小实验：临时签名的扩展能不能用** —— 做法：最小的 app 加只旁听的扩展，都用临时签名，装进关了 SIP 的 macOS 27.2 虚拟机，没有打开开发者模式。实验代码不入库。结论：

| 问题 | 结果 | 证据 |
|---|---|---|
| 能不能激活 | 能，用户允许一次 | `finished with result 0`，`systemextensionsctl list` 显示 `activated enabled`，Team ID 一栏是 `-` |
| 扩展能不能用 Endpoint Security | 能，以 root 运行 | `es_new_client: 0`、`es_subscribe: 0`，事件数从 39 增到 56 |
| 要不要另给「完全磁盘访问」 | 不要 | 没有授权就能打开 `TCC.db` |
| 普通用户的 app 能不能连上扩展 | 能，扩展看得到对方的 uid | `peer uid 501` |
| 扩展能不能再启动自己、降成 `nobody` | 能 | `child ran, dropped rights: true` |
| 升级后要不要重新允许 | 不要，连升两次都直接完成 | `replaces 2 with 3` → `result 0` |
| 崩溃后 | 约 5 秒由系统拉起 | `kill -KILL` 后换了进程号，`es_new_client: 0` |
| 重启之后 | 自己起来 | 仍是 `activated enabled`，扩展的进程号是 259，开机时就起来了 |
| 普通用户能不能停用 | 不输密码不行 | app 提停用请求：`requires authorization`，扩展仍是 `activated enabled` |
| root 能不能不经界面停用 | 不能 | `sudo systemextensionsctl uninstall`：`no user interaction was possible` |
| 用 `rm` 删掉 app 之后 | 扩展照样在跑 | 20 秒后仍是 `activated enabled` |
| 普通用户能不能挪走归 root 所有的 app | 不能 | `mv: … Permission denied` |
| 临时签名的 app 能不能拿到通知权限 | 能 | `notifications granted: true` |

**没有验证的**（推测可行，由对应步骤的验收确认）：重装后通知权限还在不在。已确认：扩展能做授权类（不只是通知类）的决定，macOS 26.6.2 上也能激活（步骤 4）；扩展能替 app 弹出系统密码框，发起方离开后密码框关不掉、但什么都不会写（步骤 7 之前实测）。

**通信用什么**：用户自己的 `swift-helper-service` 有现成的类型化请求，但它的处理函数拿不到连接、不能反向推送，还会带进一个谁都能往里登记的端点表。Foundation 的 `NSXPCConnection` 在小实验里已经跑通，两个方向都能发。

## 提议方案

**系统扩展**是唯一做拦截的地方，做现在后台服务做的全部事。拦截规则、兜底放行、信号层默认只记录，都不变。配置、日志、放行文件的位置和格式也不变，第一版留下的能直接接着用。

**app** 常驻菜单栏，不占 Dock。它只负责看和请求，被杀掉不影响拦截：

- 菜单栏图标分四种状态：保护中、信号层只记录、已暂停、没在运行。
- 菜单：状态、最近 5 次、放行一次、暂停 15 分钟 / 30 分钟 / 1 小时、恢复、打开窗口、设置、退出。
- 窗口左边是记录，右边是详情：完整命令、为什么拦、会结束哪些程序各几个、谁发起的、在哪个 herdr 窗格和目录。扩展没在运行时，窗口改成显示引导：激活 → 去系统设置允许 → 允许通知，每一项显示真实状态。
- 设置：信号层只记录还是拦、两个上限、时间窗、agent 程序名、受保护的命令、登录时启动。
- 通知由 app 发，带「Allow Next Time…」和「Show」两个按钮。前者只打开密码框，点它本身不放行。

**放行一次**与命令行的含义相同：60 秒内的下一次大批量杀进程。**限时暂停**是一段时间内超标的也不拦、只记录，最长 1 小时，到点自动恢复；没有「永久关闭」，要长期停用就在系统设置里关掉扩展（app 不会再去打开它），或者在 app 里移除它。暂停期间不消耗「放行一次」。放行生效的那 60 秒，图标、菜单和窗口都看得出来，用掉就马上消失。

**密码**由扩展来核验，不相信 app 说「已经验证过」：app 把一份授权凭据交给扩展，扩展请系统弹出管理员密码框，通过了才写文件。每次都要重新输，不沿用刚才输过的。看状态、看记录、提前结束暂停不要密码。扩展不靠签名认对方，因为临时签名没有稳定的身份，每次编译都变。

**通知不能丢**：扩展先把事件交给连着的 app，2 秒内没有 app 答「已经通知」，就照第一版的办法用 `osascript` 发。app 要等系统真的收下通知才答；1.2 秒内没收下就答「没有」，并撤回自己那条。

**命令行**保留全部子命令，再加 `pause` 与 `resume`，仍装在只有 root 能写的目录，不放进 app 包（`/Applications` 对管理员组可写，用 `sudo` 运行那里的程序等于把 root 交出去）。它照旧直接读写文件，和 app 看到的是同一份事实。隐藏的 `daemon` 子命令留给虚拟机检查用，检测到扩展在运行就拒绝启动：两边同时拦，一次放行会不够用。

**安装**：`install.sh` 编译、临时签名、装到 `/Applications`（归 root 所有）、停掉并删除第一版的后台服务、打开 app。app 发现包里的扩展比正在运行的新，就请系统替换。版本号取编译时刻（UTC），保证每次都更大。**卸载**：`install.sh --uninstall` 先让 app 弹密码框停用扩展，确认停掉了再取消登录项、删文件，app 最后删；取消密码框或停不掉就什么都不删。设置与日志一起删，弹框之前先说明。

**以后换正式签名**：bundle identifier 现在就用正式的。拿到 Apple 的权限后，只换证书、描述文件，再给扩展加一条「对方必须是同一 Team ID」的检查。

### 非目标

- 不向 Apple 申请权限、不公证、不发布：先自己用。
- 不改拦截规则与默认数字：0001 已定，用户试过没有问题。
- 不在界面里试算一条命令会杀掉谁：命令行 `check` 够用。
- 不支持没关 SIP 的机器：没有权限时系统不让扩展运行。
- 不做自动更新：两台都从仓库编译安装。
- 不做中文界面：和用户别的 app 一样只有英文。

## 改动地图

现有的 `Package.swift`、`Package.resolved`、`Sources/`、`Tests/` 整体移进 `MassKillGuardPackage/`，与用户别的 app 布局一致；下表的路径都是移动之后的。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `MassKillGuardPackage/` | 移动 | 现有的包整体移进来 | 工程文件和包放在同一层，Xcode 会混淆 | 1 |
| `MassKillGuardPackage/Package.swift` | 修改 | 新增 `MassKillGuardInterface`、`MassKillGuardEngine`、`MassKillGuardAppCore`、`MassKillGuardUI`、`MassKillGuardApp`；加 UIFoundation、AppKitPlus、swift-navigation、SnapKit | 扩展、app、命令行要共用代码 | 1、4、5 |
| `Sources/MassKillGuardInterface/LoggedEvent.swift` | 移动 | 从 `EventLog.swift` 拆出；`Outcome` 加 `paused` | app 也要读 | 1、2 |
| `Sources/MassKillGuardInterface/GuardConfiguration.swift` · `GuardConfiguration` | 移动 | 只移数据，`ConfigurationStore` 去 Engine | 同上 | 1 |
| `Sources/MassKillGuardInterface/GuardPaths.swift` · `EventLogReader` | 移动 / 新增 | 路径加 `pause`；读日志的部分从 `EventLog` 拆出 | app 直接读日志文件，它本来就人人可读 | 1、2 |
| `Sources/MassKillGuardInterface/GuardService.swift` · `GuardServiceProtocol`、`GuardObserverProtocol`、`GuardStatus` | 新增 | 两个方向的消息与服务名 | app 与扩展的约定只写一处 | 3 |
| `Sources/MassKillGuardEngine/` · `LaunchGuard`、`SignalGuard`、`SignalBursts`、`GuardContext`、`EventLog`、`Pass`、`ConfigurationStore`、`UserNotifier`、`Evaluation`、`EvaluationWorker` | 移动 | 从命令行 target 移来，逻辑不变 | 扩展要用 | 1 |
| `Sources/MassKillGuardEngine/GuardEngine.swift` · `GuardEngine` | 新增 | `Daemon.run()` 里建客户端、注册两层的部分；进程带 `evaluate` 参数时转去做子进程的事 | 扩展与 `daemon` 只调它一个 | 1 |
| `Sources/MassKillGuardEngine/Pause.swift` · `Pause` | 新增 | 暂停到何时，存成 root 才能写的文件 | 重启后仍有效、到点失效 | 2 |
| `LaunchGuard.decide`、`SignalGuard.decide` | 修改 | 判定超标之后先看暂停，再看放行 | 暂停期间不消耗放行 | 2 |
| `Sources/MassKillGuardEngine/GuardServiceHost.swift` · `GuardServiceHost` | 新增 | 监听、答复、向连着的 app 推送事件与状态 | 扩展对外的唯一入口 | 3 |
| `Sources/MassKillGuardEngine/AuthorizationGate.swift` · `AuthorizationGate` | 新增 | 登记自定义权限项；核验凭据 | 写操作要管理员密码 | 3 |
| `Sources/MassKillGuardEngine/GuardRequestHandler.swift` · `GuardRequestHandler` | 新增 | 处理一个连接发来的请求：先看设置合不合法，再核验密码，最后写入 | 请求与推送分开，各自好懂 | 3 |
| `Sources/MassKillGuardEngine/StatusMonitor.swift` · `StatusMonitor` | 新增 | 有 app 连着时发现状态变化：设置、暂停、放行 | 命令行直接写文件，不会告诉谁 | 3 |
| `Sources/MassKillGuardEngine/FileWatcher.swift` · `FileWatcher` | 新增 | 文件变了、目录里多了少了文件时通知 | `StatusMonitor` 靠它，不用轮询 | 3 |
| `Sources/MassKillGuardEngine/SettingsChange.swift` · `SettingsChange` | 新增 | 把设置的变化写成密码框里的几句话 | app 说的不能信，用户要看得到改了什么 | 3 |
| `Sources/MassKillGuardEngine/StoredPeriod.swift` · `StoredPeriod` | 新增 | 从何时到何时有效，暂停与放行共用 | 只记结束的话，时钟往回拨会让过期的又生效 | 2 |
| `Sources/MassKillGuardEngine/` · `GuardState`、`ConsoleUser`、`FileWriting` | 移动 | 从原来的文件拆出来单放：守卫在不在运行、谁在屏幕前、写 root 才能改的文件 | 几处都要用 | 1–4 |
| `GuardContext.report` | 修改 | 先交给 `GuardServiceHost`，没人答再走 `UserNotifier` | 通知不能丢 | 3 |
| `Sources/mass-kill-guard/ControlCommands.swift` · `PauseCommand`、`ResumeCommand` | 新增 | `pause --for <秒>`、`resume`；`status` 显示暂停到几点 | 界面坏了也有退路 | 2 |
| `Sources/mass-kill-guard/Daemon.swift` · `Daemon` | 修改 | 改调 `GuardEngine`；扩展在运行时拒绝 | 不能两边同时拦 | 1、4 |
| `Sources/MassKillGuardEngine/InstalledExtension.swift` · `InstalledExtension` | 新增 | 问扩展的 Mach 服务，看它在不在运行 | 只有 root 能登记那个服务，别人冒充不了 | 4 |
| `Sources/MassKillGuardAppCore/` · `ExtensionVersion`、`ExtensionActivation` | 新增 | 比较版本；激活状态怎么变 | app target 里的代码单元测试够不着 | 4 |
| `Sources/MassKillGuardAppCore/` · `GuardConnection`、`GuardModel`、`EventListModel`、`SettingsModel`、`SetupModel` | 新增 | 连接与重连；各界面的状态 | 不依赖 AppKit，可单独测 | 5–8 |
| `Sources/MassKillGuardAppCore/` · `EventLogFollower`、`EventStore`、`EventDetails`、`MainWindowModel` | 新增 | 一块块读日志、只读新增的；详情的文字；窗口显示引导还是记录 | 日志可能有 20 MB，菜单和窗口共用一份 | 6 |
| `Sources/MassKillGuardAppCore/GuardRequest.swift` · `GuardRequest`、`RequestAuthorization`、`RequestFailure` | 新增 | 要密码的三种请求；失败时怎么说 | 菜单、窗口、通知都要用 | 7 |
| `Sources/MassKillGuardInterface/CommandText.swift` · `CommandText` | 新增 | 命令和名字怎么写成一行、怎么读回来 | 设置窗口与密码框里的写法要一致 | 7 |
| `Sources/MassKillGuardAppCore/` · `EventNotification`、`EventNotifier`、`EventReference`、`NotificationResponder` | 新增 | 通知的文字；发送并按时答复；认出是哪条事件；点了之后做什么 | 不依赖系统的通知中心，可单独测 | 8 |
| `Sources/MassKillGuardUI/`、`Sources/MassKillGuardApp/` | 新增 | 只做再导出 | 壳只 `import MassKillGuardApp` | 5 |
| `Tests/MassKillGuardEngineTests/`、`Tests/MassKillGuardAppCoreTests/` | 新增 | 现有 `MassKillGuardTests` 并入前者 | 跟着模块走 | 1–8 |
| `MassKillGuard.xcodeproj` | 新增 | 两个 target：`MassKillGuard`（app）、`MassKillGuardExtension`（系统扩展） | 包做不出这两种产物 | 4、5 |
| `MassKillGuardExtension/main.swift`、`Info.plist`、`.entitlements` | 新增 | 启动 `GuardEngine` 与 `GuardServiceHost`；声明 `NSEndpointSecurityMachServiceName` | 扩展只是外壳 | 4 |
| `MassKillGuard/AppDelegate.swift`、`ExtensionActivator.swift` | 新增 | 装配；提激活、替换、停用请求；`--deactivate` 供卸载用 | `OSSystemExtensionRequest` 只能由 app 提 | 4、5 |
| `MassKillGuard/StatusItem/StatusItemController.swift` | 新增 | 图标与菜单 | — | 5 |
| `MassKillGuard/Main/` · `MainWindowController`、`MainSplitViewController`、`EventListViewController`、`EventCellView`、`EventDetailViewController`、`GuardStatusView`、`SetupViewController` | 新增 | 记录窗口与引导 | — | 5、6 |
| `MassKillGuard/SystemSettings.swift`、`Notifications/NotificationPermissionController.swift` | 新增 | 打开系统设置里对应的那一页；问系统能不能发通知 | 引导的两个按钮要用 | 5 |
| `MassKillGuard/InterfaceRenderer.swift` | 新增 | `--render-interface <目录>`：用假数据把各状态的窗口、菜单、图标画成图片 | 从 ssh 截不了虚拟机的屏幕 | 5–8 |
| `MassKillGuard/AppIcon.icon` | 新增 | 自己画的盾牌加四个小方块 | 没有图标时系统显示通用图标，还会一直记着 | 5 |
| `MassKillGuard/Settings/` · `SettingsWindowController`、`SettingsViewController` | 新增 | 设置窗口 | — | 7 |
| `MassKillGuard/RequestPresenter.swift`、`StatusItem/RequestMenu.swift`、`Settings/SettingsCoordinator.swift`、`Settings/LoginItemController.swift` | 新增 | 发请求并说明失败；放行与暂停的菜单项；移除扩展；登录时打开 | 几个入口共用 | 7 |
| `MassKillGuard/AuthorizationRequester.swift` | 新增 | 做出交给扩展的授权凭据 | — | 7 |
| `MassKillGuard/Notifications/NotificationController.swift` | 新增 | 发通知，处理两个按钮 | — | 8 |
| `install.sh` | 修改 | 编译 app 与命令行、由内到外签名、装、迁移旧服务；卸载先停用扩展；`--build-only <目录>` 只编译，`--products <目录>` 装编好的 | 编译和安装常常不在同一台 | 4、9 |
| `local.mass-kill-guard.plist` | 删除 | — | 不再有后台服务 | 9 |
| `Sources/mass-kill-guard-checks/` | 修改 | 加暂停与密码核验的检查；加 `--installed`：不自己起守卫，测已经装好的扩展 | 要证明扩展里的行为和第一版一样 | 2–4 |
| `Scripts/run-virtual-machine-checks.zsh`、`Scripts/check-installation.zsh` | 修改 | 新的包路径；装 app、升级、重启、卸载 | — | 1、4、9 |
| `Scripts/check-app.zsh` | 新增 | 在虚拟机里打开 app，靠它写的系统日志核对状态，再取回界面图片 | 界面不能由 agent 去点 | 5–8 |
| `README.md`、`Documentations/Guides/UsingMassKillGuard.md`、`Documentations/Internal/MassKillGuardImplementation.md` | 修改 | 装法、界面、暂停、谁核验密码、为什么命令行不在 app 里 | 行为变了 | 9 |

## 架构图

改了什么：

```text
  MassKillGuard (repository)
+ ├─ MassKillGuard.xcodeproj
+ ├─ MassKillGuard/                    app shell, menu bar only
+ ├─ MassKillGuardExtension/           system extension, runs as root
~ ├─ MassKillGuardPackage/             (was the repository root)
  │   ├─ MassKillGuardCore             rules: whom would it end, is it too much
+ │   ├─ MassKillGuardInterface        events, settings, messages        -> Core
+ │   ├─ MassKillGuardEngine           both guards, log, pass, service   -> Interface, EndpointSecurityEvents
+ │   ├─ MassKillGuardAppCore          view models, no AppKit            -> Interface
+ │   ├─ MassKillGuardUI, …App         re-exports for the shell
~ │   ├─ mass-kill-guard               command line                      -> Engine
~ │   └─ mass-kill-guard-checks        + --installed
~ ├─ install.sh
- └─ local.mass-kill-guard.plist
```

拦下一次、再从通知里放行：

```text
 any process            system extension (root)                      app (user)
 ───────────            ───────────────────────                      ──────────
 exec pkill ──ES──▶ LaunchGuard ─▶ evaluate worker (nobody)
 Killed: 9 ◀─deny── Pause? no · Pass? no
                    EventLog.append
                    GuardServiceHost ──eventDidOccur──▶ NotificationController
                         │  no answer in 2 s                 │ posts it, answers true
                         └─▶ UserNotifier (osascript)        │
                                                             │ "Allow Next Time…"
                    AuthorizationGate ◀──allowNextKill── AuthorizationRequester
                         │  system password dialog
                         └─▶ Pass.grant(60 s) ──statusDidChange──▶ StatusItemController
 exec pkill ──ES──▶ LaunchGuard: Pass used, runs
```

谁能写什么：

```text
 file (root writes, everybody reads)     extension   mass-kill-guard (sudo)   app
 Configuration.json                      r w         r w                      asks the extension
 pass, + pause                           r w         w                        asks the extension
 events.jsonl                            w           r                        r
 state.json                              w           r                        -
```

## 界面原型图

菜单栏菜单：

```text
 ┌─ StatusItemController ── NSStatusItem ─┐
 │ Protecting this Mac                    │  (disabled) GuardModel.summary
 │ Signals: only recorded                 │  (disabled) shown while observing
 │ ────────────────────────────────────── │
 │ pkill -f cat -u me          2 min ago  │  ×5, action: showEvent(_:)
 │ ────────────────────────────────────── │
 │ Allow Next Mass Kill…                  │  action: allowNextKill(_:)
 │ Pause ▸ 15 Minutes… 30 Minutes… 1 Hour…│  action: pause(_:)
 │ ────────────────────────────────────── │
 │ Show Events                            │  action: showEvents(_:)
 │ Settings…                              │  action: showSettings(_:)
 │ Quit MassKillGuard                     │  protection continues
 └────────────────────────────────────────┘
 paused:       "Paused until 15:30"; Resume (action: resume(_:)) replaces Pause
 not running:  "Not running"; Set Up… (action: showEvents(_:)) replaces Allow and Pause
```

记录窗口，扩展在运行：

```text
┌─ MainWindowController : NSWindowController ─────────────────────────────────┐
│ NSToolbar   [outcomeFilter: NSSegmentedControl  All|Stopped|Recorded|Let go]│
├─ MainSplitViewController : NSSplitViewController ───────────────────────────┤
│ EventListViewController    │ EventDetailViewController                      │
│ GuardStatusView            │  titleLabel     Stopped before it could start  │
│   Protecting this Mac      │                                                │
│ ┌ NSTableView ───────────┐ │  commandLabel   pkill -f cat -u me -n          │
│ │ EventCellView          │ │  explanationLabel  41 different programs at    │
│ │ ● pkill -f cat -u me   │ │                 once are too much …            │
│ │   260 · 41 programs    │ │  ┌ programsTableView : NSTableView ──────────┐ │
│ │   14:02                │ │  │ Xcode                                  12 │ │
│ ├────────────────────────┤ │  │ claude                                  9 │ │
│ │ ○ for p in $(pgrep …   │ │  └───────────────────────────────────────────┘ │
│ │   7 · 6 programs       │ │  sourceGridView : NSGridView                   │
│ └────────────────────────┘ │   Started by  zsh ← claude ← herdr             │
│                            │   Where       herdr pane w2A:p1, ~/Project     │
└────────────────────────────┴────────────────────────────────────────────────┘
 empty: "Nothing was stopped yet" (NSContentUnavailableConfiguration)
 paused: GuardStatusView has Resume;  not running: Set Up…
```

同一个窗口，扩展没在运行：

```text
┌─ MainWindowController ──────────────────────────────────────────────────────┐
│ SetupViewController : NSViewController                                      │
│   MassKillGuard is not protecting this Mac                                  │
│   1 ✓ Install the extension                                                 │
│   2 … Allow it in System Settings        [Open System Settings]             │
│   3 ○ Allow notifications                [Allow…]                           │
│                       [Show Recorded Events]                                │
└─────────────────────────────────────────────────────────────────────────────┘
```

设置窗口：

```text
┌─ SettingsWindowController : NSWindowController ───────────┐
│ SettingsViewController : NSViewController                 │
│   signalModePopUp    Other signals:  [Only record ▾]      │
│   programLimitField  Stop at:        [5] programs         │
│   sessionLimitField                  [2] agent sessions   │
│   windowField        Within:         [1] seconds          │
│   agentNamesField    Agents:         [claude, codex, agy] │
│   commandsField      Never end:      [herdr server]       │
│   launchAtLoginBox   [x] Open at login                    │
│   [Remove Extension…]                 [Revert] [Apply…]   │
└───────────────────────────────────────────────────────────┘
```

层级树：

```text
+ StatusItemController                  owns NSStatusItem, NSMenu; reads GuardModel
+ MainWindowController : NSWindowController
+   NSToolbar
+     outcomeFilter : NSSegmentedControl     action: changeFilter(_:)
+   MainSplitViewController : NSSplitViewController      while the extension runs
+     EventListViewController : NSViewController
+       GuardStatusView : NSView             value: GuardModel.state
+       NSTableView                          dataSource, delegate: EventListViewController
+         EventCellView : NSTableCellView    value: LoggedEvent
+     EventDetailViewController : NSViewController       value: EventListModel.selectedEvent
+       commandLabel, reasonLabel : NSTextField
+       programsTableView : NSTableView      dataSource, delegate: EventDetailViewController
+       sourceGridView : NSGridView
+   SetupViewController : NSViewController               otherwise; value: SetupModel.steps
+     openSettingsButton : NSButton          action: openSystemSettings(_:)
+     allowNotificationsButton : NSButton    action: requestNotifications(_:)
+ SettingsWindowController : NSWindowController
+   SettingsViewController : NSViewController            value: SettingsModel.draft
+     applyButton : NSButton                 action: apply(_:), asks for the password
+     removeButton : NSButton                action: removeExtension(_:), asks for the password
```

## 详细设计

标识：app 是 `com.JH.MassKillGuard`，扩展与它的 Mach 服务都叫 `com.JH.MassKillGuard.Extension`，权限项是 `com.JH.MassKillGuard.change`。Debug 版 app 用 `com.JH.MassKillGuard.debug`，不带扩展，只连已经装好的那个。日志的 subsystem 仍是 `local.mass-kill-guard`。

两个方向的消息。`Data` 都是 JSON，编码的类型写在注释里：

```swift
/// What the app can ask the extension.
@objc public protocol GuardServiceProtocol {
    /// Replies with a `GuardStatus`. Everybody may ask.
    func status(reply: @escaping @Sendable (Data) -> Void)
    /// Ends a pause early. Everybody may, because it only protects more.
    func resume(reply: @escaping @Sendable ((any Error)?) -> Void)

    // These ask for the password of an administrator. `authorization` is the
    // external form of an `AuthorizationRef` that the app has created.
    func allowNextKill(within seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void)
    func pause(for seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void)
    /// `configuration` is a `GuardConfiguration`.
    func apply(_ configuration: Data, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void)
}

/// What the extension tells every app that is connected.
@objc public protocol GuardObserverProtocol {
    /// `event` is a `LoggedEvent`. Replies whether the user was notified.
    /// `shouldNotify` is false when the same source was mentioned just before.
    func eventDidOccur(_ event: Data, shouldNotify: Bool, reply: @escaping @Sendable (Bool) -> Void)
    /// `status` is a `GuardStatus`.
    func statusDidChange(_ status: Data)
}

public struct GuardStatus: Codable, Equatable, Sendable {
    /// Grows with every change. Of two statuses the one with the lower
    /// revision is outdated, whatever order they arrive in.
    var revision: Int
    /// `CFBundleVersion` of the extension that runs.
    var build: String
    var startDate: Date
    var configuration: GuardConfiguration
    /// Why the settings of the file do not apply, if they do not.
    var configurationProblem: String?
    var pausedUntil: Date?
    var nextKillAllowedUntil: Date?
}
```

app 端要守的约定：连上后先问一次 `status`；忽略 `revision` 比手上小的状态，重连后重新开始比；每个 `eventDidOccur` 尽快答复，没答复之前收不到别的事件和状态；收到 `statusDidChange` 就重读一次日志，状态没变也要读，因为它可能表示中间漏了事件；只保持一个连接（每个用户最多 8 个，总共 64 个）。

引擎与暂停：

```swift
/// Both guards, whatever process they live in.
public final class GuardEngine: Sendable {
    /// Does the work of a worker and never returns when the process was
    /// started as one. Call it first in `main`.
    public static func runWorkerIfNeeded()

    /// With a listener, apps can connect.
    public init(paths: GuardPaths, listener: NSXPCListener? = nil, build: String = "") throws
}

/// A time in which nothing is stopped, only written down.
public struct Pause: Sendable {
    public static let longest: TimeInterval = 3600

    public init(url: URL)

    /// The start is written down too, so that a clock that is set back to before
    /// it does not extend the pause.
    public func begin(until end: Date, at start: Date = Date()) throws
    public func end() throws
    /// When the pause ends, or `nil` when there is none. A date further away
    /// than `longest` does not count: the clock was changed.
    public func endDate(at date: Date = Date()) -> Date?
}
```

超标之后的判断顺序，两层一样：暂停中 → 记成 `paused` 并放行；有放行 → 用掉、记成 `allowed` 并放行；否则照第一版拒绝（信号层在只记录时记成 `observed`）。

权限项在扩展启动时用 `AuthorizationRightSet` 写入并读回核对，防止有人先放一条宽松的同名规则：

```swift
[
    "class": "user", "group": "admin", "authenticate-user": true,
    "allow-root": false, "session-owner": false,
    "shared": false, "timeout": 0,
]
```

核验在扩展里做：`AuthorizationCreateFromExternalForm`，先不带标志问一次，已经有权的一律拒绝（有办法做出不过期的凭据），再以 `[.extendRights, .destroyRights, .interactionAllowed]` 调 `AuthorizationCopyRights`，提示文字写明要放行什么、多久。它会等用户输密码，所以每个请求用自己的线程，不占用做决定的线程；已有一个密码框开着时，新的请求立刻被拒；发起请求的 app 断开后，它的密码框作废，输对了也不写。改设置的提示由扩展写明增减了什么；等密码期间设置被别处改过，就不写。

签名由 `install.sh` 做，不交给 Xcode：编译和安装常常不在同一台，签名放在安装时做，编出来的产物搬过去就能装。工程用 `CODE_SIGNING_ALLOWED=NO` 编译，再由内到外临时签名：`Contents/Frameworks/*` → 扩展（带 `endpoint-security.client`）→ app（带 `system-extension.install`）。版本号用编译时刻（UTC，换时区后也不会变小），形如 `2026.1224.1305`，app 与扩展相同。版本相同的两份系统不会替换，所以 `install.sh` 自己编译时会等到下一分钟，同一分钟的另一份产物则拒绝安装。

## 影响

### 用户可见变化

- 多出菜单栏图标、记录窗口、设置窗口；通知显示为 MassKillGuard 发的，能点。
- `mass-kill-guard` 多出 `pause`、`resume`；其余子命令不变。
- 日志里多出一种结果 `paused`。
- 第一版的后台服务被扩展取代；两台真机都没装过第一版，只有 27.2 虚拟机要迁移。

### 可发现性

装完自动打开窗口，照引导走三步。菜单栏图标常驻，没在运行时图标会变。信号层默认仍只记录，设置里打开：误拦会让正常操作失败，先看几天记录。

### 数据与配置兼容

设置、日志、放行文件原样沿用。旧版命令行不认识 `paused`，会跳过那几行；升级时命令行一起换，不会遇到。

### 平台与最低版本

仍是 macOS 26，要关 SIP。

### 发布

app 需要 `com.apple.developer.system-extension.install`，扩展需要 `com.apple.developer.endpoint-security.client`。临时签名能用的前提是关了 SIP。不公证、不进 App Store、没有自动更新。

## 落地步骤

所有测试只在虚拟机里跑；编译放在没有人用的那台 Mac 上。会真的成片杀进程的检查只用 26.6.2 那台。界面的截图用 app 的调试参数把窗口画成图片（从 ssh 截不了虚拟机的屏幕）；玻璃效果和点击这类图片里看不出来的，写「要你看」。

1. **拆包，行为不变**（已验证） —— 移动现有的包，拆出 `Interface`、`Engine`、`GuardEngine`
   - 依赖：无
   - 行为：`daemon` 照旧拦 `pkill`；子进程照旧比对正则；命令行输出一个字不变
   - 验收：`run-virtual-machine-checks.zsh` 在 26.6.2 上加 `--allow-dangerous` 跑 → 退出码 0，26 项真实检查与 66 项单元测试全过
   - 证据：`50b926e` 上 `run-virtual-machine-checks.zsh vm@… --allow-dangerous` → `37 passed, 0 failed`（原有 26 项全过）；`147c76d`（只改了一条测试的期望值）上单元测试 54 + 77 项全过，`check-installation.zsh vm@… --restart` → 退出码 0，11 项 PASS
2. **限时暂停**（已验证） —— `Pause`、两层的判断顺序、`pause` / `resume`
   - 依赖：步骤 1
   - 行为：暂停中的 `pkill` 会执行并记成 `paused`；到点后自动恢复拦截；超过 1 小时的参数被拒绝；暂停期间不消耗放行；重启守卫后暂停仍有效；不是 root 不能暂停
   - 验收：`run-virtual-machine-checks.zsh --only pause` → 退出码 0，其中一项等暂停过期后再杀、被拦
   - 证据：同一次运行里 7 项暂停检查全过，包括 `after a pause has run out a pkill is stopped again` 与 `a loop that outlasts a pause is stopped from then on, and the log has both`
3. **对外服务与密码**（已验证） —— `GuardServiceProtocol`、`GuardServiceHost`、`AuthorizationGate`、`GuardContext.report`
   - 依赖：步骤 2
   - 行为：没有凭据、凭据是乱写的、取消密码框时放行都失败；写入时设置不合法就不写；没有 app 答复时 2 秒后改用 `osascript`；app 断开后不再等它；有人先放了宽松的同名权限项会被改回来
   - 验收：单元测试（匿名监听、替换掉密码核验）；真实检查以 root 直接调 `AuthorizationGate`：没有密码的凭据被拒，宽松的同名权限项被改回来 → 退出码 0
   - 证据：同一次运行里 4 项 `authorization:` 检查全过，包括 `without a password nobody gets through, not even root` 与 `a permissive right that somebody has put there is corrected`；`MassKillGuardEngineTests` 77 项全过
4. **系统扩展与安装**（已验证） —— `xcodeproj`、扩展、`ExtensionActivator`、`install.sh`、检查的 `--installed`
   - 依赖：步骤 3
   - 行为：装好并允许后 `pkill` 被拦；再装一次直接替换、不用重新允许；`kill -KILL` 扩展后自己回来；重启后自己起来、设置还在；普通用户不带凭据请求放行会失败；扩展在运行时 `daemon` 拒绝启动；旧的后台服务被停掉并删除，设置与日志还在
   - 验收：`check-installation.zsh vm@… --restart` 在 26.6.2 上跑 → 退出码 0（第一次要你在虚拟机里点允许）
   - 证据：`9d7f539` 上 `check-installation.zsh vm@… --restart` → 退出码 0，19 项 PASS，包括 `a newer version is installed without asking anybody`、`an extension that is killed comes back`、`the extension runs after a restart, with its settings`；用户在 26.6.2 里允许了一次

C1. **检查点：扩展和第一版拦得一样**（已验证） —— 依赖：步骤 4
   - 验收：26.6.2 上 `mass-kill-guard-checks --installed` 加危险检查 → 退出码 0，包括重演事故（本会结束 52 个进程，一个都不死）与恶意正则
   - 证据：`21f5c3d` 上 `run-virtual-machine-checks.zsh vm@… --installed --allow-dangerous` → 退出码 0，`38 passed, 0 failed`；重演事故那项 `PASS  the command of the accident ends nothing`；按设计跳过 2 项（都要拿没有守卫的机器作对照）

5. **菜单栏与引导**（已验证） —— `AppCore`、`StatusItemController`、`MainWindowController`、`SetupViewController`
   - 依赖：步骤 4
   - 行为：四种状态各有图标；扩展停掉后 5 秒内变成「没在运行」，回来后自动连上；引导的每一项随真实状态变化；退出 app 后照样拦
   - 验收：`GuardModel`、`SetupModel` 的单元测试；四种状态的窗口与菜单截图；退出 app 后 `pkill` 仍被拦
   - 证据：`852e034` 上单元测试 39 + 54 + 80 项全过；`check-app.zsh vm@… --update --output …` → 退出码 0，13 项 PASS，包括 `it connects again after a crash of the extension, and says in time that it was away`、`without the app a mass kill is stopped all the same`
   - 截图：四种状态的窗口深浅各一份，文字没有截断，图标分得清；要你看：从菜单栏打开窗口是不是在最前面，「Open System Settings」是不是直接到对应的那一页
6. **记录窗口**（已验证） —— `EventListModel`、列表与详情
   - 依赖：步骤 5
   - 行为：新事件不用刷新就出现在最上面；筛选只留选中的结果；详情列出每种程序几个；没有记录时显示空状态；日志有 10 MB 时窗口仍能打开
   - 验收：单元测试；用真实日志画出的截图；虚拟机里拦一次，窗口里出现它
   - 证据：`9da9312` 上单元测试 65 + 54 + 83 项全过；`check-app.zsh vm@… --update --output …` → 退出码 0，15 项 PASS，包括 `the window shows it in the list without being told to`；20 MB 的日志窗口 104 毫秒打开
   - 截图：真实日志画出的列表与详情，文字没有截断或错位；要你看：深色外观下工具栏的筛选控件（离屏图里是一片白），列表从工具栏下面滚过时有没有叠字，点菜单里的某一条会不会选中它
7. **放行、暂停、设置**（已验证） —— `AuthorizationRequester`、`SettingsModel`、设置窗口
   - 依赖：步骤 5
   - 行为：输对密码才放行；取消时什么都没变、也不报错；同一分钟里第二次仍要输；不合法的数字不能应用；写坏的配置文件显示原因，不会被覆盖
   - 验收：单元测试；设置窗口截图；要你看：输一次密码放行，再 `pkill -f dummy-`
   - 证据：`87d4e49` 上单元测试 137 + 54 + 98 项全过；`check-app.zsh vm@… --update --output …` → 退出码 0，26 项 PASS，包括 `without the password nothing is allowed, and nobody waits any longer`；用户在虚拟机里输密码放行：日志里 10:06 那次 `pkill` 是 `stopped`，10:07 那次是 `allowed`
   - 截图：设置窗口 7 种状态，文字没有截断；写坏的配置文件原先露出程序内部的报错，已改成说明哪里不对
8. **通知**（已验证） —— `NotificationController`
   - 依赖：步骤 6、7
   - 行为：拦下时由 app 发一条，`osascript` 不再发；app 没开时由 `osascript` 发；同一来源 10 秒内一条；「Show」打开那一次的详情；「Allow Next Time…」弹出密码框
   - 验收：系统日志里通知来自 `com.JH.MassKillGuard`，退出 app 再拦一次来自「脚本编辑器」；要你看：两个按钮
   - 证据：`87d4e49` 上，用户允许通知之后，与步骤 7 同一次运行，包括 `the app notifies the user, and the extension does not do it again`、`"Show" in a notification starts the app and opens the window with that event`、`and then the extension notifies the user`（app 退出后）
9. **卸载与文档**（安装部分已验证，卸载列进后续项） —— `install.sh --uninstall`、删 `local.mass-kill-guard.plist`、README、使用指南、实现说明
   - 依赖：步骤 4、7
   - 行为：卸载先弹密码框，停用后什么都不留；取消密码框时什么都没删
   - 验收：26.6.2 上卸载 → `systemextensionsctl list` 没有启用中的扩展，`check-installation.zsh vm@… --uninstall` 退出码 0，包括 `no extension is active any more`、`nothing of it runs`、`no file is left`（要你输一次密码）
   - 证据：`87d4e49` 上 `check-installation.zsh vm@… --restart` → 退出码 0，19 项 PASS、1 项 SKIP，安装、升级、拒绝降级、重启后仍在保护都正常；`run-virtual-machine-checks.zsh vm@… --installed --allow-dangerous` → `38 passed, 0 failed`
   - 还没证明：卸载本身，macOS 要人在屏幕上输密码

C2. **检查点：从零装到日常使用** —— 依赖：步骤 5–9
   - 验收：要你看：在 27.2 虚拟机里从 `install.sh` 开始，照引导装好，拦一次、从通知放行一次、暂停再恢复、改一次设置
   - 证据：还没做，列进后续项

## 实测结果

最后一次验证（macOS 26.6.2 虚拟机，`87d4e49`，之后只改了文档）：

| 检查 | 结果 |
|---|---|
| 单元测试 | 289 项通过 |
| 真实检查 `--installed --allow-dangerous`，含事故重演 | 38 项通过，按设计跳过 2 项（要拿没有守卫的机器作对照） |
| app 检查 `check-app.zsh` | 26 项通过 |
| 安装检查 `check-installation.zsh --restart` | 19 项通过，跳过 1 项（扩展装着时，旧版服务只能登记、不能运行） |

代价（空闲时）：

| 项目 | 占用 |
|---|---|
| 扩展的内存 | 4 MB |
| app 的内存，窗口开着 | 11 MB |
| 打开一份 20 MB 的日志 | 窗口 87 毫秒后出现 |

- **重演事故**：那条命令这次会结束 43 种程序的 54 个进程，一个都没死。
- **审查修复的测试**：把修复退回去，对应的新测试都失败；还原后全过。
- **没做的**：卸载要有人在屏幕上输密码（步骤 9）；在 27.2 上从零装一遍（C2）；没有装到真机上。

## 后续项

- **卸载还没真的跑过**：macOS 要人在屏幕上输管理员密码。做法：26.6.2 虚拟机里跑 `check-installation.zsh vm@… --uninstall`，设置与日志会一起删掉。
- **在 27.2 上走完整个流程**（检查点 C2）：2026-12-25 已在一台真机（27.2.1）上从零装好并正常工作；拦一次、从通知放行、暂停再恢复、改设置，在 27.2 上还没走过。
- **正式签名**：由[用开发证书签名](draft-developer-signing.md)处理。团队其实已有开发用途的权限，本提案里「没有权限、要向 Apple 申请」的说法不成立。
- **告诉 agent 为什么被拦**：从 0001 沿用，agent 只看得到 `Killed: 9`。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-24 | Created as Draft | 用户试过第一版没有问题，认为日常使用还需要图形界面与系统扩展 |
| 2026-12-24 | 先只给自己的两台用，否掉「现在就向 Apple 申请权限」 | 用户选择；两台都关了 SIP，实测临时签名能用，以后只换签名 |
| 2026-12-24 | 可选工序：用了带验收、独立方案对比、做小实验 | 用户选择 |
| 2026-12-24 | 菜单栏加窗口，否掉「只有菜单栏」与「普通窗口 app」 | 用户选择；状态要一直看得到，详情又放不进菜单 |
| 2026-12-24 | 加限时暂停，最长 1 小时 | 用户选择；连着清理很多进程时不用一次次放行，到点自动恢复就不会忘 |
| 2026-12-24 | 「放行一次」是 60 秒内的下一次，否掉「只放行刚被拦的那条」 | 用户选择；循环 `kill` 认不出是不是同一条，而且与命令行一致 |
| 2026-12-24 | 独立方案对比：差异 11 处，问用户 2 处，查证吸收 7 处，小实验解决 1 处，自己定 1 处（通信方式） | 吸收的有：app 没开时照样通知、命令行不放进 app 包、app 归 root 所有、权限项每次启动核对 |
| 2026-12-24 | 用 `NSXPCConnection`，否掉 `swift-helper-service` | 它不能反向推送，还带进一个谁都能写的登记表；小实验里 `NSXPCConnection` 已跑通 |
| 2026-12-24 | 扩展自己请系统弹密码框，否掉「app 验证完告诉扩展」 | agent 可以绕过 app 直接连扩展 |
| 2026-12-24 | 命令行照旧读写文件，不走扩展的服务 | `sudo` 本来就能写这些文件，多一条路没有好处；扩展坏了它还能用 |
| 2026-12-24 | 用户批准，开始实现 | 可选工序：每步交给新开的 subagent；几步同时做没用，步骤大多前后相依 |
| 2026-12-24 | Interface 与 Engine 用 `public`，不用 `package` | Xcode 工程里的 app 与扩展不在包里，看不到 `package` 声明；Core 本来就是 `public` |
| 2026-12-24 | 暂停中循环 `kill` 不整批豁免，每个信号都重新看暂停 | 豁免了的话，一个不停的循环在暂停结束后永远拦不住 |
| 2026-12-24 | 「不带凭据请求放行」的实测从步骤 3 挪到步骤 4 | 对外的服务要由系统注册，装成扩展之前没有人连得上 |
| 2026-12-24 | 不防「假的 app 谎称已经通知」 | agent 与用户是同一个登录用户，分不出来；被压下的只是通知，拦截与日志不受影响 |
| 2026-12-24 | 暂停与放行的文件记下开始时刻 | 只记结束的话，时钟往回拨会让过期的又生效、或拖得更长。拨回到起止之间时剩下的那段仍有效，最多到原定的结束，不再处理 |
| 2026-12-24 | `daemon` 靠问扩展的 Mach 服务判断它在不在，否掉看进程名和状态文件 | 进程名谁都能取，状态文件会残留；服务在但 15 秒没答复也算在运行 |
| 2026-12-24 | 签名仍由 `install.sh` 做 | 实测 Xcode 27.2 能给带受限权限的扩展做临时签名，原先的推测不成立；留在安装时做，是因为产物常要搬到另一台装 |
| 2026-12-24 | 扩展装进虚拟机之后，检查改用 `--installed` | 扩展停用要在屏幕上输密码，留着时别的守卫启动不了；要拿「没有守卫」作对照的两项在这个模式下跳过 |
| 2026-12-24 | 扩展断开 4 秒后才显示「没在运行」，一旦显示至少保持 3 秒 | 崩溃后系统约 5 秒拉起扩展，立刻显示会一闪而过；4 秒仍在「5 秒内看得出」之内。代价是恢复后最多晚 3 秒显示「保护中」 |
| 2026-12-24 | 第一次得到答复之前显示「Connecting…」 | 还不知道的时候，说「没在运行」或「保护中」都是错的 |
| 2026-12-24 | app 图标自己画，不用 SF Symbols 的图形 | SF Symbols 的许可不允许用作 app 图标；要赶在装上真机之前有图标，系统会一直记着第一次看到的 |
| 2026-12-25 | 记录列表用普通数据源，否掉 `NSTableViewDiffableDataSource` | 日志可能有上万条，每次来新事件都比对整份快照太慢；模型自己知道加了哪几条 |
| 2026-12-25 | 扩展没在运行时先显示引导，也能在同一个窗口里切到记录 | 出事之后最想看的就是记录，这时扩展可能正好没在运行 |
| 2026-12-25 | 说明文字按结果分开写 | 原来对信号层一律写「was stopped」，只记录、放行、暂停中的都不对 |
| 2026-12-25 | 设置窗口只记改过的项，没改的跟着新值走 | 命令行也能改设置；整份提交会悄悄盖掉别处刚改的 |
| 2026-12-25 | 移除扩展后，同一版本不再自动装回 | app 每次启动都会检查扩展，不记下来就等于移除不掉；重新跑 `install.sh` 装的新版本照常激活 |
| 2026-12-25 | 密码框开着时退出 app 先问一句 | 密码框关不掉，留在屏幕上，输对了也没有用；注销和关机时不问 |
| 2026-12-25 | 系统迟迟不收通知时，app 答「没有」并撤回自己那条 | 最坏是用户短暂看到两条；反过来先答「已经通知」，就可能两边都没发 |
| 2026-12-25 | 只关了横幅仍算已通知，横幅与通知中心都关了按没权限处理 | 前者事后还找得到，是用户自己的选择；后者一点痕迹都没有 |
| 2026-12-25 | 通知里只存时间和内容的摘要 | 整份程序清单可能超出系统限制；旧通知点开时靠摘要在日志里认出那一条，认不出就说「已不在日志里」 |
| 2026-12-25 | 带 `--deactivate` 移除扩展也记下版本 | 要重启才移除干净时，重启后 app 会立刻把它装回来；`install.sh` 安装时清掉这条记录 |
| 2026-12-25 | 登录项由 app 的隐藏参数 `--login-item` 取消 | 只有 app 自己能取消它；放在输过密码之后，用户取消卸载时登录项才不会先没了 |
| 2026-12-25 | 本机进程不停地问状态又不收答复，不防 | 属于故意破坏，不在防护范围内；最坏是扩展被系统结束，几秒后自己起来 |
| 2026-12-25 | 实现完成，待用户看过后收尾 | 能自动检查的都通过；剩下的要用户在虚拟机屏幕上输密码 |
| 2026-12-25 | 列表底部的「允许通知」自带不透明的底，做成一张卡片 | 用户试用时发现记录的字从它下面透出来；macOS 26 只给顶部的附件铺底，不能靠系统 |
| 2026-12-25 | Implemented | 用户在 26.6.2 虚拟机里试过，没有问题；与 0003 一起落地。卸载与 27.2 从零安装还没做，列进后续项。配套文档为使用指南、实现说明、已裁决的审查发现；没有需要登记的新术语 |
