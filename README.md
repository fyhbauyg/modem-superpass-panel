# 光猫超管一键面板

Windows 10/11 x64 小工具：电脑网线**直接插到光猫**后，用「进入管理 / 退出管理」完成桥接光猫的直连配置、超管账号密码读取和自动恢复。

适用于 **FiberHome HG6145D / HG6145D1（中国移动）**。其他型号或固件不适用。

## 下载

- 最新发布：<https://github.com/fyhbauyg/modem-superpass-panel/releases/latest>
- 直接下载 `ModemSuperPassPanel.exe`。这是单文件程序，已内嵌 PowerShell 面板脚本和 `modem-superpass.exe`。

## 使用方法

1. 把电脑以太网线直接插到光猫（管理口或 LAN 口）。
2. 双击 `ModemSuperPassPanel.exe`，在 Windows UAC 提示中选「是」。
3. 「网卡」栏会自动列出本机已连接网卡，**只能从下拉列表选择，不能手输入**；默认选中以太网，也可以改选 WLAN 或其他已连接网卡。
4. 点击 **「进入管理」**（光猫 IP 可留空自动探测）：
   - 自动保存进入前的以太网配置：DHCP 或静态 IP、网关、DNS、metric；
   - 通过 IPv6 link-local 邻居发现自动获取光猫 MAC（不需要光猫广播 ARP/DHCP）；
   - 依次探测常见管理 IP（当前 `192.168.10.1` 优先）；
   - 给选中网卡临时配置 `x.x.x.100/24` 并写入静态邻居；
   - 调用 `modem-superpass.exe` 临时开启光猫 Telnet，读取 `admin_name` / `admin_pwd` 后自动关闭 Telnet；
   - 在面板显示超管账号和密码，并打开 Edge/Chrome 独立窗口，登录页自动填充超管账号和密码（不自动提交，点击「登录」即可）。
5. 点击 **「退出管理」**：
   - 删除面板添加的临时 IP 和静态邻居；
   - 原来 DHCP 就恢复 DHCP；原来静态 IP 就恢复原静态 IP（含原网关、DNS、metric）。

## 注意

- 需要管理员权限。
- 自动获取 MAC 依赖光猫的 IPv6 link-local 邻居发现。若光猫完全禁用了 IPv6，且没有历史缓存 MAC，可在面板的「MAC」输入框手动填写光猫背面标签上的 MAC 后每次重试。
- 如果自动探测不到管理 IP，可在面板的「光猫 IP」框手动填写后再点「进入管理」。
- 选错网卡（例如选了未连接光猫的 WLAN）会导致探测失败；请在「网卡」下拉列表中改选实际连接光猫的网卡。面板不限制网卡类型。
- 成功后若浏览器的登录页没有自动打开，可手动访问 `http://<光猫 IP>/html/login_CM.html`。
- 自动填充优先使用本机安装的 Microsoft Edge 或 Google Chrome（独立配置窗口）；若两者都找不到或填充失败，会退回默认浏览器打开登录页，需要手动粘贴账号密码。
- 使用完建议点击「退出管理」恢复原网络配置；面板会把临时状态记录在本地 `%LOCALAPPDATA%\ModemSuperPassPanel\modem-panel-config.json`，该文件不会提交到仓库。

## 限制

- 本面板只针对 FiberHome HG6145D / HG6145D1（中国移动）的 `telnetenable.cgi` + factory CLI 流程；其他光猫型号不保证。
- 读取超管密码依赖光猫的 `telnetenable.cgi` 和 factory CLI 正常响应；若光猫管理服务本身不响应，面板无法修复，需要先重启/排查光猫。
- 单文件程序主要面向 Windows 10/11 x64；内嵌的 helper 为 `windows/amd64` 构建。
- 自动填充浏览器功能需要本机安装 Microsoft Edge 或 Google Chrome；只有其他浏览器时会退回手动填充。
- 未对所有固件版本逐一验证；请在你自己的设备上谨慎使用。

## 从源码构建

要求：

- Windows 10/11 x64；
- Windows PowerShell 5.1（系统自带）与 .NET Framework 4.x 的 `csc.exe`；
- Go 1.21+。

在仓库根目录运行：

```powershell
.\build.ps1
```

产物为 `dist\ModemSuperPassPanel.exe`。若 `go` 不在 PATH，可显式指定：

```powershell
.\build.ps1 -GoExe 'C:\Program Files\Go\bin\go.exe'
```

构建脚本会：

1. 在 `helper/` 中编译 `windows/amd64` 的 `modem-superpass.exe`（Go helper，MIT）；
2. 编译 `BrowserAutofill.cs` 为 `modem-autofill.exe`（Edge/Chrome DevTools 自动填充）；
3. 用 `csc.exe` 将 `ModemSuperPassPanel.ps1`、`modem-superpass.exe` 和 `modem-autofill.exe` 作为内嵌资源编译进 `Launcher.cs`；
4. 输出单个 `ModemSuperPassPanel.exe`。

`Launcher.cs` 运行时将脚本和 helper 解压到 `%LOCALAPPDATA%\ModemSuperPassPanel\`，再启动 Windows PowerShell 5.1 运行图形面板。

## 目录说明

- `ModemSuperPassPanel.ps1`：图形面板和「进入管理 / 退出管理」逻辑；
- `Launcher.cs`、`app.manifest`：单文件启动器和管理员权限清单；
- `BrowserAutofill.cs`：启动 Edge/Chrome 并通过 DevTools 协议在光猫登录页自动填充账号密码；
- `helper/main.go`、`helper/go.mod`：读取 HG6145D 超管账号密码的 Go helper；
- `build.ps1`：构建脚本；
- `LICENSE`：MIT License。

## 相关项目

插件版入口（ZTEPlus 插件）已归档，不再维护：<https://github.com/fyhbauyg/zteplus-plugin-modem-portal>。插件方式的局限与替代方案见该仓库的 `LIMITATIONS.md`。对于桥接 HG6145D，推荐直接使用本面板。
