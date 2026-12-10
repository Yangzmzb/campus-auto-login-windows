# 阜理工校园网自动连接

**首次设置后，开机进入 Windows 桌面、电脑从睡眠唤醒，或从热点切回已设置的校园 Wi-Fi 时，程序都会检查连接，需要时自动登录校园网。**

适用于 Windows 10 / 11 和阜理工 Dr.COM 网页认证。已经在线时，程序会自动跳过登录。

## 安装

1. 从 [GitHub Releases](https://github.com/Yangzmzb/campus-auto-login-windows/releases/latest) 下载并解压 `campus-auto-login-windows-reconnect.zip`。
2. 解压整个 ZIP，双击 `Install.cmd`。安装使用系统自带的 Windows PowerShell 5.1，普通用户权限即可。如果安装时提示权限不足，可在开始菜单右键点击 **Windows PowerShell**，选择 **以管理员身份运行**，进入解压目录后执行 `.\Install.cmd`。
3. 输入自己的校园网账号和密码，选择平时网页登录使用的运营商。**校园 Wi-Fi 名称**默认只填 `FYLG-WIFI`。其他共用学校认证门户的网络（例如 `7#SS-WiFi`）可自行添加，每行一个，也可删除。
4. 点 **保存并检查联网** 查看本次结果。下次登录 Windows 时，后台自动重连会启动。

如果 Windows 提示下载的脚本缺少数字签名，可以在确认下载来源后打开 ZIP 的「属性」，勾选「解除锁定」，再解压。受学校或单位策略管理的电脑请遵循其软件安装规定。

## 修改设置和卸载

- **更换账号、密码、运营商或 Wi-Fi**　在 Windows 开始菜单里搜索「设置校园网账号」。使用原账号时，可留空密码沿用已保存的密码。
- **查看连接结果**　在资源管理器地址栏输入 `%LOCALAPPDATA%\CampusLogin-DrCOM\status.txt`，可查看最近一次执行时间和结果。返回码 2 表示学校认证系统认为当前终端 IP 已经在线。
- **暂停自启**　在任务管理器的「启动应用」中禁用「校园网自动登录」，下次登录 Windows 时生效。需要恢复时可在同一位置启用。
- **更新**　解压新版后重新运行 `Install.cmd`。已有账号、密码和 Wi-Fi 列表可继续使用。
- **卸载**　双击解压目录中的 `Uninstall.cmd` 并确认，即可删除程序、启动项、本机账号和配置。

## 适用范围和凭据

程序使用通往认证服务器的网卡及其 Windows 网络配置文件名称识别校园网，也适用于使用这些名称的有线连接。名称要与 Windows 显示的名称一致。只有名称匹配且学校门户配置符合预期时，程序才进入认证流程。当网络似乎需要认证时，它等待四秒再检查一次。

后台每隔约 15 秒检查所连接的网络。接入新的校园网或收到 Windows 唤醒通知时触发一次认证检查。连着同一个网络时，后台不会周期性提交账号。

新增 Wi-Fi 名称适用于共用阜理工认证服务器的网络。其他学校的门户地址、登录协议和运营商参数可能不同，需要单独适配。目前仅支持 Windows。

密码通过 Windows DPAPI 绑定到当前电脑和 Windows 用户，保存在本机 `account.xml` 中。该文件也包含账号、运营商和 Wi-Fi 列表，请自行保管。阜理工当前配置的门户使用 HTTP，提交凭据时沿用学校网页登录协议。请只添加你确认属于学校的网络。

## 测试

在仓库根目录用 Windows PowerShell 运行以下命令。测试使用临时目录、模拟网络响应和虚拟账号。

```powershell
.\tests\verify.ps1
.\tests\verify-networks.ps1
.\tests\verify-install.ps1
.\tests\verify-settings.ps1
.\tests\verify-reconnect.ps1
```
