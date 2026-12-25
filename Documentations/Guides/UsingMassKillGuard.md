# 使用 MassKillGuard：看状态、放行、暂停、改设置

> 面向装了它的人。安装步骤与命令列表看 `README.md`，这里写界面上每一处是什么意思，以及光看界面和命令看不出来的事。标「实测」的来自 macOS 26.6.2 虚拟机。

拦截由系统扩展来做，app 只负责显示和提请求。退出 app 之后照样拦，只是看不到状态。

## 菜单栏图标

| 图标 | 菜单第一行 | 意思 |
|---|---|---|
| 盾牌，里面一个勾 | `Protecting this Mac` | 超标的命令和信号都拦 |
| 半边涂实的盾牌 | `Protecting this Mac`，下面一行 `Signals: only recorded` | `pkill`、`killall` 会拦，其他信号只记录，发给受保护的程序的照样拦 |
| 圆圈里的暂停符号 | `Paused until …` | 到那个时间为止什么都不拦，只记录 |
| 划掉的盾牌 | `Not running` | 没有东西在保护这台 Mac；菜单里多出 `Set Up…` |
| 盾牌，里面一个感叹号 | 多一行 `Next mass kill: allowed until …` | 下一次大批量杀进程会放行，用掉或到点就恢复原样 |
| 空心盾牌 | `Connecting…` | app 刚打开，还没问到结果 |

菜单里还可能多出两行：`Waiting for the password…` 表示有一个密码框在等你；`The settings file is damaged, so the standard ones apply` 表示配置文件写坏了，正在用默认值，原因看设置窗口。

再往下是最近 5 次记录，点一条就在窗口里打开它。

## 被拦下时你会看到什么

- 命令本身说不出原因：`pkill`、`killall` 显示 `Killed: 9`（退出码 137），循环 `kill` 报 `Operation not permitted`。
- 系统通知说明是哪条命令、会结束多少、谁启动的、在哪个 herdr 窗格或目录。同一来源 10 秒内只通知一次；「太多」和「碰到受保护的」各算各的，可能各来一条。

通知的标题说明是为什么拦、拦在哪一步：

| 标题 | 意思 |
|---|---|
| `Mass kill stopped before it began` | `pkill`、`killall` 会结束太多，整条命令没有执行 |
| `Mass kill stopped partway` | 一个接一个的信号太多了，从超标起拦下，之前收到信号的可能已经结束 |
| `Protected program not ended` | 碰到了受保护的 App 或 `Never end` 里的命令，正文点名是哪个，它还在运行 |

最后一种的正文有两种说法：

- `kill 4711 was about to end Xcode.`：受保护的没有收到信号。同一条命令里的其他进程不归这条通知管，照原来的规则算，可能已经结束。
- `pkill -f cat did not run, because it would have ended 14 processes of 2 programs including Xcode.`：整条命令没有执行，一个都没结束。

通知上有两个按钮：

| 按钮 | 做什么 |
|---|---|
| `Show` | 打开窗口，显示这一次的详情。直接点通知也一样 |
| `Allow Next Time…` | 弹出密码框，输对了才放行。命令已经被拦掉，要在 60 秒内自己再执行一遍 |

app 没开，或者没有允许它发通知时，由扩展代发：那种通知显示为「脚本编辑器」发的，标题只分 `Mass kill stopped` 与 `Protected program not ended` 两种，没有这两个按钮，正文里写着放行用的命令。只关掉横幅、保留通知中心的，算已经通知过，不再代发。

## 记录窗口

菜单里选 `Show Events`。左边是记录，最新的在最上面；右边是详情：完整命令、为什么拦（算太多，或碰到了受保护的哪一个）、会结束哪些程序各几个、由谁启动、在哪个目录和 herdr 窗格。选中一条按 Command-C，复制整条命令。

工具栏的筛选：`All` 全部，`Stopped` 被拦的，`Recorded` 只记录的，`Let go` 因为放行或暂停而通过的。

扩展没在运行时，窗口先显示引导，告诉你还差哪一步；点 `Show Recorded Events` 仍能看以前的记录。

日志只留最近的：满 10 MB 换一个新文件，再留一个旧的。通知太旧、记录已经不在时，窗口显示 `Not in the Log Any More`。

## 什么算太多

同一来源 1 秒内满足一条就拦：

| 条件 | 说明 |
|---|---|
| 5 种以上程序 | 一个 `.app` 里的所有进程算一种；其他按可执行文件算。同一种杀多少个都行 |
| 2 个以上 agent 会话 | `claude`、`codex`、`agy`；同一个 herdr 窗格里的算一个会话 |
| `herdr server` | 一个就拦，它一死所有窗格都没了 |
| 受保护的 App | 一个就拦，见[保护指定的 App](#保护指定的-app) |

不算进去的：同一个终端窗格里启动的东西，别的窗格算；没有权限结束的；系统服务和活动监视器发的信号。打开信号层后实测注销和重启各一次，没有拦任何东西。

## 确实要杀一大片

菜单里选 `Allow Next Mass Kill…`，输密码，60 秒内执行那条命令。只放行一次，受保护的 App 也包括在内。

拿不准会命中谁，先看：`mass-kill-guard check pkill -f cat -u me -n`。会被拦时，它还说明原因：碰到了哪个受保护的程序，或者程序、agent 会话太多。它在匹配词后面发现像选项的东西时会提醒。

要连着清理很多次，用 `Pause`，可选 15 分钟、30 分钟、1 小时。到点自动恢复，`Resume` 可以提前结束，不用密码。暂停期间不会用掉已经给出的放行。没有「永久关闭」；真要长期停用，就在系统设置里关掉扩展（app 不会再去打开它），或者移除扩展。

密码每次都要重新输，刚输过也一样，所以 agent 不能替自己放行。密码框由系统弹出，正文写明要放行什么；**不是你自己点出来的，就按取消**。密码框开着时退出 app，框会留在屏幕上，但输对了也没有作用。

## 设置

菜单里选 `Settings…`。上半部分是守卫的设置，包括[受保护的 App](#保护指定的-app)，改完点 `Apply…` 并输密码才生效，`Revert` 放弃修改。屏幕放不下时这一部分可以滚动，两个按钮一直看得见：

| 设置 | 意思 | 默认 |
|---|---|---|
| `Other signals` | `Only record` 只记录，`Stop` 拦下。`pkill`、`killall` 不受它影响，一直会拦；`Never end` 里的命令和受保护的 App 也一样 | `Only record` |
| `Stop at` … `programs` | 几种不同的程序算太多，0 表示不限 | 5 |
| `Stop at` … `agent sessions` | 几个 agent 会话算太多，0 表示不限 | 2 |
| `Within` … `seconds` | 同一来源的信号隔多久以内算同一次。写 0 就每个信号单独看，循环 `kill` 基本拦不住 | 1 |
| `Agents` | 哪些程序算 agent，用逗号隔开 | `agy, claude, codex` |
| `Never end` | 一个都不许杀的命令，用逗号隔开；一个词里有空格要加引号：`'my program' run` | `herdr server` |

下半部分只和 app 有关，点了马上生效：

- `Open at login`：登录后自动打开 app。不勾也照样拦。
- `Remove Extension…`：移除扩展，要输密码。之后什么都不拦、也不记录，设置和日志还在；要装回来，在窗口的引导里点 `Install`。

**信号层先观察再打开。** 用几天后看窗口里 `Recorded` 的记录：没有，或者都是该拦的，就把 `Other signals` 改成 `Stop`；里面有正常操作就先别打开，看是谁发的，再改上面的数字。打开之后，信号层在拦住之前会先放过几个，最多 4 种程序；`pkill`、`killall` 则一个都不会死。

## 保护指定的 App

在设置窗口的 `Protected Apps` 里列出不许误杀的 App。哪怕只杀它一个，用 `pkill`、`killall` 还是 `kill`，都会拦下并通知，和 `Other signals` 选什么无关；只有[很少用来结束程序的信号](#它拦不住什么)不管。名单默认是空的。

1. 点 `Add…` 选 App，可以一次选几个；也可以从访达直接拖进列表。
2. 在右边选保护范围。
3. 点 `Apply…` 并输密码。输之前名单只是改了样子，还没有生效。

要去掉就选中它，按 `Remove` 或 Delete 键，同样要 `Apply…` 和密码。等密码期间名单不能改。

| 范围 | 护住什么 | 什么时候选 |
|---|---|---|
| `Main process`（默认） | 只护 App 自己那个进程，它在，App 就还开着 | 大多数 App。它启动的其他进程照样能清理 |
| `All processes` | App 包里的所有程序 | 辅助进程死了也会丢东西的 App。App 自己用 `killall` 之类的命令清理辅助进程时也会被拦 |

拿 Xcode 来说：编译工具也在 `Xcode.app` 里。选 `Main process`，Xcode 不会被误杀，卡住的编译还能用 `killall` 清掉；选 `All processes`，清理编译也会被拦。装在 App 包外面的程序，两种都不管。

**你自己退出不受影响**：Command-Q、程序坞、「强制退出」窗口、活动监视器都照常。真要用命令结束它，先[放行一次或暂停](#确实要杀一大片)。

同时列出一个 App 和它包里的另一个 App（例如 Xcode 和里面的「模拟器」），里面那个按自己的范围保护，外层 App 也不能结束它。

守卫按位置认 App，不按名字：同一个 App 的另一份拷贝、正在调试的那份，都不受保护。只有一种例外：下载后没移动过就打开的 App，系统会从一个临时位置运行它，看不出原来在哪，这时按名字认，同名的另一份也会被护住。

列表里的 App 下面出现一行小字，说明它现在没有受到保护，或者可能护不住：

| 小字 | 怎么办 |
|---|---|
| `Not at … any more` | App 被移走或删掉了，图标变成问号。放回原处就自动恢复；换了地方就移除它，再添加一次 |
| `Not protected, because … is not its real path. Add it again.` | 路径写成了符号链接，例如直接在配置文件里写 `/Applications/Safari.app`。用 `Add…` 再选一次这个 App，会换成真实位置 |
| `Not protected until you apply this.` | 刚加进名单，还没生效。点 `Apply…` 并输密码 |
| `It starts with a script, so it may not be protected.` | App 的主程序是脚本，可能护不住：脚本一直运行，进程就是 `/bin/sh` 之类，认不出是它；脚本换成包里的程序继续运行，就护得住。加进去、`Apply…` 之后自己试一次，办法见[下面](#试一下护不护得住) |
| `Not protected: iPhone apps run from another place.` | 在 Mac 上运行的 iPhone App，还不清楚它的进程从哪里运行。没有办法保护，可以移除 |

小字太长会截断，鼠标停在上面能看到全文；停在这一行的其他地方能看到 App 的完整路径。

「主程序是脚本」这一行只对放在 `/Applications`、`/System` 或某个用户的 `~/Applications` 里的 App 显示。放在别处的不去打开它的文件，免得每次打开设置窗口都可能弹出文件夹授权框；所以没有这行小字不等于一定护得住。

**App 开着时被换成新版**，例如 `brew upgrade --cask` 把旧的移走、原处放一份新的：还在运行的旧进程照样受保护。选了 `All processes` 时，这个旧的主进程结束自己的辅助进程也可能被拦，重新打开 App 就恢复正常。

### 试一下护不护得住

打开 App，在终端里看名单有没有认出它，这条命令不会真的结束任何东西：

```sh
mass-kill-guard check killall <名字>
```

`<名字>` 是「活动监视器」里显示的进程名。出现 `would be denied`，下一行是 `because this is protected: …` 加上这个 App 的路径，就护得住。`would be allowed` 要看命中了几个：一个都没有（`ends 0 processes`）是名字不对，命中了它却放行，就护不住。

## 界面坏了时用命令行

命令行不经过 app，直接读写守卫的文件，两边看到的是同一份事实：

```sh
mass-kill-guard status             # 在不在运行、保护了哪些 App、暂停到几点、配置有没有写错
mass-kill-guard check killall node  # 会命中谁、拦不拦、为什么，不真的执行
mass-kill-guard log --json         # 每次记录的全部细节
sudo mass-kill-guard allow         # 放行一次，--for 300 可以改时长
sudo mass-kill-guard pause         # 暂停 15 分钟，--for 最长 3600 秒
sudo mass-kill-guard resume
sudo mass-kill-guard enforce       # 其他信号也拦；observe 改回只记录，发给受保护的程序的照样拦
```

也可以直接改 `/Library/Application Support/MassKillGuard/Configuration.json`，保存后立即生效。写错了就用默认值，直到改对为止；这期间设置窗口不让改，免得盖掉你的内容。缺的项用默认值：

```json
{
  "signalMode": "enforce",
  "policy": {
    "programLimit": 5,
    "agentSessionLimit": 2,
    "windowSeconds": 1,
    "agentProgramNames": ["claude", "codex", "agy"],
    "protectedCommands": [["herdr", "server"]],
    "protectedApps": [
      { "path": "/Applications/Xcode.app" },
      { "path": "/Applications/Google Chrome.app", "scope": "allProcesses" }
    ]
  }
}
```

`protectedApps` 默认是空的，上面两项只是例子。`path` 要写完整的真实路径，不能是符号链接；`scope` 是 `mainProcess` 或 `allProcesses`，不写就是前者。路径不是以 `/` 开头、不以 `.app` 结尾，或者同一个 App 写了两次，整个文件都算写错。键名写错则不会报错，那一项只是不起作用：改完用 `mass-kill-guard status` 看一眼名单在不在。

## 签名到期之前重装一次

用开发证书签名的版本会到期，证书和描述文件都是一年，以先到的为准。`install.sh` 装完时会说是哪一天。到期之后系统可能不再启动它，**菜单栏图标也会一起消失，不会有任何提醒**，所以要在那天之前重新运行一次 `./install.sh`，不用卸载，也不用再允许扩展。

忘了是哪天，就再看一次：

```sh
codesign -d --extract-certificates=/tmp/mass-kill-guard-certificate /Applications/MassKillGuard.app
openssl x509 -inform DER -in /tmp/mass-kill-guard-certificate0 -noout -enddate
security cms -D -i /Applications/MassKillGuard.app/Contents/embedded.provisionprofile 2> /dev/null | plutil -extract ExpirationDate raw -
```

加 `--ad-hoc` 编译的是临时签名，不会到期，但要一直关着 SIP（系统完整性保护）。第二条命令报错、说找不到文件，就是这一种。

从一种签名换到另一种，系统当成另一个扩展：安装时会弹密码框移除旧的，之后要在系统设置里再允许一次。设置和日志都在。按了取消，就什么都不变。

## 卸载

登录在屏幕前，在仓库里运行 `./install.sh --uninstall`。系统会弹密码框，输对之后扩展停用，再删掉 app、命令行、登录项、设置和日志；日志想留着就先把 `/Library/Logs/MassKillGuard` 复制走。

- 按了取消：什么都没删，守卫照常工作。
- 提示要重启：什么都还没删。重启后再运行一次，这次不用密码。
- **不要用 `rm` 直接删 app**：扩展会继续运行，而能移除它的只有 app。已经删了，就先运行 `./install.sh` 装回来，再卸载。

## 它拦不住什么

- 只杀错一个进程，而它不在 `Protected Apps` 或 `Never end` 里。怕误杀哪个 App，就把它加进名单。
- 用别的信号结束的。守卫只看 6 种信号：`HUP`、`INT`、`QUIT`、`ABRT`、`KILL`、`TERM`，也就是平时用来结束程序的那些，`kill` 不写信号就是 `TERM`。`kill -SEGV`、`kill -USR1` 之类一律放过，受保护的 App 也一样：程序常拿这些信号当通知用，拦了会让正常的通信失败。
- 结束 iPhone App：加进名单也护不住，列表和 `mass-kill-guard status` 会注明。
- 结束主程序是脚本的 App：可能护不住，同样会注明，自己[试一下](#试一下护不护得住)。
- 启动后换成 App 包外面的程序来运行的 App：护不住，窗口也看不出来。拿不准就加进去后用 `mass-kill-guard check killall <名字>` 试。
- 正常退出受保护的 App，例如 `osascript -e 'quit app "Xcode"'`：没有信号可拦，App 会先提示保存。
- 用 `launchctl` 停掉的，例如 `launchctl kill`、`launchctl bootout`：信号由系统的 `launchd` 发，看不出是谁要求的。
- 故意绕过的：每隔一秒多杀一个，或者分散到许多不相干的来源。
- 扩展没在运行、卡住或算不出来的时候，一律放行。算不出来的会记进系统日志：`/usr/bin/log show --last 1d --predicate 'subsystem == "local.mass-kill-guard"'`。
