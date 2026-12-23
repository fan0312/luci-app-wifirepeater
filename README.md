# luci-app-wifirepeater

OpenWrt / LuCI 的 **WiFi 中继（NAT 路由模式）** 插件：选择一张无线网卡作为**上游 STA**，配置多个上游节点；当前节点离线时按优先级自动切换。
- 包名：`wifirepeater`（后台）、`luci-app-wifirepeater`（LuCI 页面）
- LuCI 菜单位置：**网络 → WiFi 中继**
- 版本：1.10.4
- 目标：OpenWrt 23.05+ / 24.10 Snapshot，使用 `netifd`、`wifi-scripts`（mac80211）和 `wpad/wpa_supplicant`
- 授权：MIT

> 本项目是一个独立实现，不依赖也不复用其它中继插件的代码。

## 功能

- 可在多张无线网卡中选择中继网卡（`wifi-device`，例如两个 USB 网卡对应的 `radio2`、`radio3`）
- 插件只会在所选 radio 上创建并维护自己的一个 STA 接口 `wireless.wifirepeater_sta`
- 多个上游节点，按 `priority` 升序尝试（数字越小越优先）
- 节点探活支持：
  - `gateway`：STA 已关联，且能 ping 通该 STA 的默认网关（默认，推荐）
  - `link`：只检查 STA 无线关联（适合网关禁 ping 的环境）
  - `target`：STA 已关联，且能 ping 通自定义目标地址
- 连续探活失败达到阈值后自动切换到下一个可用节点
- 节点失败冷却（`cooldown`），避免在多个坏节点之间快速抖动
- 全部节点失败后等待 `retry_wait` 再从头重试
- 上游节点支持 WPA2/WPA3 个人版、开放网络、OWE、隐藏 SSID、可选 BSSID 锁定
- 同一张双频网卡可在节点间混用 2.4G 与 5G：插件通过该 radio 的 `scan_list` 让 STA 扫描/连接所有支持的频率，扫描按钮会跨频段收集结果
- 节点编辑窗口中“名称”后带“扫描”按钮：调用所选网卡扫描附近 WiFi，点击扫描结果可直接填入 SSID、加密方式和 BSSID
- 上游节点列表固定显示“启用、优先级、名称、上游 SSID、切换、操作”，加密方式/密码/BSSID/隐藏 SSID 只在节点编辑窗口中设置；窗口较窄时保持列布局并允许表格横向滚动
- 节点行带“切换”按钮，可手动指定当前上游节点（当前节点显示“当前”并禁用）；后台调用 `wifirepeater switch <节点>`，立即重配 STA 并触发切换
- 可在页面下拉选择系统自带的 LED（读取 `/sys/class/leds`）作为连接指示灯：上游连接正常时点亮，断开/切换中/停用时熄灭
- LuCI 状态区采用类似 OpenWrt 系统信息的简洁行式信息表：当前状态、当前上游（WiFi 名称后附信号强度）、中继网卡、连续失败、上次探活、上次切换；不使用卡片；上次探活显示“时:分:秒”，上次切换显示“月日 时:分:秒”
- 后台状态 JSON、命令行手动切换/重试/清理

## 工作原理

插件有一个前台不退出（由 procd 拉起）的 shell 守护进程 `/usr/sbin/wifirepeaterd`。

1. 读取 `/etc/config/wifirepeater`。
2. 只写入插件自己拥有的 UCI 对象：
   - 无线接口：`wireless.wifirepeater_sta`，`device=<所选 radio>`，`mode=sta`，`network=wifirepeater_wan`
   - 逻辑网络：`network.wifirepeater_wan`，`proto=dhcp`（STA 的 WAN 客户端）
   - 防火墙：把 `wifirepeater_wan` 加入现有 `wan` 防火墙区域的 `network` 列表；如果不存在 `wan` 区域，会创建一个仅做 NAT 的 `wifirepeater` 区域并添加 `lan -> wifirepeater` 转发
3. 执行 `wifi reload`，等待 `settle_delay`。
4. 每隔 `check_interval` 秒检查当前节点：
   - 找不到 STA 接口、未关联或探活失败 → 连续失败计数 +1
   - 达到 `failure_threshold` → 记录该节点失败时间，进入冷却
   - 从优先级列表里选下一个不在冷却期、启用且参数有效的节点
   - 把新节点的 `ssid` / `encryption` / `key` / `bssid` / `scan_ssid` 写入 `wireless.wifirepeater_sta`，再执行 `wifi reload`
5. 如果所有节点都在冷却或只有当前节点失败：状态变为 `waiting`，等待 `retry_wait` 秒后清空冷却，从最高优先级重新开始。
6. 插件被禁用时，只删除自己生成的 `wireless.wifirepeater_sta`（同时清理 1.0.0 版本遗留的 `wireless.wifirepeater_ap`）。

插件**不会**改用户已有的普通 AP/STA 无线接口，不会改所选 radio 的 `channel`，也不会改现有 `lan` 网络；AP 的 SSID、加密、信道等请继续在 OpenWrt 的“网络 → 无线”里设置。它只管理 `wireless.wifirepeater_sta`、`network.wifirepeater_wan` 和防火墙挂接。

## 依赖

安装到设备时需要：

- OpenWrt 23.05+，LuCI JS（`luci-base`）
- `wpad` 或 `wpad-basic-*`（至少提供 `wpa_supplicant` + `hostapd`）——大多数带 WiFi 的 OpenWrt 镜像已经包含，所以本包不强制指定某一种 wpad 变体
- `iw`
- `jsonfilter`（解析 `ubus call network.interface.wifirepeater_wan status`）
- LuCI 的 `iwinfo` ubus 接口（用于“扫描”按钮；`luci-mod-network` 通常已经依赖它）
- 已有的 `lan` 防火墙区域（仅在缺少 `wan` 区域、自动创建 NAT 回退区域时用于 `lan -> wifirepeater` 转发）
- 已有的 `wan` 防火墙区域（常规 OpenWrt 默认都有；没有时插件会自动创建专用 NAT 区域）

主包 Makefile 已声明 `+iw +jsonfilter +ubus +uci`；LuCI 包声明 `+luci-base +wifirepeater`。

## 编译

把整个目录复制到 OpenWrt 源码树的 `package/` 下：

```sh
cp -r luci-app-wifirepeater /path/to/openwrt/package/
cd /path/to/openwrt
make menuconfig
```

在 menuconfig 中启用：

- **Network → Wireless → wifirepeater**
- **LuCI → Applications → luci-app-wifirepeater**（或 LuCI → Modules）

然后：

```sh
make package/wifirepeater/compile V=s
make package/luci-app-wifirepeater/compile V=s
```

也可以只编 LuCI 包（依赖会自动带上主包）：

```sh
make package/luci-app-wifirepeater/compile V=s
```

把生成的 ipk/apk 安装到设备（或把两个包编进固件）即可。主包 `postinst` 会执行 `/etc/init.d/wifirepeater enable` 并启动守护进程；默认配置 `enabled=0`，不会立即改动无线。

### GitHub Releases 自动构建

`.github/workflows/release.yml` 会在推送 `v*` 标签或手动运行 workflow 时构建并发布：

- OpenWrt 24.10 SDK → `.ipk`（opkg）
- OpenWrt 25.12 SDK → `.apk`（apk）
- 每个目标生成 `wifirepeater` 和 `luci-app-wifirepeater` 两个包
- 两个包都是纯脚本包，声明 `PKGARCH:=all`（.ipk 的 `Architecture: all` / .apk 的 `noarch`），可跨 CPU 架构安装
- Release 资产按目标前缀命名（如 `openwrt-24.10-ipk-...`、`openwrt-25.12-apk-...`），并附带 `SHA256SUMS`

手动运行：Actions → **Build and release OpenWrt packages** → **Run workflow**，填写 `release_tag`（如 `v1.10.4`）即可创建/更新对应 Release；留空则只构建 artifact。发布新版本时推送 `v*` 标签也会自动执行。

## 使用

1. 登录 LuCI：**网络 → WiFi 中继**。
2. 在“中继网卡（上行 WiFi 设备）”选择要作为上联的那张无线网卡。列表会显示每个 `radio` 的 band 和硬件路径（USB 网卡通常显示为 `radioN`），插入两张 USB 网卡时会分别列出，例如 `radio2`、`radio3`。
3. 在“上游节点”添加节点，填写：
   - `SSID`、`加密方式`、`密码`
   - `优先级`（越小越优先，默认 100）
   - `名称`（仅用于显示）
   - `BSSID`（可选，留空按 SSID 连接）
   - `隐藏 SSID`（可选）
4. 如果不知道上游 SSID，打开节点编辑窗口后点“名称”后面的 **扫描**：会使用上面选中的中继网卡扫描附近 WiFi，按信号强度列出 SSID、加密方式、信道和 BSSID；点击 **选择** 后参数会填回当前节点编辑窗口，继续填写密码后保存即可。扫描优先使用该 radio 的现有接口；如果该 radio 目前没有任何接口（例如刚插入 USB 网卡），会自动使用对应的 phy 扫描，无需先在“网络 → 无线”中手工添加接口。
5. 点 **保存并应用**。

插件启用并保存有效节点后，会自动创建自己的 `wireless.wifirepeater_sta` STA 接口（`device=所选 radio`）。无需手工添加这个 STA；它在 OpenWrt 无线页中会显示为一个客户端接口。

AP 与信道请在 OpenWrt 标准的 **网络 → 无线** 页面配置。插件不会接管或覆盖那里的 AP。如果同一张 radio 既做上联 STA 又由 OpenWrt 发出 AP，请确认 AP 的信道设置能配合上游（常见做法是把 radio 的 `channel` 设为 `auto`，或在上游固定信道与 AP 固定信道一致）。

当当前节点离线（达到失败的连续次数）会自动切到下一个节点。后续如果当前节点稳定，会一直保持该节点；插件默认**不会自动切回更高优先级节点**（避免反复来回切换）。要立即重新选最高优先级，可在 SSH 执行：

```sh
/usr/sbin/wifirepeater retry
```

### 命令行

```sh
/usr/sbin/wifirepeater status          # 守护进程与节点状态 JSON
/usr/sbin/wifirepeater scan <radio>     # 用指定 wifi-device 扫描附近 WiFi，输出 JSON
/usr/sbin/wifirepeater switch <section> # 手动切换到某个 node section
/usr/sbin/wifirepeater retry           # 清除冷却，从最高优先级重试
/usr/sbin/wifirepeater restart         # 重新写入并应用当前节点
/usr/sbin/wifirepeater cleanup         # 关闭插件并删除生成的无线/网络/防火墙配置
```

`switch` 的 `<section>` 是 UCI 中 `node` 段的 section 名称，例如 `/etc/config/wifirepeater` 中 `config node 'office'` 的 `office`。

日志：

```sh
logread -e wifirepeater
```

## 配置项

`/etc/config/wifirepeater` 的 `wifirepeater 'main'` 段：

| 选项 | 默认 | 说明 |
| --- | --- | --- |
| `enabled` | `0` | 是否启用中继与自动切换 |
| `radio` | 空 | 中继网卡的 `wifi-device` UCI 名称，如 `radio0`/`radio1`/`radio2`（对应“网络 → 无线”中的那张 radio） |
| `check_interval` | `10` | 探活间隔（秒，3–300） |
| `failure_threshold` | `3` | 连续失败多少次后切换（1–20） |
| `probe_mode` | `gateway` | `gateway` / `link` / `target` |
| `probe_target` | 空 | `probe_mode=target` 时的 ping 目标（IPv4 或主机名） |
| `probe_timeout` | `2` | ping 超时秒数（1–10） |
| `cooldown` | `120` | 失败节点冷却秒数（0–86400） |
| `retry_wait` | `30` | 全部节点不可用后的重试等待秒数（1–3600） |
| `settle_delay` | `6` | 切换节点后等待关联/DHCP 的秒数（0–120） |

每个 `config node '<section>'`：

| 选项 | 默认 | 说明 |
| --- | --- | --- |
| `enabled` | `1` | 是否启用该节点 |
| `priority` | `100` | 越小越优先 |
| `name` | section 名 | 显示名称 |
| `ssid` | 必填 | 上游 SSID |
| `encryption` | `psk2` | `none`/`owe`/`psk`/`psk2`/`psk-mixed`/`sae`/`sae-mixed` |
| `key` | 空 | 上游密码（psk/sae 类型 8–64 位；none/owe 可留空） |
| `bssid` | 空 | 可选，锁定指定 AP BSSID（`AA:BB:CC:DD:EE:FF`） |
| `hidden` | `0` | 上游隐藏 SSID 时设为 `1` |

数值选项在运行时还会做边界钳制；节点 SSID、密码长度、加密方式后端也会校验。无效或禁用的节点不会被选择。

## 运行状态与文件

- `/etc/config/wifirepeater`：插件主配置（conffile）
- `/etc/wifirepeater.orig_scan_list`：启用双频/多频混用时保存的 wifi-device 原 `scan_list`，停用或 `cleanup` 时恢复并删除
- `/var/run/wifirepeater/state`：当前状态、节点、失败计数、最近探活/切换时间
- `/var/run/wifirepeater/failtimes`：各节点最近一次失败的时间（用于冷却）
- `/var/run/wifirepeater/control`：LuCI/CLI 给守护进程的短命令队列
- `/var/run/wifirepeater/wifirepeaterd.pid`：守护进程 PID

状态值：`disabled`、`connecting`、`connected`、`degraded`、`waiting`、`no_nodes`、`error`、`stopped`。

## 重要说明与限制

- **NAT 路由中继**：你仍可在 OpenWrt 的“网络 → 无线”中创建 AP 并桥接到 `lan`；上游是插件维护的独立 DHCP 客户端接口 `wifirepeater_wan` 并做 NAT。它不是透明二层桥接，上游 LAN 看不到下游客户端的原 MAC/原 IP；如果需要同网段透明桥接（依赖 `relayd`/4-address WDS），这版没有实现。
- **仅 IPv4 上游**：`wifirepeater_wan` 是 DHCPv4；`gateway` 探活依赖 IPv4 默认路由。IPv6-only 上游应使用 `link` 或 `target`，或者等后续版本扩展 IPv6。
- **AP/信道不归插件管**：插件不会创建、删除或修改 AP，也不会修改所选 radio 的 `channel`。同 radio 同时有 AP 和插件 STA 时，请自行在 OpenWrt 无线设置中处理信道；1.1.0 不再自动把信道改成 `auto`。
- **2.4G/5G 混用**：启用时会把所选 radio 的 `scan_list` 设置为该 phy 支持的全部非禁用频率，让 STA 的 wpa_supplicant 能在 2.4G 和 5G 节点间切换；不会修改 radio 的 `band`、`channel` 或 AP。原 `scan_list` 会保存并在停用/`cleanup` 时恢复。扫描按钮在 radio 已连接时仍会先用 `iw` 跨频段扫描，再取 `iwinfo` 的合并结果。
- **连接指示灯**：选择 LED 后，插件启用期间会接管该 LED（`trigger=none`）；只在状态为 `connected` 时点亮，其他状态熄灭。停用、`cleanup` 或更换 LED 时会恢复原来的触发器和亮度，并重新应用 OpenWrt 的 LED 配置。请避免选择已被系统用作关键告警的 LED。
- **1.0.0 升级**：1.1.0 不再创建 `wireless.wifirepeater_ap`；首次应用或禁用时会自动删除这个旧版遗留接口，其它 AP 不受影响。
- **不自动回切**：只做“离线才切换”。最高优先级节点恢复后不会自动离开当前稳定节点（避免抖动）；可以手动 `wifirepeater retry`。
- **验证范围**：shell 逻辑已用 BusyBox ash + UCI/iw 模拟程序做自动化测试，LuCI JS 通过 Node 语法检查；已在 ZWRT 25.12 实机上直接安装、验证守护进程与 LuCI ACL，并通过 rpcd 实际调用 `iwinfo` 扫描了 `radio0` 和 `radio2`。尚未在完整 OpenWrt SDK 中编译打包，也尚未做真实的多 AP 切换实测。
- 如果同时使用 `travelmate`、`watchcat` 之类的无线管理/重拨工具，请避免它们同时控制同一个 radio，以免互相重配。
- `/etc/config/wifirepeater` 中的密码和 `/etc/config/wireless` 一样是明文存储；请限制文件读取权限（安装脚本/包默认路径位于 `/etc`，建议 `chmod 600 /etc/config/wifirepeater`）。

## 测试

自动化测试需要 POSIX shell（Linux 上直接 `sh`；Windows 上可以使用 BusyBox-w32），不需要真实 OpenWrt：

```sh
sh tests/test_core.sh          # 配置解析、节点排序、冷却、候选选择、校验、运行时 key、状态 JSON
sh tests/test_apply.sh         # 验证 STA/网络/防火墙配置、AP 不被改动、网卡选择和清理
sh tests/test_scan.sh          # 验证扫描接口的 ifname 解析、结果透传和错误返回
node tests/check_status.js     # 解析并断言 status JSON（需先运行 test_core.sh）
node --check files/www/luci-static/resources/view/wifirepeater/overview_v172.js
```

`tests/test_core.sh` 会输出状态 JSON 和断言结果；失败数以 `# pass=.. fail=..` 行/退出码为准。

## 目录结构

```text
Makefile
files/
  etc/config/wifirepeater
  etc/init.d/wifirepeater
  usr/sbin/wifirepeaterd
  usr/sbin/wifirepeater
  usr/share/wifirepeater/common.sh
  usr/share/luci/menu.d/luci-app-wifirepeater.json
  usr/share/rpcd/acl.d/luci-app-wifirepeater.json
  www/luci-static/resources/view/wifirepeater/overview_v172.js
tests/
  test_core.sh
  test_apply.sh
  test_scan.sh
  check_status.js
```

## 许可

MIT，见 [LICENSE](LICENSE)。
