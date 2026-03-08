# cpa-usage-persist

`cpa-usage-persist` 是一组面向 `CLIProxyAPI` 的 PowerShell 辅助脚本，用来在**不修改 `cli-proxy-api.exe` 本体**的前提下，补充使用统计持久化、进程守护、启动恢复和自动更新保护能力。

## 功能特性

- 定时导出并持久化使用统计
- 在启动阶段尝试恢复本地统计数据
- 守护 `cli-proxy-api.exe` 进程
- 可选守护 `CC Switch`
- 执行自动更新检查与切换保护
- 在需要时通过日志恢复部分统计数据

## 目录结构

- `run-cpa-usage-persist.cmd`：Windows 下的启动入口
- `scripts\cpa-usage-persist.ps1`：主脚本
- `scripts\cpa-usage-persist.lib.ps1`：公共函数与核心逻辑
- `scripts\cpa-usage-persist.Tests.ps1`：PowerShell 测试脚本
- `scripts\cpa-usage-recover-from-logs.ps1`：基于日志恢复统计的辅助脚本

## 仓库不包含的内容

这个仓库当前只放脚本，不放和具体机器强绑定的内容，例如：

- `cli-proxy-api.exe`
- `config.yaml`
- `.secrets\`
- `使用统计\`
- `logs\`
- `.update-cache\`

这些文件通常和用户目录、密钥、上游配置、本地网络环境有关，不适合直接公开。

## 使用前提

在实际运行前，你需要自己准备：

1. `CLIProxyAPI` 的可执行文件 `cli-proxy-api.exe`
2. 你自己的 `config.yaml`
3. PowerShell 7（`pwsh.exe`）

如果你要使用默认的 `-EnableCcsGuard`，还需要本机安装 `CC Switch`，或者让 `cc-switch.exe` / `cc` 能被 `PATH` 找到。

## 快速开始

把这些脚本放到你的 `CLIProxyAPI` 工作目录后，建议先执行一次无副作用检查：

```powershell
.\run-cpa-usage-persist.cmd -Once -CheckAutoUpdateNow -AutoUpdateDryRun
```

确认正常后，再执行正常启动：

```powershell
.\run-cpa-usage-persist.cmd
```

## 适用场景

- 想给 `CLIProxyAPI` 增加使用统计持久化的人
- 想减少服务退出后手工重启成本的人
- 想把这套旁路脚本单独整理、单独维护的人

## 注意事项

- 这个仓库默认不提供可直接运行的完整环境，只提供脚本本身。
- 不同电脑、不同用户、不同网络环境下，`config.yaml` 都应由使用者自行准备。
- 如果管理密钥不是明文，而是哈希形式，首次运行时需要你自己提供明文管理密钥。
