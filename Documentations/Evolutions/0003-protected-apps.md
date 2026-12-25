# 0003 - 保护指定的 App

- **状态**: Implemented
- **作者**: Mx-Iris
- **创建日期**: 2026-12-25
- **最后更新**: 2026-12-25
- **所属愿景**: 无
- **关联提案**: [0002](0002-app-and-system-extension.md)（图形界面与系统扩展），排在它之后，设置窗口与系统扩展都由它提供
- **实现分支 / PR**: `feature/protected-apps`，叠在 `feature/app-and-system-extension` 上，已快进合进 `main`
- **配套文档**: [使用指南](../Guides/UsingMassKillGuard.md)、[实现说明](../Internal/MassKillGuardImplementation.md)，随实现更新
- **网页版**: 同目录同名的 `.html`

## 摘要

用户在设置窗口里列出要保护的 App。脚本或 agent 想结束其中任何一个，哪怕只有一个，用 `pkill`、`killall` 还是 `kill`，都会被拦下并通知。每个 App 可以选只护主进程（默认），还是护住它的全部进程。用户自己在程序坞、「强制退出」窗口和活动监视器里退出不受影响。真要用命令结束，沿用现有的「放行一次」和「暂停」。

## 动机

现在的规则防的是「一次杀太多」：5 种以上程序，或 2 个以上 agent 会话。只杀错一个时它不管，使用指南的「它拦不住什么」第一条就是「只杀错一个进程」。

唯一的例外是设置里的「Never end」，一个都不许杀。但它不适合用来保护 App：

- 它按命令的开头几个词认，要写成 `herdr server` 这样；App 的进程名和路径用户不会写，也看不出写对没有。
- 直接 `kill <进程号>` 时，它跟着「Other signals」走，而那一项默认只记录、不拦。

## 前期调研

**现状代码**（路径省略 `MassKillGuardPackage/Sources/`）

- `KillPolicy.target(…)` 给每个目标算 `isProtected`，`verdict(ending:)` 见到一个受保护的就拒绝（`MassKillGuardCore/KillPolicy.swift:88`、`:103`）。`pkill`、`killall` 和信号两层都用它，所以加一种名单只要改这里就两层都生效。
- 信号层只在 `signalMode == .enforce` 时真的拒绝（`MassKillGuardEngine/SignalGuard.swift:48`），默认是 `.observe`。
- 一个来源碰过受保护的目标之后，`KillWindow` 会把它标成超标，一个时间窗内它碰的新目标全部拒绝（`MassKillGuardCore/KillWindow.swift:72`）。在只记录的模式下，这会把后面不相干的信号也记成「太多」。
- 系统服务（`/System/Library/CoreServices` 等目录里的 Apple 程序）发的信号一律放过（`MassKillGuardCore/DeadlySignal.swift:13`）。
- 自己人放过：目标是发送者所在启动链的后代时不管。目标是发送者的祖先时不算自己人，所以在「终端」里敲命令杀「终端」会被看到。
- `ProgramIdentity` 取最外层的 `.app`。Xcode 里的「模拟器」因此算作 Xcode，不能拿它来认用户点名的 App。

**一个 App 有多少进程**（本机实测）

`Xcode.app` 有 1 个主进程和 63 个别的进程，其中有编译工具；Google Chrome 1 加 13，Visual Studio Code 1 加 12。主进程的可执行文件都在 `<App>/Contents/MacOS/` 里，这一层之外的都是辅助进程。

**路径**

`/Applications/Safari.app` 是符号链接，进程的真实路径是 `/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/…`（26.6.2 与 27.2 相同），`realpath` 的结果与它一致。同一批系统程序里，有的进程报告的路径以 `/System/Cryptexes/` 开头，两种写法指同一处。

**小实验：从各处退出 App 时，信号是谁发的** —— 做法：26.6.2 虚拟机里用 `eslogger signal exit` 旁听，分别用四种方式结束系统自带的 App；再看活动监视器、`loginwindow`、程序坞的可执行文件用哪些函数。没有分支，脚本用完已删。

| 方式 | 谁发信号 | 证据 |
|---|---|---|
| `kill <进程号>` | 执行它的 shell | `signal 15 /bin/zsh -> …/Grapher` |
| `NSRunningApplication.forceTerminate()` | 调用它的程序自己 | `signal 15 /usr/bin/osascript -> …/Calculator` |
| `NSRunningApplication.terminate()`、`quit app "…"` | 没有信号，App 自己退出 | 只有 `exit 0`；App 能先提示保存 |
| 活动监视器 | 它自己 | 导入 `kill`，有 `sendSignal:toProcessID:…`；它在 `/System/Applications/Utilities`，不算系统服务 |
| 程序坞、「强制退出」窗口 | 程序坞、`loginwindow` | 都在 `/System/Library/CoreServices`，已经放过 |

前三种是旁听到的；后两种从可执行文件看出来，没有真的点过，放在检查点里由用户点一次。

## 提议方案

**名单**：设置里多一份「Protected apps」，每一项是一个 App 的位置加保护范围。默认是空的。

**保护范围**，每个 App 单独选：

- **Main process**（默认）：只护 `<App>/Contents/MacOS/` 里的可执行文件，也就是用户眼里的「App 还开着」。清理卡住的编译、结束某个网页进程都不受影响。
- **All processes**：`<App>/` 里的任何可执行文件都护。

**按位置认，不按 bundle id 认**：调试中的 App 常和装好的那份同一个 bundle id，按 id 认就停不掉调试的那份。添加时换成真实路径，去掉符号链接；`/System/Cryptexes/` 与 `/System/Volumes/Preboot/Cryptexes/` 当成同一处。App 被移走后，名单里照样留着，窗口里标出「不在那里了」。只有一种例外按名字认：下载后没移动过就打开的 App，系统从一个临时位置运行它，路径里看不出原来在哪，同名的那一项就算它。App 开着时被移走、原处换了新版的，系统报告的路径会跟着变，所以再看一次它启动时的完整路径（`argv[0]`）；比系统允许的路径还长的不看，免得有人用超长的参数拖慢守卫。

**一律拦，不看「Other signals」**：

- 受保护的 App 与现有「Never end」里的命令，直接 `kill` 也拦。那个设置之所以默认只记录，是因为数量上限可能误判正常操作；点了名的不存在误判。
- `pkill`、`killall` 会命中受保护的，整条命令不执行，和现在一样。
- `kill` 一串进程号时，只有受保护的那几个收不到信号，其余照原来的规则算。受保护的不计入「太多」，因为它们没有真的被结束。

**放过谁**：

- 活动监视器：用户本人点的。它发的所有信号都不再管，和程序坞、「强制退出」窗口一致。
- App 的主进程结束自己的其他进程：选了 All processes 时，App 正常工作也会这么做。包里另有一个 App 也在名单里时，外层 App 不能结束它。
- 现有的自己人、系统服务、放行一次、暂停，都照旧适用。

**护不住的要说出来**：iPhone App（运行位置没有证据）能加进名单，但窗口和 `status` 写明护不住。启动文件是脚本的写「可能护不住」：脚本换成 App 里的程序之后就护得住，一直由 `/bin/sh` 跑的护不住。刚加进来还没应用的也标出来。看是不是脚本要打开 App 的文件，所以只对 `/Applications`、`/System` 和各用户 `~/Applications` 里的 App 做，免得在「下载」这类文件夹里弹出授权框。

**改名单要输密码**，和其他设置走同一条路。密码框里先写「不再保护谁」，再写别的改动。

**告诉用户**：通知和详情里点名是哪个 App，不再说「Mass kill」；`kill` 被拦时说清它还在运行。

### 非目标

- 拦正常退出（`quit app "…"`、Command-Q）：没有信号可拦，而且 App 会先走自己的退出流程，能提示保存。
- 拦 `launchctl kill`、`launchctl bootout`：信号由 `launchd` 发，看不出是谁要求的；拦 `launchd` 会影响系统正常停服务。
- 按 bundle id 或签名认 App：理由见上。
- 保护 iPhone App：手上没有能试的，它的进程从哪里运行没有证据。
- 拦其他信号：只看会结束程序的 `HUP`、`INT`、`QUIT`、`ABRT`、`KILL`、`TERM`；其余的程序常拿来当通知用，拦了会误伤。
- 命令行里增删名单：`status` 能看，改就用窗口，或直接改 JSON。
- 从菜单栏一键保护某个正在运行的 App：先看名单好不好用。

## 改动地图

包内路径省略 `MassKillGuardPackage/Sources/`，测试省略 `MassKillGuardPackage/Tests/`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `MassKillGuardCore/ProtectedApp.swift` · `ProtectedApp` | 新增 | App 的位置与保护范围，判断一个可执行文件受不受保护、是不是主进程 | 名单的一项 | 1 |
| `MassKillGuardCore/KillPolicy.swift` · `KillPolicy`、`KillTarget` | 修改 | 加 `protectedApps`；`target(…)` 也看它，`KillTarget` 记下是谁受保护，好点对名字；`target(…)` 多一个「谁发的」 | 两层拦截共用同一套规则 | 1 |
| `MassKillGuardCore/ProtectedAppIndex.swift` · `ProtectedAppIndex` | 新增 | 把名单排成字典，从最里层的 App 往外查 | 名单很长时一条 `pkill` 也不能变慢 | 1 |
| `MassKillGuardCore/KillWindow.swift` · `KillWindow` | 修改 | 受保护的目标单独拒绝，不算进时间窗，也不把来源标成超标 | 免得连累同一来源的其他信号 | 1 |
| `MassKillGuardCore/DeadlySignal.swift` · `ActivityMonitor` | 新增 | 认出活动监视器 | 用户本人点的要放过 | 1 |
| `MassKillGuardInterface/GuardConfiguration.swift` · `GuardConfiguration.problem` | 修改 | 路径不是绝对路径、不以 `.app` 结尾、同一个 App 写了两次，都算写错 | 写错要说出来，不能悄悄不生效 | 1 |
| `MassKillGuardCoreTests/ProtectedAppTests.swift`、`KillPolicyTests`、`KillWindowTests`，`MassKillGuardEngineTests/FileTests` | 新增 / 修改 | 行为清单里的各条 | — | 1 |
| `MassKillGuardEngine/SignalGuard.swift` · `SignalGuard`、`SignalBursts` | 修改 | 受保护的不看 `signalMode`，一律拒绝；放过活动监视器和 App 自己的主进程；受保护的与「太多」分开记日志、分开限流通知 | 直接 `kill` 也要拦；「它还在运行」不能连带说到别的程序 | 2 |
| `MassKillGuardInterface/ProtectedAppText.swift` · `ProtectedAppText` | 新增 | 把名单写成一行字：范围、不在原处、路径写成了符号链接 | `status` 要用，又要能单独测 | 2 |
| `MassKillGuardInterface/VerdictText.swift` · `VerdictText`，`mass-kill-guard/Check.swift` | 新增 / 修改 | `check` 说出为什么会拦，受保护的点名是哪个 | 只说会拦，看不出是名单还是数量 | 2 |
| `mass-kill-guard/ControlCommands.swift` · `Status` | 修改 | 多一行列出受保护的 App，不在原处的标出来 | 界面坏了时也能看 | 2 |
| `mass-kill-guard-checks/ProtectionChecks.swift` | 新增 | 用临时搭的 `.app` 真的发信号 | 验收 | 2 |
| `MassKillGuardEngine/SettingsChange.swift` · `SettingsChange` | 修改 | 写明少保护了谁、范围缩小了谁、多保护了谁 | 输密码的人要看到 | 3 |
| `MassKillGuardAppCore/EventDetails.swift`、`EventNotification.swift` | 修改 | 受保护的有自己的说法，点名是哪个 | 「Mass kill stopped partway」不对 | 3 |
| `MassKillGuardInterface/LoggedEvent.swift` · `LoggedEvent` | 修改 | 认出受保护的那个叫什么，摘要换成自己的说法 | app 与扩展代发的通知要说同样的话 | 3 |
| `MassKillGuardEngine/UserNotifier.swift`、`GuardRequestHandler.swift` | 修改 | 代发的通知标题；放行与暂停的密码框补上受保护的 | 输密码的人要知道放过了什么 | 3 |
| `MassKillGuard/Main/GuardStatusView.swift`、`EventListViewController.swift` | 修改 | 说明里提到受保护的照样拦 | 原来的说明不再全对 | 3 |
| `MassKillGuardAppCoreTests/EventDetailsTests`、`EventNotificationTests`，`MassKillGuardEngineTests/SettingsChangeTests` | 修改 | 行为清单里的各条 | — | 3 |
| `MassKillGuardAppCore/SettingsModel.swift` · `SettingsModel` | 修改 | 加 `protectedApps`，编辑、还原、别处改过的提示都和其他项一样 | 设置窗口的数据 | 4 |
| `MassKillGuardAppCore/ProtectedApp+Bundle.swift` | 新增 | 从用户选的文件得到 `ProtectedApp`，换成真实路径 | Safari 这类是符号链接 | 4 |
| `MassKillGuardAppCore/ProtectedAppRow.swift` · `ProtectedAppRow` | 新增 | 窗口里一行的名字、范围与备注 | 不依赖界面，能单独测 | 4 |
| `MassKillGuardInterface/ProtectedAppPlace.swift` · `ProtectedAppPlace` | 新增 | App 在原处、不在了、写成了符号链接，还是护不住 | `status` 与窗口共用一份判断 | 4 |
| `MassKillGuardAppCoreTests/SettingsModelTests`、`ProtectedAppBundleTests` | 修改 / 新增 | 行为清单里的各条 | — | 4 |
| `MassKillGuard/Settings/ProtectedAppsViewController.swift` · `ProtectedAppsViewController`、`ProtectedAppCellView` | 新增 | 名单、添加、移除、选范围、从访达拖进来 | 界面 | 5 |
| `MassKillGuardAppCore/SettingsWindowPlacement.swift` · `SettingsWindowPlacement` | 新增 | 设置窗口能有多高、变高变矮时放在哪 | 两块屏幕之间不能来回跳；不依赖界面，能单独测 | 5 |
| `MassKillGuard/Settings/SettingsViewController.swift`、`SettingsWindowController.swift` | 修改 | 多一张卡片放名单；改信号层的说明文字；屏幕放不下时上面的卡片滚动 | 界面 | 5 |
| `MassKillGuard/InterfaceRenderer.swift`、`Scripts/check-app.zsh` | 修改 | 名单为空、有几项、有一项不在原处的画面；检查图片都在 | 验收 | 5 |
| `README.md`、`Documentations/Guides/UsingMassKillGuard.md`、`Documentations/Internal/MassKillGuardImplementation.md` | 修改 | 怎么用、拦不住什么、为什么受保护的不进时间窗 | 文档同批 | 1–5 |

## 架构图

改了什么：

```text
  MassKillGuardPackage/
    MassKillGuardCore
+     ProtectedApp                 path + scope: main process | all processes
+     ProtectedAppIndex            finds the innermost app of an executable
~     KillPolicy                   + protectedApps; target(…, sender:)
~     KillWindow                   protected targets are judged alone
+     ActivityMonitor              the user's own hand
    MassKillGuardInterface
~     GuardConfiguration           checks the paths
    MassKillGuardEngine
      LaunchGuard                  unchanged, asks KillPolicy
~     SignalGuard                  protected targets: never only recorded
~     SettingsChange               names what is no longer protected
    MassKillGuardAppCore
~     SettingsModel                + protectedApps
~     EventDetails, EventNotification
  MassKillGuard/Settings/
~     SettingsViewController
+       ProtectedAppsViewController
```

一个信号怎么走：

```text
  kill 4711
      |
      v
  SignalGuard.decide
      |-- sender is a system service, or Activity Monitor (+) ------> allow
      |-- target descends from the sender's lineage ----------------> allow
      |-- sender is the main process of the same app (+) -----------> judged like any other
      v
  is the target protected?  (a command in "Never end", or an app +)
      |
      |-- yes --> paused? ---------------> allow, log "paused"
      |           next kill allowed? ----> allow, log "allowed"
      |           otherwise -------------> deny in any mode (~), log "stopped", notify
      |
      '-- no ---> KillWindow counts it as before
                  only recorded, or stopped, as "Other signals" says
```

## 界面原型图

设置窗口，名单卡片放在现有两张卡片之间：

```text
┌─ SettingsWindowController : NSWindowController ─────────────────┐
│ SettingsViewController : XiblessViewController                  │
│ ┌ CardView ───────────────────────────────────────────────────┐ │
│ │ Other signals, Stop at, Within, Agents, Never end           │ │
│ └─────────────────────────────────────────────────────────────┘ │
│ ┌ + CardView ─ ProtectedAppsViewController ───────────────────┐ │
│ │ + titleLabel       Protected Apps                           │ │
│ │ + captionLabel     What is sent to end one of these is      │ │
│ │                    stopped. You can still quit them.        │ │
│ │ ┌ + NSTableView ──────────────────────────────────────────┐ │ │
│ │ │ [icon] Xcode                      [Main process   v]    │ │ │
│ │ │ [icon] Google Chrome              [All processes  v]    │ │ │
│ │ │ [ ? ]  Notes+                     [Main process   v]    │ │ │
│ │ │        Not at /Applications/Notes+.app any more         │ │ │
│ │ └─────────────────────────────────────────────────────────┘ │ │
│ │ + addButton [Add...]   + removeButton [Remove]              │ │
│ └─────────────────────────────────────────────────────────────┘ │
│ Applying needs an administrator's password.  [Revert] [Apply…]  │
│ ┌ CardView ───────────────────────────────────────────────────┐ │
│ │ Open at login, Remove Extension…                            │ │
│ └─────────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────────┘
```

名单为空时，表格里写：

```text
┌ + NSTableView ──────────────────────────────┐
│              No Protected Apps              │
│   Add one, or drag it here from Finder.     │
└─────────────────────────────────────────────┘
```

表格固定显示三行高，多了就滚动。窗口总高约 840 点；屏幕放不下时，上面几张卡片在窗口里滚动，「Apply…」那一行和最下面的卡片始终看得见。能有多高看标题栏在哪块屏幕；标题栏被拖到所有屏幕之外时，看离它最近的那块。

层级树：

```text
  SettingsWindowController : NSWindowController
~   SettingsViewController : XiblessViewController<NSView>
      noticeCardView, settingsCardView : CardView
+     CardView
+       ProtectedAppsViewController : XiblessViewController<NSView>    value: SettingsModel.protectedApps
+         titleLabel, captionLabel : NSTextField
+         NSScrollView
+           tableView : NSTableView                dataSource, delegate: ProtectedAppsViewController; takes apps from Finder
+             ProtectedAppCellView : NSTableCellView
+               imageView : NSImageView            icon of the app
+               nameLabel, remarkLabel : NSTextField
+               scopePopUp : NSPopUpButton         action: changeScope(_:)
+         addButton : NSButton                     action: addApps(_:), opens NSOpenPanel at /Applications
+         removeButton : NSButton                  action: removeSelectedApps(_:), also the Delete key
      applyView : HStackView
      CardView (app)
```

## 详细设计

名单的一项，在 `MassKillGuardCore`：

```swift
/// An app that nobody should end by accident.
public struct ProtectedApp: Codable, Hashable, Sendable {
    /// Which processes of an app are protected.
    public enum Scope: String, Codable, CaseIterable, Sendable {
        /// The one that the app itself runs as. While it is there, the app is open.
        case mainProcess
        /// Everything that is inside of the app, such as the compilers in Xcode.
        case allProcesses
    }

    /// Where the app is, without symbolic links.
    public var path: FilePath
    public var scope: Scope

    public init(path: FilePath, scope: Scope = .mainProcess)

    /// Whether a process that runs an executable is protected.
    public func protects(_ executablePath: FilePath) -> Bool
}
```

- 手写编码：`path` 存成普通字符串，好让人直接改 JSON；`scope` 缺了当 `mainProcess`。
- 主进程：去掉 App 的路径后，剩下的正好是 `Contents/MacOS/<名字>`。
- 临时位置：`/private/var/folders/<两段>/T/AppTranslocation/<UUID>/d/<名字>.app/…`（26.6.2 实测），这时按最后一段的名字认。
- 比对前两边都把开头的 `/System/Cryptexes/` 换成 `/System/Volumes/Preboot/Cryptexes/`，把 `/System/Volumes/Data/` 去掉。
- 用 App 自己的路径当前缀来比，不用 `ProgramIdentity`，这样 Xcode 里的「模拟器」也能单独保护。

规则：

```swift
public struct KillPolicy: Codable, Equatable, Sendable {
    /// The apps that nobody should end by accident. None by default.
    public var protectedApps: [ProtectedApp]

    /// - Parameter sender: The executable of the process that wants to end it, if
    ///   that is known. The main process of a protected app may end the others.
    public func target(
        _ process: ProcessIdentifier, executablePath: FilePath, arguments: [String], herdrPane: String?, sender: FilePath? = nil
    ) -> KillTarget
}

/// The protected apps of a policy, arranged so that an executable is looked up
/// among them instead of being compared with each.
package struct ProtectedAppIndex: Sendable {
    package init(_ apps: [ProtectedApp])
    /// The app that protects a process, or `nil` when none does.
    package func app(protecting executablePath: FilePath, from sender: FilePath? = nil) -> ProtectedApp?
}
```

`KillWindow.verdict(adding:from:at:policy:)` 在检查过「这个来源已获豁免」之后、计数之前，先看 `target.isProtected`：是就直接返回 `.deny(.protectedProgram(…))`，不动 `activities`。放行一次走的 `usePass` 会再问一遍，仍被拒，于是用掉放行并豁免这个来源，后面的信号都通过。

`SignalGuard.decide(_:)` 里 `isEnforcing` 变成「`signalMode == .enforce`，或目标受保护」。发送者的可执行文件交给 `target(…, sender:)`：从最里层的 App 往外看，先碰到「发送者是它的主进程」就不算受保护，先碰到「它护住目标」就算；不算的仍按普通目标计数。

配置文件：

```json
{
  "policy": {
    "protectedApps": [
      { "path": "/Applications/Xcode.app" },
      { "path": "/Applications/Google Chrome.app", "scope": "allProcesses" }
    ]
  }
}
```

设置窗口的模型：

```swift
extension SettingsModel {
    /// The protected apps, as the user has edited them, in the order of their names.
    public var protectedApps: [ProtectedApp] { get set }
    /// What the window shows about them. Looks for each of them on the disk.
    public var protectedAppRows: [ProtectedAppRow] { get }
    /// - Returns: The URLs that do not lead to an app.
    public func addProtectedApps(at urls: [URL]) -> [URL]
    public func removeProtectedApps(_ apps: [ProtectedApp])
    public func setScope(_ scope: ProtectedApp.Scope, of app: ProtectedApp)
}

extension ProtectedApp {
    /// Finds out where an app that the user has chosen really is.
    ///
    /// - Returns: `nil` when there is no app at the URL.
    public init?(at url: URL, scope: Scope = .mainProcess)
}
```

文字（英文界面）：

| 在哪 | 写什么 |
|---|---|
| 通知标题 | `Protected program not ended` |
| 通知正文 | `kill 4711 was about to end Xcode.`；整条命令没执行时：`pkill -f cat did not run, because it would have ended 14 processes of 2 programs including Xcode.` 下一行照旧是谁启动的、在哪 |
| 详情，信号层 | `Xcode is set to be protected. The signal did not reach it, so it still runs.` |
| 窗口里一行的备注 | `Not at … any more`、`Not protected, because … is not its real path. Add it again.`、`It starts with a script, so it may not be protected.`、`Not protected: iPhone apps run from another place.`、`Not protected until you apply this.` |
| 密码框，少了 | `no longer protect 1 app: "/Applications/Xcode.app"` |
| 密码框，范围缩小 | `protect only the main process of 1 app: "…"` |
| 密码框，多了 | `protect 1 more app: "…"`；范围扩大：`protect all processes of 1 app: "…"` |
| 密码框，放行与暂停 | 各补一句受保护的也包括在内 |
| `mass-kill-guard status` | `protected apps: Xcode, Google Chrome (all processes), Notes+ (not there any more)`；写成符号链接的：`Safari (not protected, its path has to be /System/Volumes/Preboot/…/Safari.app)`；主程序是脚本的：`Sample (may not be protected, it starts with a script)`；信号层只记录时另写 `signals: observing, except to what is protected` |
| `mass-kill-guard check` | `would be denied` 的下一行说为什么：`because this is protected: /Applications/Xcode.app` |

密码框里的路径太长时截掉前面，留下末尾的 App 名。

## 影响

### 用户可见变化

- 设置窗口多一张「Protected Apps」卡片，窗口变高约 230 点，屏幕放不下时在里面滚动。
- 「Never end」里的命令（默认 `herdr server`）从现在起直接 `kill` 也会被拦，以前默认只记录。
- 活动监视器发的信号不再管，一次选很多个强制退出也不拦。

### 可发现性

名单默认是空的：保护谁因人而异，默认保护某些 App 会让平时的 `killall` 莫名失败。入口在菜单 `Settings…`，使用指南写明怎么加。

### 数据与配置兼容

旧配置没有这一项，当成空名单。装回旧版时，旧版不认识这一项，会忽略它，也不会报错；旧版改设置时会把它丢掉。

## 落地步骤

测试照旧只在虚拟机里跑，编译经构建队列。虚拟机在 Ultra 上，用户在用时攒到能用的时候一起验收。

1. **规则**（已验证） —— `ProtectedApp`、`KillPolicy`、`KillWindow`、`ActivityMonitor`、`GuardConfiguration.problem`
   - 依赖：无
   - 行为：只护主进程时辅助进程不受保护；全护时包里任何可执行文件都受保护；名字只是开头相同的另一个 App（`Xcode.app` 与 `Xcode-26.6.0.app`）不受影响；Xcode 里的「模拟器」能单独保护；两种 Cryptex 写法算同一处；一个受保护的目标单独被拒，同一来源的下一个信号照常；受保护的不计入「太多」；路径写错或重复时说出哪里错；缺 `scope` 时只护主进程
   - 验收：单元测试 → 退出码 0；`mass-kill-guard check killall <名字>` 对一个临时 `.app` 说会拦、对它的辅助进程说不拦
   - 证据：前三步写完时单元测试 141 + 72 + 116 项全过；`mass-kill-guard check killall SampleMain` → `would be denied`，`… SampleHelper` → `would be allowed`
2. **两层拦截**（已验证） —— `SignalGuard`、`Status`、`ProtectionChecks`
   - 依赖：步骤 1
   - 行为：信号层只记录时，`kill` 受保护的主进程得到 `Operation not permitted`，进程还在，日志是 `stopped`；`pkill`、`killall` 命中它时不执行；它的辅助进程照常能杀，改成全护后不能；`herdr server` 同样一律拦；放行一次后能杀；暂停时能杀并记成 `paused`；App 的主进程能结束自己的辅助进程；一串进程号里只有受保护的留下
   - 验收：`run-virtual-machine-checks.zsh --installed` → 退出码 0，新增的 `protection:` 各项全过
   - 证据：前三步写完时，装进 26.6.2 虚拟机后 `mass-kill-guard-checks --installed protection` → 退出码 0，`11 passed, 0 failed`；最后一版上全部跑过，见「实测结果」
3. **说清楚**（已验证） —— `SettingsChange`、`EventDetails`、`EventNotification`、`GuardStatusView`
   - 依赖：步骤 1
   - 行为：密码框最先写不再保护谁；范围缩小也算损失；路径里有怪字符或太长时仍看得出是哪个 App；通知和详情点名是哪个，不说「Mass kill」；`herdr server` 用同样的说法
   - 验收：单元测试 → 退出码 0；`check-app.zsh --output` 写出的通知文字里有 `Protected program not ended`
   - 证据：单元测试同步骤 1；`check-app.zsh vm@… --output …` → 退出码 0，26 项 PASS，`notification-protected-signal.txt` 写着 `Protected program not ended` 与 `kill 4711 was about to end Xcode.`
4. **设置窗口的模型**（已验证） —— `SettingsModel`、`ProtectedApp.init?(at:)`
   - 依赖：步骤 1
   - 行为：加、删、改范围之后能还原；同一个 App 加两次只有一项；选中符号链接时存真实位置；选的不是 App 时不加；别处改了名单时提示；没改过的名单跟着新值走
   - 验收：单元测试 → 退出码 0，其中一项用系统的 `/Applications/Safari.app`
   - 证据：版本 `2026.1225.648`：单元测试 170 + 83 + 124 项全过，其中一项用系统的 `/Applications/Safari.app`
5. **设置窗口的界面**（已验证） —— `ProtectedAppsViewController`、`SettingsViewController`、`InterfaceRenderer`、`check-app.zsh`
   - 依赖：步骤 4
   - 行为：显示图标、名字与范围；不在原处的标出来；空名单有说明；没有选中时「Remove」是灰的；等密码时不能改；名单多时只滚动名单，窗口不变高
   - 验收：`check-app.zsh --update --output` → 退出码 0，亲眼看三种状态的深浅色图片；要你看：从访达拖进来、「Add…」的面板、Delete 键
   - 证据：`check-app.zsh vm@… --output …` → 退出码 0，27 项 PASS；看过空名单、有几项、有一项不在原处、名单很长的深浅色图片。要你看的三样并进 C1

C1. **检查点：从窗口里保护一个 App，它就杀不掉了**（已验证） —— 依赖：步骤 2、3、5
   - 验收：要你看，在 26.6.2 虚拟机里：加上「计算器」、输密码 → 终端里 `kill`、`killall Calculator` 都失败，通知点名 Calculator；活动监视器、程序坞、「强制退出」窗口各能退出它一次；从名单移除并输密码后，`killall` 又能结束它
   - 证据：用户在 26.6.2 虚拟机里把「计算器」加进名单并输了密码；日志里 15:09 从终端运行的 `killall Calculator` 是 `stopped`，原因 `protectedProgram`，通知由 app 发出。用程序坞、「强制退出」窗口、活动监视器退出不会留下日志，这里没有记录

步骤 3 与步骤 4 没有共同的文件，可以同时做。

## 实测结果

- 全部在 macOS 26.6.2 虚拟机里跑，版本 `2026.1225.648`，用 Swift 6.4.2 编译。
- 单元测试 377 项（170 + 83 + 124）全过。
- 真实检查：`protection:` 14 项全过；其余 38 项全过，2 项按设计跳过。重演事故的那条命令，一个程序都没有结束。
- 界面检查 27 项全过：没有密码时不放行，扩展退出约 1 秒后自己回来，窗口 0.1 秒内出现。
- 名单里有 0、300、1000 个 App 时，对 324 个进程的 `pkill -f .` 作一次判断分别要 0.01、0.02、0.02 秒。
- 没有自动验证：两块屏幕之间拖设置窗口，从访达拖进来，Delete 键；macOS 27.2 上还没跑过。

## 后续项

- **两块屏幕之间拖设置窗口**：虚拟机只有一块屏幕，只有单元测试；装到真机时看一眼高度会不会来回变。
- 从菜单栏直接保护一个正在运行的 App：先用一阵设置窗口里的名单，看有没有必要。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-25 | Created as Draft | 用户试用新版没有问题，希望再能保护指定的 App |
| 2026-12-25 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 用户选定 |
| 2026-12-25 | 两种保护范围都支持，每个 App 单独选，默认只护主进程 | 用户要两种都有；默认只护主进程，免得保护 Xcode 后清理编译也被拦 |
| 2026-12-25 | 受保护的一律拦，「Never end」里的命令也一样 | 点了名的不会误判，不需要先观察；用户选定 |
| 2026-12-25 | 放过活动监视器发的所有信号 | 用户本人点的，与程序坞、「强制退出」窗口一致；用户选定 |
| 2026-12-25 | 按位置认 App，不用 bundle id | 调试中的 App 常和装好的同一个 id，按 id 认就停不掉调试的那份 |
| 2026-12-25 | 受保护的目标不进时间窗 | 它没有真的被结束；进了时间窗会连累同一来源的其他信号，只记录时还会记出误导的日志 |
| 2026-12-25 | 名单默认为空 | 默认保护某些 App 会让平时的 `killall` 莫名失败 |
| 2026-12-25 | 用户批准，开始实现 | 每步交给新开的 agent，按顺序做，不并行；用户选定 |
| 2026-12-25 | 从临时位置运行的 App 按名字认 | 实测系统这样运行下载后没移动过的 App，按位置认就护不住；同名的另一份也会被护住，宁可多护 |
| 2026-12-25 | 护不住的 App 能加进名单，但写明护不住 | 直接拒绝说不清原因；不说，用户会以为护住了 |
| 2026-12-25 | 名单排成字典再查 | 逐项比较时，1000 个 App 让一次判断从 0.01 秒变成 0.4 秒；机器忙时可能超过 3 秒的上限而放行 |
| 2026-12-25 | 看 `argv[0]` 认 App | App 开着时被换成新版，旧进程的路径会变，只看可执行文件就悄悄失去保护；`argv[0]` 谁都能改，但只会让自己多受保护 |
| 2026-12-25 | 只拦 6 种会结束程序的信号 | 其余的信号程序常拿来当通知用，拦了会误伤；界面上不写「任何信号」 |
| 2026-12-25 | 主程序是脚本的写「可能护不住」 | 其中一部分会换成 App 里的程序，那之后护得住，一律写护不住就说过头了 |
| 2026-12-25 | 设置窗口按标题栏所在的屏幕定高 | 按窗口的大半在哪块屏幕算，会随高度变，在一高一低两块屏幕之间来回变高变矮 |
| 2026-12-25 | 最低 Swift 版本提到 6.4 | 用户定的，三个包一起提；随 Xcode 27 |
| 2026-12-25 | Implemented | 用户在 26.6.2 虚拟机里试过后决定落地。使用指南、实现说明、已裁决的审查发现已随实现更新；没有需要登记的新术语 |
