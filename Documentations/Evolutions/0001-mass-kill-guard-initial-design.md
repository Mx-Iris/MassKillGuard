# 0001 - 防大批量杀进程的后台工具：初始设计

- **状态**: Implemented
- **作者**: Mx-Iris
- **创建日期**: 2026-12-23
- **最后更新**: 2026-12-24
- **所属愿景**: 无
- **关联提案**: swift-endpoint-security 的 0001（Endpoint Security 的 Swift 封装），本工具是它的第一个使用者
- **实现分支 / PR**: `feature/mass-kill-guard-initial-design`，已快进合进 `main`
- **配套文档**: [使用指南](../Guides/UsingMassKillGuard.md)、[实现说明](../Internal/MassKillGuardImplementation.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

新建后台工具 `mass-kill-guard`，防止一条命令误杀一大片进程。`pkill`、`killall` 启动时先算出会命中谁，涉及 5 种以上不同的程序就不让它启动，一个进程都不死；循环 `kill`、别的语言发的信号，由第二层停在同一条线上。拦下后立刻拒绝，弹系统通知说明是哪条命令、会杀掉谁；确实要杀时，用一条需要管理员密码的命令临时放行。

## 动机

- 2026-12-23 02:07:28，Ultra 上一个 agent 想停掉自己卡住的 `cat`，执行了 `pkill -f 'cat' -u me -n`。macOS 的 `pkill` 遇到第一个匹配词就不再解析选项，`-u`、`me`、`-n` 都成了匹配词，而 `/Applications/` 里就含有 `cat`。一秒内 260 个进程退出，几乎所有 app 和其他 agent 会话一起没了，本意只是停掉 1 个。
- 事后加的命令行拦截（`Repositories/Scripts/destructive-command-guard.sh`，`PreToolUse` hook）只检查 agent 直接写出的命令。它自己的文档列着看不到的：脚本文件里的、Python 等别的解释器做的、目标存在变量里的，以及用户自己在终端里敲的。
- 杀进程无法撤销，也快得来不及反应：40 个进程不到 1 毫秒就杀完。只有在系统层面、动手之前拦才有用。

## 前期调研

**`pkill` 与 `killall`**

- 源码在 `/Volumes/AppleOSS/distribution-macOS/adv_cmds/pkill/pkill.c` 与 `shell_cmds/killall/killall.c`。选项串是 `DF:G:ILP:U:ac:d:fg:ilnoqt:u:vx`，用 `getopt` 解析，遇到第一个非选项参数就停；几个匹配词之间是「或」，`-u`、`-g`、`-P` 等条件之间是「且」；默认排除自己和自己的所有祖先进程，`-a` 才包括。
- `pkill -l` 不是「只列出」，照样会杀；只列出的是 `killall` 的 `-l`、`-s`、`-d`。`killall` 的信号选项（`-9`、`-TERM`）可以写在任何位置，`pkill` 的只能是第一个参数。
- 不带 `-f` 时比的是 `argv[0]` 的最后一段，取不到才用最长 15 字节的进程名；带 `-f` 时比整条命令行，参数之间用空格连接。
- `pkill` 与 `pgrep` 是同一个文件的两个名字（同一个 inode，链接数 2）。系统对同一个文件的启动是一条一条问的（见 swift-endpoint-security 的指南），所以在决定 `pkill` 的过程中不能再运行 `pgrep` 去数，两边会互等到超时；`killall -s` 之于 `killall` 也一样。匹配只能自己实现。

**平时怎么用**

- 从本机的对话记录里提取出 772 条含 `pkill` 或 `killall` 的命令。最常见的是停掉一个正在调试的 app（`pkill -x PrivateSymbols`）、一种残留工具（`pkill -TERM -x ibtoold`）、重启一个系统组件（`killall Dock`），都只涉及一两种程序。清理卡住的编译会一次杀几十个进程，但也只有一两种程序。
- 所以区分「误杀」与「正常清理」的是涉及几种程序，不是几个进程。

**本机条件**

- 两台 Mac 都是 macOS 27.2，SIP 都已关闭，临时签名加上 Endpoint Security 权限就能运行，不用等 Apple 批准。本机没有带这个权限的描述文件。
- Ultra 上装着 ClearanceKit 5.0（也用 Endpoint Security）。它只管文件访问，不管进程与信号；系统允许多个客户端并存，互不影响。
- `swift-proc` 0.1.0 能列进程、查父进程，没有读命令行参数的接口，要自己用 `sysctl` 的 `KERN_PROCARGS2` 读。

**验证过什么**（虚拟机里做的一次性实验，代码在 `/tmp/spikes/mass-kill-guard`，未进仓库）

- **小实验：信号层能不能杀到一半时止住** —— 做法：授权所有信号，同一来源杀满 5 个就拒绝后面的，各起 40 个目标；结论：每发一个信号都要等回答，所以能准确止住，起初「信号层来不及、只能兜底」的估计不成立；证据：`pkill`、`killall`、shell 内建 `kill` 的循环、`/bin/kill` 的循环、`xargs kill`、8 个并行的 `xargs -n1`，全部是 `allowed 5, denied 35`、活下来 35 个；`kill -TERM -1` 40 个全部活着。
- **小实验：归到谁头上** —— 结论：循环 `/bin/kill` 与 `xargs -n1` 每个信号来自不同的进程，只按发送进程算会漏，按发送进程和它的父进程各记一份就都能止住。
- **小实验：代价** —— 结论：每个信号从 1.2 微秒变成 43.9 微秒，启动程序没有变慢（1044 对 955 微秒，在波动之内）；空闲时 10 秒内一个信号都没有。
- **小实验：匹配要多久** —— 做法：读出 632 个进程的命令行并匹配正则；结论：未优化的构建 29 毫秒，离 15 秒的期限很远。
- **小实验：后台程序怎样通知用户** —— 做法：root 进程经 `launchctl asuser` 以登录用户的身份运行 `osascript`；结论：能弹出，显示为「脚本编辑器」发的；证据：`usernoted` 日志里有 `Presenting … shouldPresent: true`。
- **小实验：签名** —— 结论：临时签名的程序能作为 `LaunchDaemon` 运行，没有要求授权完全磁盘访问；用 Developer ID 签名、没有描述文件时一启动就被杀（退出码 137，`The code contains a Team ID, but validating its signature failed`）。

## 提议方案

**两层，同一套规则。**

1. **启动层**：`pkill`、`killall` 启动时，照它们自己的规则算出会命中哪些进程，超标就不让启动。一个进程都不会死。其他程序的启动一律放行并让系统记住，之后不再来问。
2. **信号层**：每个会结束进程的信号都先问一遍，同一来源超标后，后面的全部拒绝。它管启动层看不到的一切：循环 `kill`、Python、`kill -1`、别处装的 `pkill`。代价是拦住之前已经死了几个，最多 4 种程序。

**怎样算超标。** 同一来源在 1 秒内满足任一条：

- 涉及 5 种以上不同的程序。app 按最外层的 `.app` 算一种，里面的辅助进程不另算；其他按可执行文件的路径算。
- 涉及 2 个以上不同的 agent 会话（`claude`、`codex`、`agy`），或者 `herdr` 的服务进程——它一死，所有会话都没了。

同一种程序杀多少个都放行。

**哪些不算进去。**

- 自己人：发送者在同一个会话（session）里的启动链上，任何一个进程的后代——从 `kill`、`xargs`、脚本一直到终端里的 shell。编译脚本超时后清掉自己起的一串工具、模拟器关机、herdr 关掉一个窗格，都属于这种。到会话为止，是因为终端里每个 shell 自成一个会话，再往上是终端或 `herdr server`，底下挂着所有别的窗格，那些不是自己人。唯一的例外是 `sudo`：它在终端里会给命令另开一个会话，链条从它这里穿过去。
- 反正杀不掉的：发送者没有权限结束的进程，以及谁都杀不掉的 `launchd`。
- 系统自己的服务发的信号：`/usr/libexec`、`/usr/sbin`、`/sbin`、`/System/Library/CoreServices`、`/System/Library/PrivateFrameworks` 下的系统程序。注销、关机、重启不受影响。`/System` 的其他地方不算：Tcl、Ruby、JavaScript 的解释器和「终端」都在那里，它们听人指挥。

**来源怎么算。** 启动链上的每个进程各记一份，任一份超标就拦：脚本里反复跑 `pgrep … | xargs kill`，每轮的 `kill` 和 `xargs` 都是新进程，只有脚本是同一个。`launchd` 与系统服务不记。

**拦下之后。**

- 立刻拒绝。`pkill` 被启动层拦下时，终端里只显示 `Killed: 9`；被信号层拦下时，`kill` 报 `Operation not permitted`。
- 弹系统通知：哪条命令、会杀掉几种程序几个进程、来自哪个 herdr 窗格或哪个目录，以及怎么放行。同一来源 10 秒内只弹一次。
- 写一行日志，含完整命令行、命中名单与来源的进程链。

**确实要杀。** 运行 `sudo mass-kill-guard allow`，60 秒内下一次大批量杀进程放行，用过即失效；放行的命令发出的信号，信号层也一路放过。要管理员密码，所以 agent 不能自己放行。

**先看后拦。** 启动层装上就生效，它算得准。信号层先只记录、不拒绝，用几天日志确认没有误伤，再运行 `sudo mass-kill-guard enforce` 打开。

**出毛病时放行。** 算不出来、超时、程序崩溃，一律放行，算不出来的写进系统日志；后台服务由 `launchd` 自动拉起。宁可漏拦一次，不能让整台机器的命令都跑不了。

### 非目标

- 不拦单个进程的误杀：分不清是不是有意的。
- 不拦故意绕过的：每隔几秒杀一个、分散到许多不相干的来源。防的是手误，不是恶意。
- 不管删除文件：现有的命令行拦截在管，要在系统层面做是另一件事。
- 不替代现有的命令行拦截：它能在 agent 动手前讲清原因和正确写法，两者都留着。
- 不做图形界面：看日志和状态用命令就够了。
- 不做弹窗询问：等待期间别处的 `pkill` 也要排队，而且人不在时没有意义。

## 改动地图

全部是新增，新仓库 `Personal/CLI/MassKillGuard`。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Package.swift` | 新增 | 逻辑库、可执行文件、检查程序、测试；依赖 swift-endpoint-security（本地路径）、swift-proc、swift-argument-parser、FrameworkToolbox | 包骨架 | 1 |
| `MassKillGuardCore/KillCommand.swift` · `KillCommand` | 新增 | 解析 `pkill`、`killall` 的参数 | 启动层要知道它想杀谁 | 1 |
| `MassKillGuardCore/ProcessSnapshot.swift` · `ProcessSnapshot`、`RunningProcess` | 新增 | 一次读出全部进程：身份、父进程、用户、命令行、启动时间 | 匹配与归属都要用 | 2 |
| `MassKillGuardCore/ProcessSelection.swift` · `ProcessSelection` | 新增 | 照 `pkill`、`killall` 的规则选出进程 | 不能再运行 `pgrep` | 2 |
| `MassKillGuardCore/KillPolicy.swift` · `KillPolicy`、`Verdict`、`KillTarget`、`ProgramIdentity`、`AgentSession` | 新增 | 把进程归成一种程序或一个 agent 会话，从命中名单得出放行或拒绝，附原因 | 判断标准是几种程序；两层共用一套规则 | 3 |
| `mass-kill-guard/Evaluation.swift` · `EvaluationWorker`、`Evaluate` | 新增 | 在单独的子进程里比对，没有权限、有时间和内存上限 | 匹配词谁都能写，一条短正则就能吃掉几十 GB 或算上几小时 | 4 |
| `MassKillGuardCore/KillPlan.swift` · `KillPlan` | 新增 | 一条命令实际会结束谁，去掉自己人和杀不掉的 | 判断前先算清楚 | 3 |
| `MassKillGuardCore/CommandLineReader.swift`、`OptionScanner.swift`、`SignalName.swift`、`DeadlySignal.swift` | 新增 | 读进程的参数与环境、照 `getopt` 读选项、信号名、会结束进程的信号与系统服务 | 匹配与解析的零件 | 1、2、5 |
| `MassKillGuardCore/KillWindow.swift` · `KillWindow` | 新增 | 按来源记最近 1 秒的目标 | 信号一个一个来，要攒着看 | 5 |
| `mass-kill-guard/Check.swift`、`Daemon.swift`、`ControlCommands.swift`、`GuardPaths.swift` | 新增 | `daemon`、`check`、`status`、`log`、`allow`、`enforce`、`observe`，以及文件放在哪 | 用户和 `launchd` 的入口 | 2、4、6 |
| `mass-kill-guard/LaunchGuard.swift` · `LaunchGuard` | 新增 | 授权 `exec`，对 `pkill`、`killall` 下结论 | 启动层 | 4 |
| `mass-kill-guard/GuardContext.swift` · `GuardContext` | 新增 | 两层共用的状态：配置、时间窗、放行、日志与通知 | 放行要从启动层带到信号层 | 4 |
| `mass-kill-guard/SignalGuard.swift` · `SignalGuard` | 新增 | 授权 `signal`，经 `KillWindow` 下结论 | 信号层 | 5 |
| `mass-kill-guard/UserNotifier.swift` · `UserNotifier` | 新增 | 以登录用户的身份弹通知 | 被拒的命令自己说不出原因 | 6 |
| `mass-kill-guard/EventLog.swift` · `EventLog` | 新增 | 每次拦下或会拦下时写一行 JSON | 事后能查，也用来判断有没有误伤 | 6 |
| `mass-kill-guard/Pass.swift` · `Pass` | 新增 | 读写临时放行 | 确实要杀时有路可走 | 6 |
| `mass-kill-guard/GuardConfiguration.swift` · `GuardConfiguration` | 新增 | 种类上限、时间窗、会话上限、信号层开关 | 数字要能调 | 4 |
| `install.sh`、`local.mass-kill-guard.plist` | 新增 | 编译、临时签名、装进 root 才能改的目录、注册后台服务、卸载 | 装起来一条命令 | 7 |
| `mass-kill-guard-checks/`、`Scripts/run-virtual-machine-checks.zsh`、`Scripts/check-installation.zsh` | 新增 | 在虚拟机里真的杀一遍，核对谁死谁活 | 测试进程拿不到权限 | 4 起每步补 |
| `Tests/MassKillGuardCoreTests/`、`Tests/MassKillGuardTests/`、`Tests/TestingSupport/` | 新增 | 解析、匹配、判断、时间窗，以及配置、日志、放行文件的单元测试 | 每步的行为清单 | 1 起 |
| `README.md`、`Documentations/Guides/UsingMassKillGuard.md`、`Documentations/Internal/MassKillGuardImplementation.md`、`Documentations/Internal/SettledReviewFindings.md` | 新增 | 自述、使用指南、实现说明、已裁决的审查发现 | 有看不出来的契约：何时拦、怎么放行、出错时放行 | 7 |

## 架构图

模块，全部新增：

```text
MassKillGuard
+ mass-kill-guard                 one executable: daemon and commands
+   LaunchGuard                   authorize exec: pkill, killall
+   SignalGuard                   authorize signal: everything else
+   Evaluation                    a worker without rights compares the names
+   UserNotifier, EventLog, Pass, GuardConfiguration
      |
      v
+ MassKillGuardCore               pure logic, no root needed
+   KillCommand -> ProcessSelection -> Verdict
+   KillWindow  -------------------> Verdict
+   KillPlan, KillPolicy, ProcessSnapshot
      |                                 |
      v                                 v
  swift-proc                      swift-endpoint-security (used by the executable)

+ mass-kill-guard-checks          kills real targets, virtual machines only
```

两层各自怎么走：

```text
pkill / killall starts                        any process sends a deadly signal
  -> LaunchGuard                                -> SignalGuard
       parse arguments                               sender is a system service? -> allow
       worker: snapshot, give up rights              target is the sender's own?  -> allow
       worker: select like the tool                  KillWindow of everyone in its lineage
       -> KillPolicy.verdict  <--- same rules --->   -> KillPolicy.verdict
            |- allow -> it runs                           |- allow -> delivered
            `- deny  -> "Killed: 9", nobody dies          `- deny  -> EPERM, target survives
                 `----------------> EventLog, UserNotifier <----------------'
                        a Pass turns the next deny into allow, once
```

## 界面原型图

无，只有命令行与系统通知。输出样例见详细设计。

## 详细设计

### 逻辑库

```swift
/// What a command line asks pkill or killall to do.
public struct KillCommand: Equatable, Sendable {
    public enum Tool: String, Sendable { case pkill, killall }

    /// Returns `nil` when the tool would not end several processes at once: it rejects its arguments,
    /// only lists, asks before each process, or can only pick one.
    public init?(tool: Tool, arguments: [String])

    public var signalNumber: Int32
    public var selection: ProcessSelection
    /// Operands that look like options. The tool searches for them.
    public var misplacedOptions: [String]
}

public struct ProcessSelection: Equatable, Sendable {
    /// The processes the tool would signal, computed like the tool does it. `nil` when the tool would
    /// give up because of an invalid pattern.
    public func processes(in snapshot: ProcessSnapshot, pickedBy command: ProcessIdentifier) -> [RunningProcess]?
}

/// What a command would really end, apart from the family of whoever runs it.
public struct KillPlan: Sendable {
    public var targets: [KillTarget]
    public var verdict: Verdict
    public init?(_ command: KillCommand, runBy process: ProcessIdentifier, in snapshot: ProcessSnapshot, policy: KillPolicy)
}

public struct RunningProcess: Hashable, Sendable {
    public var identifier: ProcessIdentifier
    public var parentIdentifier: ProcessIdentifier
    public var realUser, effectiveUser: UserIdentifier
    public var session: pid_t
    /// `nil` when the program was replaced or deleted while it runs.
    public var executablePath: FilePath?
    public var arguments: [String]
    public var herdrPane: String?
    // process group, real group, terminal, start time, short name
}

public struct ProcessSnapshot: Sendable {
    public static func current() throws -> ProcessSnapshot
    public func ancestors(of identifier: ProcessIdentifier) -> [RunningProcess]
}

/// Processes that count as one: everything in an app, or everything with one executable.
public struct ProgramIdentity: Hashable, Sendable {
    public init(executablePath: FilePath)
}

public struct KillPolicy: Codable, Equatable, Sendable {
    public var programLimit: Int            // default 5, 0 turns the rule off
    public var agentSessionLimit: Int       // default 2, 0 turns the rule off
    public var windowSeconds: Double        // default 1
    public var agentProgramNames: Set<String>    // claude, codex, agy
    public var protectedCommands: [[String]]     // herdr server

    public func verdict(ending targets: some Sequence<KillTarget>) -> Verdict
}

public enum Verdict: Equatable, Sendable {
    case allow
    case deny(Reason)

    public enum Reason: Equatable, Sendable {
        case manyPrograms(Int)
        case severalAgentSessions(Int)
        case protectedProgram(ProgramIdentity)
    }
}

/// The targets of each source within the window. Once a source is over the limit it stays denied until it
/// has been quiet for a window.
public struct KillWindow: Sendable {
    public mutating func verdict(
        adding target: KillTarget, from sources: [ProcessIdentifier], at time: Double, policy: KillPolicy
    ) -> (verdict: Verdict, targets: [KillTarget])
    /// Lets everything from a source through until it is quiet.
    public mutating func exempt(_ source: ProcessIdentifier, at time: Double)
}
```

- **解析**：自己写一个与 BSD `getopt` 行为相同的循环，不用 `getopt` 本身，它有全局状态。信号选项先摘出来：`pkill` 只看第一个参数，`killall` 看全部参数。`killall` 的 `-l`、`-s`、`-d`，两者的 `-I`（逐个询问），以及参数不合法时，都不会成批杀进程，返回 `nil`。
- **匹配**：用 `regcomp` / `regexec`，与原工具用同一套正则实现，`REG_EXTENDED`，`-i` 加 `REG_ICASE`。在单独的子进程里做：它先读完进程表，再降成 `nobody`，超过 3 秒或 256 MB 就被杀掉，当成算不出来。匹配词谁都能写，守卫却以 root 运行，而系统的正则库一旦开始就停不下来：实测 `((((a{255}){255}){255}){255})` 20 秒吃掉 41 GB 内存，`((a?){50}){9}b` 对 1 MB 的命令行要算几分钟。
- **agent 会话**：`argv[0]` 的最后一段在名单里就是 agent 进程；会话用环境变量 `HERDR_PANE_ID` 区分，没有就用进程号。
- **算不出来**（正则不合法、比对太慢或太占内存、进程表读取失败）：放行，写进系统日志（`subsystem` 为 `local.mass-kill-guard`）。正则不合法时 `pkill` 自己会报错退出；`killall -m` 不会，它从碰到那个词起改成按字面名匹配，本工具照做。

### 后台服务

- 一个 `EndpointSecurityClient`，授权 `exec` 与 `signal`，兜底都是 `.allow`。信号事件很少，不会挤满内核队列；不订阅任何高频通知。
- `exec`：目标不是 `/usr/bin/pkill` 或 `/usr/bin/killall` 的，答 `.allow(cachesResult: true)`，同一个文件以后不再问。`pgrep` 与 `pkill` 是同一个文件，只放行、不缓存。
- 只管会结束进程的信号：`SIGHUP`、`SIGINT`、`SIGQUIT`、`SIGABRT`、`SIGKILL`、`SIGTERM`。
- 日志与通知排在另一条队列上，不耽误回答；通知在单独的线程里发。它要启动 `launchctl`、`sudo`、`osascript`，这些启动同样会来问本服务，在闭包里等就会互等。命令行内容经 `osascript` 的参数传入，不拼进脚本文本。
- 信号层的一连串信号合成一条日志、一次通知，等来源安静 1 秒再写；来源一直不停的，满 5 秒也写。
- 放行记在 `/var/db/mass-kill-guard/pass`，只有 root 能写。服务每次要拒绝之前看一眼，有效就删掉并放行。
- 可执行文件装在 `/Library/PrivilegedHelperTools/local.mass-kill-guard`，`/usr/local/bin/mass-kill-guard` 是指向它的链接。以 root 运行的程序不能放在用户可写的目录里，否则谁都能替换它。

### 命令与输出

```text
$ mass-kill-guard check pkill -f 'cat' -u me -n
would be denied: ends 260 processes of 143 programs
  31	/Applications/Safari.app
  12	/Applications/Xcode.app
pkill searches for -u -n too: it reads no options after the first pattern

$ mass-kill-guard status
running since Dec 24, 2026 at 9:12:03 AM
pkill and killall: enforcing, signals: observing
last 7 days: 3 stopped, 1 would have been stopped, 0 allowed

$ sudo mass-kill-guard allow
the next mass kill within 60 seconds goes ahead
```

通知：

```text
Mass kill stopped
pkill -f cat -u me -n would have ended 260 processes of 143 programs.
Pane w7:pG in ~/Projects/Example. To allow it: sudo mass-kill-guard allow
```

- `check` 不用 root、不会杀进程，写命令前可以先问一遍。它在匹配词后面发现选项时单独提醒，正是事故的成因。
- 用的是配置里的数字，也看信号：不会结束进程的信号说明是无害的。
- 进程数、程序数是样例，不是实测。

## 影响

### 用户可见变化

- 一次杀进程涉及 5 种以上程序时会被拒绝，并弹通知。原来有意这样做的，先运行 `sudo mass-kill-guard allow`。
- 平时的 `pkill -x 某个app`、`killall Dock`、清理编译进程不变，`pkill` 每次多约 60 毫秒。

### 可发现性

- 通知里直接写着怎么放行。`mass-kill-guard --help` 列出全部命令。
- 启动层默认开启，信号层默认只记录，理由见提议方案「先看后拦」。

### 数据与配置兼容

- 配置在 `/Library/Application Support/MassKillGuard/Configuration.json`，没有就用默认值；读不出来时用默认值并写日志。
- 日志在 `/Library/Logs/MassKillGuard/events.jsonl`，超过 10 MB 换一个新文件，留一份旧的。

### 平台与最低版本

- macOS 26 及以上。

### 发布

- 需要 `com.apple.developer.endpoint-security.client` 权限；临时签名只在关闭 SIP 的机器上能用。以后要在开着 SIP 的机器上装，得先拿到带这个权限的描述文件。
- 公司那台要装，得等 swift-endpoint-security 有了远端：那个库目前只在 Ultra 上。

## 落地步骤

所有测试与检查只在虚拟机里跑，本机只编译。虚拟机验收都指 `Scripts/run-virtual-machine-checks.zsh`，默认用 macOS 26.6.2 那台；会真的杀掉一大片进程的检查，不在用户开着的 27.2 那台上跑。

1. **包骨架与参数解析** —— `Package.swift`、`KillCommand`
   - 依赖：无
   - 行为：匹配词之后的选项当成匹配词；`-9`、`-TERM`、`-SIGTERM` 都认得；合写的选项（`-fn`）与带值的选项（`-uroot`、`-u root`）结果相同；`killall` 的 `-l`、`-s`、`-d` 与两者的 `-I` 不算杀进程，`pkill -l` 算
   - 验收：`swift test` → 退出码 0；事故那条命令解析出 4 个匹配词、没有用户条件
   - 证据：`swift test`（虚拟机里）退出码 0，63 项通过；`accident` 一项核对那条命令解析出 4 个匹配词、没有用户条件
2. **进程快照、匹配与 `check` 命令** —— `ProcessSnapshot`、`ProcessSelection`、`check`
   - 依赖：步骤 1
   - 行为：结果与系统的 `pgrep`、`killall -s` 一致，包括排除自己和祖先、`-f`、`-x`、`-v`、`-v -n`、`-v -o`、`-v -F`、`-P`、`-g`、`-u`、`-t`，以及重复写的条件；单独的 `-n`、`-o` 只选一个，选中 `herdr server` 时照样拦；程序被升级替换后仍在运行的进程照样算；读不到命令行的进程按进程名比
   - 验收：虚拟机里用 60 组参数分别跑 `mass-kill-guard check --list` 与 `pgrep` / `killall -s` → 名单逐个相同（允许两次之间新起或退出的进程不同）
   - 证据：`PASS check lists what pgrep and killall list`：80 组命令行逐个相同
3. **判断规则** —— `ProgramIdentity`、`AgentSession`、`KillPolicy`、`Verdict`
   - 依赖：步骤 2
   - 行为：同一个 app 的辅助进程只算一种；100 个 `swift-frontend` 放行；5 种程序拒绝、4 种放行；两个 agent 会话拒绝、一个放行；`herdr` 一个就拒绝；同一会话里启动链上任何进程的后代都不算，终端里别的窗格算；没权限杀的不算
   - 验收：`swift test` → 退出码 0，每条行为一项
   - 证据：单元测试「What is too much」「What a command would do」「Services of the system」全部通过
4. **后台服务与启动层** —— `daemon`、`LaunchGuard`、`GuardConfiguration`、检查程序与脚本
   - 依赖：步骤 3
   - 行为：超标的 `pkill`、`killall` 不让启动，一个目标都不死；不超标的照常；其他程序的启动不变慢；有人用极慢或极占内存的正则时，别的程序照常启动；服务崩溃后被 `launchd` 拉起，期间一切放行
   - 验收：虚拟机检查 → 起 6 种程序共 60 个目标，`pkill -f` 命中全部时以 137 结束、60 个都在；只命中一种时 40 个全部结束；连续启动 500 次 `/usr/bin/true` 的平均耗时，装前装后相差不到 10%
   - 证据：`PASS a pkill that hits six programs does not start, and nobody ends`：60 个都在；一种程序 40 个全部结束；启动 `/usr/bin/true` 装前平均 1165 微秒、装后 1147 微秒；4 条恶意正则同时跑时照常工作；杀掉守卫后一切放行

C1. **检查点：事故重演** —— 依赖：步骤 4
   - 验收：在 26.6.2 虚拟机的登录会话里原样执行 `pkill -f 'cat' -u vm -n` → 命令以 137 结束，桌面、Finder 与终端都还在，前后两次进程清单里少掉的只有这条命令自己
   - 证据：`PASS the command of the accident ends nothing`：原本会结束 52 个进程、39 种程序，Finder、程序坞和其他 app 都还在

5. **信号层** —— `SignalGuard`、`KillWindow`
   - 依赖：步骤 4
   - 行为：shell 内建 `kill`、`/bin/kill`、`xargs`、Perl 的循环都停在第 5 种程序；`kill -1` 一个都不死；脚本清掉自己起的 8 种工具放行；注销与关机不受影响；只记录的模式下全部放行但有日志
   - 验收：虚拟机检查 → 每种杀法一项，前 4 种程序结束、其余全部活着；虚拟机注销一次、重启一次，日志里没有拦下任何东西
   - 证据：shell 内建 `kill`、`/bin/kill`、`xargs`、8 个并行的 `xargs`、Perl、Tcl、Ruby、循环 `sudo kill` 各剩 36 个，`kill -1` 剩 40 个；脚本清掉自己起的 8 种工具放行；打开信号层后注销、重启虚拟机各一次，没有拦任何东西
6. **通知、日志与放行** —— `UserNotifier`、`EventLog`、`Pass`、`status`、`log`、`allow`、`enforce`、`observe`
   - 依赖：步骤 5
   - 行为：拦下时弹一次通知，10 秒内同一来源不重复；命令行里的引号与反斜杠原样显示；没有登录用户时只写日志；放行 60 秒内有效、只用一次；普通用户不能放行
   - 验收：虚拟机检查 → 系统日志里有 `Presenting`，内容与命令一致；`allow` 之后第一次放行、第二次拒绝；普通用户运行 `allow` 报错退出
   - 证据：`PASS the user is told once about each source`：系统日志里一条 `Presenting`；`allow` 后第一次放行、第二次拒绝；普通用户 `allow` 报错。通知的文字要你看一眼
7. **安装与文档** —— `install.sh`、`local.mass-kill-guard.plist`、README、指南、实现说明
   - 依赖：步骤 6
   - 行为：一条命令装好或更新；`--uninstall` 清得干净；重启后自动运行；安装目录普通用户不可写
   - 验收：两台虚拟机各装一次、卸载一次，26.6.2 那台再重启一次 → 重启后 `status` 显示正在运行，卸载后文件与服务都不在
   - 证据：`Scripts/check-installation.zsh` 在两台虚拟机上都通过：安装、更新、被杀后自己回来、卸载干净；26.6.2 另外重启一次，自动运行且设置还在

C2. **检查点：装到 Ultra 上** —— 依赖：步骤 7
   - 验收：要你做：运行 `./install.sh`（以自己的身份运行，它会在需要时要密码）；之后用几天，`mass-kill-guard log` 里没有误拦，再运行 `sudo mass-kill-guard enforce` 打开信号层
   - 证据：（实现时填）

## 实测结果

最后一次验证（两台虚拟机，最新代码）：

| 虚拟机 | 真实检查 | 单元测试 | 安装检查 |
|---|---|---|---|
| macOS 26.6.2 | 26 项通过，含事故重演 | 63 项通过 | 11 项通过，含注销与重启 |
| macOS 27.2 | 没有跑，用户开着这台，不在上面成片杀进程 | 63 项通过 | 8 项通过，没有重启 |

代价：

| 项目 | 没装 | 装了 |
|---|---|---|
| 启动一个程序 | 1165 微秒 | 1147 微秒 |
| 运行一次 `pkill`（480 个进程） | 18 毫秒 | 约 80 毫秒 |
| 守卫自己占的内存 | — | 9 MB |

- **恶意正则**：4 条同时跑（两条吃内存、一条骗过估算、一条算几分钟），期间启动 10 个从没启动过的程序共不到 8 秒，守卫内存不超过 200 MB，之后照常拦。
- **在 macOS 27.2 上试用**：拦下 8 种程序的 `pkill` 一个都不死，放行后 8 个都结束，循环 `kill` 死 4 个后拦住；用户自己试过，没有问题。
- **没做的**：没有装到真机上，平时用会不会误拦还不知道。

## 后续项

- **图形界面与系统扩展**：用户试用后定的下一步：真正日常使用之前，先做成带图形界面的 app，由系统扩展来拦。另起提案。
- **装到公司那台**：swift-endpoint-security 已有私有远端，那台有了两个仓库的检出就能装；要不要装由用户决定。
- **告诉 agent 为什么被拦**：agent 只看得到 `Killed: 9`。可以加一个 hook，在命令以 137 结束时查日志、把原因讲给它。先看通知够不够用。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-23 | Created as Draft | 一条写错的 `pkill` 杀掉 260 个进程，现有的命令行拦截看不到脚本里的 |
| 2026-12-23 | 单独做一个工具，要能拦，不只是记录 | 用户选择 |
| 2026-12-23 | 管所有程序，否掉「只管 agent 会话」 | 用户选择；手误不分是谁，不在 herdr 里开的 agent 也要管到 |
| 2026-12-23 | 按涉及几种程序判断，否掉「按进程数」 | 用户选择；清理编译会一次杀几十个同类进程，按数量会误拦 |
| 2026-12-23 | 直接拒绝并通知，否掉「弹窗询问」 | 用户选择；人不在时也安全，等待期间别处的 `pkill` 会一起排队 |
| 2026-12-23 | 可选工序：用了带验收、做小实验，没用独立方案对比 | 用户选择 |
| 2026-12-23 | 两层都做，否掉「只在启动时拦、信号层兜底」与「只做信号层」 | 实测信号层能准确止住，但会先死几个；启动层一个都不死，却只认得 `pkill` 与 `killall` |
| 2026-12-23 | 否掉「包一层假的 `pkill`」 | 写绝对路径就绕过去了，别的语言发的信号也看不到 |
| 2026-12-23 | 临时签名，不用 Developer ID | 实测没有描述文件的 Developer ID 签名会被系统拒绝；两台 Mac 都关了 SIP |
| 2026-12-23 | 用户批准，开始实现 | 在当前会话里逐步做，只提交到本地仓库；步骤前后相依，不并行 |
| 2026-12-23 | 来源与自己人都按同一会话里的整条启动链算，否掉「只算到父进程」 | 只算父进程两头都错：脚本反复跑 `xargs kill` 时每轮都能再杀几种；终端里直接敲的循环 `kill`，父进程是 `herdr server`，所有窗格都成了自己人 |
| 2026-12-23 | 比对放进受限的子进程，否掉「先估算正则大小」 | 普通用户的一条命令就能让 root 服务吃掉几十 GB 内存或占住线程；估算试过两版，审查都找得到绕过的写法 |
| 2026-12-23 | 启动链穿过 `sudo` | 在终端里它给命令另开会话，循环 `sudo kill` 否则一个都拦不住（实测 40 个全死） |
| 2026-12-23 | 日志用 FrameworkToolbox 的宏写进系统日志 | 全局规则；大小由系统管，普通用户灌不满磁盘 |
| 2026-12-23 | 规则的数字写 0 表示关掉 | 按字面比较会变成拒绝一切 |
| 2026-12-23 | 实现完成，待用户看过后收尾 | 7 步与事故重演都已验证；装到 Ultra 上由用户自己运行安装命令。配套文档为使用指南、实现说明、已裁决的审查发现；没有需要登记的新术语 |
| 2026-12-24 | 建 GitHub 私有仓库并推送 `main` | 用户选择，让两台 Mac 的代码一致，取代「只提交到本地仓库」；swift-endpoint-security 同时有了远端 |
| 2026-12-24 | Implemented | 用户在 macOS 27.2 虚拟机里试过，没有问题。不直接装到两台 Mac 上，先做图形界面与系统扩展（见后续项） |
