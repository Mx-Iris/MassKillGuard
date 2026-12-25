# Documentations

MassKillGuard 的项目文档索引。

| 文档 | 说明 |
|------|------|
| [Evolutions/README.md](Evolutions/README.md) | 演进提案及其状态 |
| [Evolutions/0001-mass-kill-guard-initial-design.md](Evolutions/0001-mass-kill-guard-initial-design.md) | 初始设计：两层拦截、按不同程序数判断、拒绝并通知、临时放行 |
| [Evolutions/0002-app-and-system-extension.md](Evolutions/0002-app-and-system-extension.md) | 图形界面与系统扩展：菜单栏 app、扩展来拦、密码放行、限时暂停、安装与卸载 |
| [Evolutions/0003-protected-apps.md](Evolutions/0003-protected-apps.md) | 保护指定的 App：名单与两种范围，直接 `kill` 也拦，用户本人退出不受影响 |
| [Evolutions/draft-developer-signing.md](Evolutions/draft-developer-signing.md) | 用开发证书签名：默认用团队证书、`--ad-hoc`、换签名的流程、到期日 |
| [Guides/UsingMassKillGuard.md](Guides/UsingMassKillGuard.md) | 使用指南：图标与窗口、放行与暂停、每项设置、通知、界面坏了怎么办、卸载、拦不住什么 |
| [Internal/SettledReviewFindings.md](Internal/SettledReviewFindings.md) | 已裁决的审查发现：决定不改的，附理由 |
| [Internal/MassKillGuardImplementation.md](Internal/MassKillGuardImplementation.md) | 实现说明：拦截的关键决定、谁核验密码、app 与扩展的约定、安装与卸载的顺序、两种检查、两种签名 |
