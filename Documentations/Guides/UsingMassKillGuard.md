# 使用 MassKillGuard：什么时候拦、怎么放行

> 面向装了它的人。命令列表看 `README.md`，这里只写光看命令看不出来的事。标「实测」的来自 macOS 26.6.2 虚拟机。

## 被拦下时你会看到什么

- 命令本身说不出原因：`pkill`、`killall` 显示 `Killed: 9`（退出码 137），循环 `kill` 报 `Operation not permitted`。
- 系统通知说明是哪条命令、会结束多少、在哪个 herdr 窗格。它显示为「脚本编辑器」发的，要是关了「脚本编辑器」的通知就看不到。同一来源 10 秒内只弹一次。
- 细节都在 `mass-kill-guard log --json` 里，包括命中的程序和是谁启动了这条命令。

## 什么算太多

同一来源 1 秒内满足一条就拦：

| 条件 | 说明 |
|---|---|
| 5 种以上程序 | 一个 `.app` 里的所有进程算一种；其他按可执行文件算。同一种杀多少个都行 |
| 2 个以上 agent 会话 | `claude`、`codex`、`agy`；同一个 herdr 窗格里的算一个会话 |
| `herdr server` | 一个就拦，它一死所有窗格都没了 |

不算进去的：同一个终端窗格里启动的东西，别的窗格算；没有权限结束的；系统服务发的信号。打开信号层后实测注销和重启各一次，没有拦任何东西。

## 确实要杀一大片

```sh
sudo mass-kill-guard allow
pkill -f '……'
```

60 秒内有效，只放行一次，`--for 300` 可以改时长。要管理员密码，所以 agent 不能替自己放行。

拿不准会命中谁，先看：`mass-kill-guard check pkill -f cat -u me -n`。它在匹配词后面发现像选项的东西时会提醒。

## 信号层先观察再打开

装好时只有 `pkill`、`killall` 会被拦，其他信号只记录成 `observed`。用几天后看 `mass-kill-guard log`：

- 没有 `observed`，或者都是该拦的：`sudo mass-kill-guard enforce`。
- 有正常操作：先别打开，看是谁发的，改下面的配置。

打开之后，信号层在拦住之前会先放过几个，最多 4 种程序；`pkill`、`killall` 则一个都不会死。

## 改数字

配置在 `/Library/Application Support/MassKillGuard/Configuration.json`，改完立即生效，写错了就用默认值，直到改对为止，`mass-kill-guard status` 会说明哪里不对。`programLimit`、`agentSessionLimit` 写 0 表示关掉那条规则。缺的项也用默认值：

```json
{
  "signalMode": "enforce",
  "policy": {
    "programLimit": 5,
    "agentSessionLimit": 2,
    "windowSeconds": 1,
    "agentProgramNames": ["claude", "codex", "agy"],
    "protectedCommands": [["herdr", "server"]]
  }
}
```

## 它拦不住什么

- 只杀错一个进程。
- 故意绕过的：每隔一秒多杀一个，或者分散到许多不相干的来源。
- 服务没在运行、卡住或算不出来的时候，一律放行。算不出来的会记进系统日志：`log show --last 1d --predicate 'subsystem == "local.mass-kill-guard"'`。`mass-kill-guard status` 看它在不在。
