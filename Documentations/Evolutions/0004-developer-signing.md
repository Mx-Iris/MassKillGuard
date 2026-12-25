# 0004 - 用开发证书签名

- **状态**: Implemented
- **作者**: Mx-Iris
- **创建日期**: 2026-12-25
- **最后更新**: 2026-12-25
- **所属愿景**: 无
- **关联提案**: [0002](0002-app-and-system-extension.md)（图形界面与系统扩展），签名与安装流程由它定下，这里替换其中「临时签名」的部分
- **实现分支 / PR**: 直接在 `main` 的检出里做，接着用户在 Xcode 里改好的签名设置
- **配套文档**: [实现说明](../Internal/MassKillGuardImplementation.md)第 12、17、20 条，[使用指南](../Guides/UsingMassKillGuard.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

默认改用团队的 Apple Development 证书签名，扩展带上 Apple 批给团队的 Endpoint Security 权限，不再靠临时签名。签名有了固定的身份，扩展只接受同一团队签的程序连接。安装时会说明这份签名到哪天为止。没有证书的机器和虚拟机加 `--ad-hoc`，照旧用临时签名。

已经装着临时签名版的，第一次换要在屏幕上输密码移除旧扩展，再允许一次新的；设置和日志都留着。

## 动机

- 0002 写着「没有权限，要向 Apple 申请」，这个前提不成立：团队已经有开发用的 Endpoint Security 权限，只是没在这个扩展的标识符上打开。当时只看了本机有没有带这项权限的描述文件，没有问用户。
- 临时签名每次编译都变，扩展认不出谁是自己的 app。任何程序都能连上它，冒充 app 说「已经通知过用户」，拦截的通知就不再发（实现说明第 15 条）。
- 临时签名必须一直关着 SIP（系统完整性保护）。

## 前期调研

**权限与描述文件**

- 受管权限由 Apple 分给团队，再在具体标识符的 Capabilities 页打开；有时只批给开发用途（Apple 帮助「Provisioning with managed capabilities」「Capability Requests」）。
- 描述文件（provisioning profile）列着允许的权限、证书和设备。`system-extension.install` 不用申请，自动签名就会带上。
- 用真证书签名、带受限权限却没有描述文件的程序，一启动就被系统杀掉，关了 SIP 也一样（0001 实测）。单个可执行文件嵌不了描述文件，所以命令行不能带 Endpoint Security 权限。

**小实验：团队能不能给这两个标识符签名** —— 做法：标识符与正式版相同的空壳 app 加扩展，自动签名，`xcodebuild -allowProvisioningUpdates`。结论：权限在标识符上打开之前失败，打开之后成功。

| 问题 | 结论 | 证据 |
|---|---|---|
| 权限没打开时 | 描述文件生成了，但没有这项权限 | `error: … Endpoint Security capability needs to be assigned to your team and bundle identifier by Apple` |
| 打开之后 | 扩展的描述文件带 `endpoint-security.client` | `** BUILD SUCCEEDED **`，退出码 0 |
| 描述文件多久到期 | 一年，2027-12-25 | `ExpirationDate` |
| 能在哪些机器上用 | 团队登记过的 4 台 Mac | `ProvisionedDevices` |

**现状代码**

- `install.sh` 用 `CODE_SIGNING_ALLOWED=NO` 编译，装的时候才做临时签名；开头就要求 SIP 关着。
- 系统按团队加标识符认扩展，没有团队时 `systemextensionsctl list` 的团队一栏是 `-`。
- 能移除扩展的只有包含它的 app（实现说明第 19 条），所以旧扩展要在换掉旧 app 之前移除。
- `NSXPCListener.setConnectionCodeSigningRequirement(_:)`（macOS 13 起）让系统替服务拒绝签名不符的连接。

**没有验证的**（推测）

- 描述文件或证书到期后，已经装好的扩展还能不能启动。按不能处理：安装时取两者里更早的那天提醒。
- 开着 SIP 的 Mac 上能不能用。脚本不再拦，但没试过。

## 提议方案

**编译**：`install.sh` 默认让 Xcode 自动签名，描述文件由 Xcode 生成或更新。Release 去掉调试用的 `get-task-allow` 权限，免得别的程序借它钻进 app。命令行用同一张证书签，不带任何权限。证书按哈希选，因为续期后会有两张同名的。

**安装**：看拿到的成品是谁签的，再决定怎么做。

- 有团队：原样安装，不重签。动系统之前先查描述文件：程序声明的权限它是不是都允许、这台 Mac 在不在设备清单里、过没过期。不查的话，装完扩展起不来，系统也不说原因，而旧扩展已经没了。
- 没有团队：和以前一样，在要装的那台做临时签名，并要求 SIP 关着。

**换签名**：已装的扩展属于另一个团队（或没有团队）时，先用旧 app 弹密码框移除旧扩展，确认停了再装新的。取消密码框就什么都不改。同一团队之间的更新不受影响，仍然不用再允许。

**连接**：扩展自己由团队签名时，只接受同一团队签的程序。密码核验照旧，它挡的是另一件事：这一条只防冒充，不能防住钻进 app 里的程序。

### 非目标

- 不公证、不用 Developer ID 发布：权限只批了开发用途。发布另起提案，见后续项。
- 不在菜单里提醒快到期：先由安装时的提示和 README 说明，见后续项。
- 不把虚拟机登记进团队：检查仍用临时签名，能测到的都一样。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `MassKillGuard.xcodeproj` | 修改 | 自动签名、团队、app 与扩展的权限文件；Release 去掉 `get-task-allow` | 由 Xcode 签名 | 1 |
| `MassKillGuardPackage/Sources/MassKillGuardEngine/CodeSignature.swift` · `CodeSignature` | 新增 | 读出自己的团队，写成对方要满足的条件 | 只接受同一团队 | 1 |
| `MassKillGuardExtension/main.swift` | 修改 | 有团队时给监听加上条件，并记进日志 | 同上 | 1 |
| `MassKillGuardPackage/Tests/MassKillGuardEngineTests/CodeSignatureTests.swift` | 新增 | 条件写得对不对、系统程序没有团队 | 测试 | 1 |
| `MassKillGuardPackage/Tests/MassKillGuardEngineTests/InstalledExtensionTests.swift` | 修改 | 别的团队连不上，但仍算「扩展在」 | 测试 | 1 |
| `install.sh` | 修改 | 默认用证书编译，`--ad-hoc`，查描述文件的权限、设备与到期日，换签名时先移除旧扩展 | 安装流程 | 2 |
| `Scripts/check-installation.zsh`、`Scripts/check-app.zsh` | 修改 | 编译时加 `--ad-hoc` | 虚拟机没登记进团队 | 2 |
| `README.md`、使用指南、实现说明 | 修改 | 更正「没有权限」，写清两种签名 | 说法过时 | 3 |

## 架构图

```text
install.sh
  build
~   signed by the team        xcodebuild -allowProvisioningUpdates
+     signCommandLine         same certificate, no entitlements
+   --ad-hoc                  CODE_SIGNING_ALLOWED=NO
  install
+   teamOf(app)
+     team     -> checkCertificate                  (expiration)
+                 checkEntitlements                 (claims == profile)
+                 checkProfile                      (device, expiration)
~     no team  -> SIP off?, codesign --sign -
+   otherExtensionIsInstalled(team)
+     removeExtension         old app --deactivate, password on the screen
    placeApplication          one step, as before
    open the app              asks the system for the new extension
```

```text
MassKillGuardExtension
  ExtensionProgram.run()
+   CodeSignature.requirementForSameTeam
+     team     -> listener.setConnectionCodeSigningRequirement
+     no team  -> every program can connect, as before
    GuardEngine(listener:)
      GuardServiceHost        limits, password: unchanged
```

## 界面原型图

无：app 的界面没有变，只有安装脚本多了几句话。

## 详细设计

```swift
public enum CodeSignature {
    /// `nil` when no team has signed this program.
    public static var requirementForSameTeam: String? { get }
    static func requirement(forTeam teamIdentifier: String) -> String
    static func teamIdentifier(ofProgramAt url: URL) -> String?
}
```

条件写成 `anchor apple generic and certificate leaf[subject.OU] = "<team>"`。前半句不能省：团队标识只是证书里的一个字段，谁都能自己做一张写着它的证书，只有 Apple 签发的才算数。

被拒绝的连接收到的错误不是「没有这个服务」，所以 `InstalledExtension.ask` 仍答 `.isSilent`，算扩展在运行。`mass-kill-guard daemon` 靠它避免同时跑两个守卫。

## 影响

### 用户可见变化

- `install.sh` 装完多两行：由哪个团队签名、哪天之前要重新编译安装。
- 从临时签名换过来时多一次密码框，再允许一次扩展。
- 新增 `--ad-hoc`。以前不带参数的 `./install.sh` 不需要证书，现在需要；没有证书时会提示改用 `--ad-hoc`。

### 可发现性

README 的「Requirements」与「Installation」写明两种签名；没有证书时脚本自己提示。

### 数据与配置兼容

设置、日志、登录项和通知权限都不受影响。

### 平台与最低版本

不变。用证书签的不再要求关 SIP，但只在关着 SIP 的 Mac 上试过。

### 发布

需要 Apple 批给团队的 `com.apple.developer.endpoint-security.client`（开发用途），在扩展的标识符上打开。

## 落地步骤

1. **工程签名与连接条件** —— 改动地图前五行
   - 行为：别的团队签的程序连不上扩展
   - 行为：连不上的一方仍知道扩展在运行
   - 行为：没有团队签名的扩展照旧谁都能连
2. **安装脚本** —— `install.sh` 与两个检查脚本
   - 行为：团队签的成品原样安装，装完说明到哪天为止
   - 行为：这台 Mac 不在描述文件里时，什么都不改就停下
   - 行为：描述文件不允许程序声明的某项权限时，说出是哪一项，什么都不改就停下
   - 行为：已装的扩展属于另一个团队时，先移除它再装
   - 行为：临时签名的安装、更新、拒绝旧版本和以前一样
3. **文档与换装** —— README、指南、实现说明；在 Ultra 上从临时签名换成团队签名

## 实测结果

| 检查 | 在哪 | 结果 |
|---|---|---|
| 单元测试 380 项，其中 3 项新增 | macOS 26.6.2 虚拟机 | 全部通过 |
| `Scripts/check-installation.zsh`：临时签名的安装、更新、拒绝旧版本 | 同上 | 退出码 0；「第一版后台服务能工作」一项按设计跳过 |
| 团队签的成品装到没登记的机器 | 同上 | 退出码 1，说明原因，前后状态完全一样 |
| 故意弄坏的团队签名成品：app 或扩展的描述文件不允许它的权限、扩展没有权限声明、没有描述文件 | 同上 | 四种都是退出码 1，说出是哪个程序、哪一项权限，前后状态完全一样 |
| 从临时签名换成团队签名 | Ultra，macOS 27.2.1，SIP 关着 | 输密码移除旧扩展、允许新扩展后正常工作，没有要求重启 |

换装之后：

- 扩展记下 `only programs of the same team can connect`，app 照常连上。
- 通知权限还在，不用再允许。
- 旧扩展在 `systemextensionsctl list` 里显示 `[terminated waiting to uninstall on reboot]`，已经不在运行。

没做的：开着 SIP 的机器；证书或描述文件到期之后的样子；在真机上让别的程序去连扩展（只有单元测试）。换装之后又让脚本先问终端里的密码、再提示屏幕上的密码框，这一处没有重跑。

## 后续项

- **快到期时在菜单里提醒**：到期后 app 和扩展都起不来，那时已经没有东西能提醒。要不要做由用户定。
- **开着 SIP 的 Mac**：可能还要给扩展「完全磁盘访问」，没有机器可试。
- **发布公证版**：用户已决定要做，等 Apple 批准发布用途的 Endpoint Security 权限。还缺 hardened runtime、Developer ID 签名与公证、在开着 SIP 的 Mac 上的验证，到时另起提案。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-25 | Created as Draft | 装到真机后发现团队其实有开发用的 Endpoint Security 权限，0002 的前提不成立 |
| 2026-12-25 | Accepted，In Progress | 用户批准换成证书签名；没用可选工序，只做了一个小实验确认权限可用 |
| 2026-12-25 | 保留临时签名，用 `--ad-hoc` 明确选择 | 虚拟机没登记进团队，没有证书的机器也要能装；不自动退回，免得装上了才发现不是自己要的那种 |
| 2026-12-25 | 只做开发签名，不做发布 | 用户确认只有开发权限，自己用就够；证书由 Xcode 自动更新，到期前重跑一次安装脚本即可 |
| 2026-12-25 | 到期日取证书与描述文件里更早的 | 证书到期后还能不能启动没有验证，按最坏的算 |
| 2026-12-25 | 安装前再核对描述文件允许的权限 | 用户提醒：证书签名却没有这项权限，一启动就被杀。原来只查有没有描述文件、含不含本机、过没过期，漏了这一样 |
| 2026-12-25 | 发布公证版不在这份里做 | 用户改定要发布，但发布用途的权限还在等 Apple 批准，记为后续项 |
| 2026-12-25 | Implemented | 用户决定落地。使用指南、实现说明、README 已同步；没有需要登记的新术语 |
