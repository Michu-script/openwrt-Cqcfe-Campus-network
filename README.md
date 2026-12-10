# openwrt-Cqcfe-Campus-network

> 🌐 面向 OpenWrt 的校园网自动登录 LuCI 插件
> 🏫 仅适配重庆财经职业学院（CQCFE）校园网门户
> 🛡️ 全程稳网不摸鱼₍ᐢ.ˬ.ᐢ₎♡~守护你的快乐冲浪
> 📦 提供源码与可直接安装的 `ipk` 发行包
> 🧭 支持 Web 管理页面、掉线自动重登、工作日静默、节假日识别

> ✅ 仅适用于重庆财经职业学院 `dr.com / eportal` 认证环境，不再提供其他学校/校区适配项

## ✨ 项目作用

本项目把校园网门户的网页登录逻辑（`GET + JSONP`）移植为 OpenWrt 上的常驻守护进程 + LuCI 管理插件，让路由器在校园网掉线时能自动重新认证，无需人工打开浏览器登录。

它解决的问题是：

- 🔌 **掉线自动重登**：路由器长时间运行时会因会话过期、Portal 踢下线等原因掉网，本插件能自动检测并重新登录
- 🌙 **断网时段不再空转**：校园网在凌晨维护时段无法上网，避免插件在此期间反复无效认证
- 🏖️ **节假日智能判断**：仅在**工作日**执行静默策略，节假日 / 休息日不静默，全天保持检测
- ⚡ **低资源占用**：面向 128MB 内存 / 小容量存储的路由器做了缓存与原子写入优化

适配范围：

- 重庆财经职业学院 `dr.com / eportal` 门户
- 认证网关、接口路径、`program_index` / `page_index`、加密方式等均已固定内置，不对外开放配置

## 🧠 工作原理

插件不是“盲目定时登录”，而是「先检测外网 → 再判断门户登录态 → 最后才在确实掉线时发起登录」：

1. 每 `5` 秒执行一次 `ping cn.bing.com`
2. 若 `ping` 成功，则认为外网正常，不做任何登录动作
3. 若 `ping` 失败，调用 `/eportal/portal/online_list` 查询门户在线状态（门户请求强制使用 IPv4）
4. 门户可达性分三态：**在线** / **可达但未登录** / **不可达**
5. 若门户可达但未登录，调用 `/eportal/portal/login` 发起登录，并用在线状态接口复核，确认成功才记录
6. 若门户**不可达**，先归类失败原因（网关不可达 / 路由不可达 / DNS 解析失败 / 上游问题），连续不可达达到阈值（默认 `6` 次）后触发一次链路自愈
7. 自愈按级别递进：`ubus renew` → `ifup` → `ifdown + ifup` → `wifi reload`；两次自愈之间有冷却时间，自愈成功后自动复位
8. 判定为**工作日**的静默时段（默认 `00:00-05:00`）内直接跳过全部检测；节假日、休息日不静默
9. 连续失败按退避间隔重试（1→5s、2→15s、3→30s、4→60s、5→120s、≥6 封顶 `backoff_max`），达到失败上限后进入冷却

> 🩹 **链路自愈**用于解决「上行链路掉线导致必须重启路由器才能恢复」的故障：当门户持续不可达时，插件会主动按级别重连上行网络，无需人工重启。

### 认证体系特征

- 登录接口为 `GET + JSONP`
- 登录入口通常是 `/eportal/portal/login`
- 在线状态查询接口通常是 `/eportal/portal/online_list`
- 认证网关：`http://login.cqcfe.com:801`（固定内置）
- 登录关键参数：`user_account`、`user_password`、`wlan_user_ip`、`wlan_user_ipv6`、`wlan_user_mac`、`program_index`、`page_index`、`login_method`、`terminal_type`、`lang`、`jsVersion`

### 自动识别终端身份

为适配旁路、中继、无线 STA 等场景，插件会自动识别用于认证的终端接口：

- 优先读取路由器 `wan` 侧实际接口，同时兼顾 `phy1-sta0`、`phy1-ap0`
- 终端 IPv4 只取 `10.*` 网段地址，拿不到则留空
- MAC 地址取已识别接口的 MAC，拿不到则留空

## 📂 仓库结构

```text
openwrt-Cqcfe-Campus-network/
├─ README.md
├─ LICENSE
├─ .gitattributes
├─ .gitignore
└─ package/
   └─ luci-app-campus-portal/
      ├─ Makefile
      ├─ README.md
      └─ root/
```

> 📦 已编译的 `ipk` 发行包不再放入仓库，统一通过 [GitHub Releases](https://github.com/huamili96-wq/openwrt-Cqcfe-Campus-network/releases) 分发。

## 🚀 使用方法

### 方式一：直接安装发行版（推荐）

从 [GitHub Releases](https://github.com/huamili96-wq/openwrt-Cqcfe-Campus-network/releases) 下载 `luci-app-campus-portal_1.0.0-2_all.ipk`，上传到路由器，然后执行：

```sh
opkg install luci-app-campus-portal_1.0.0-2_all.ipk
/etc/init.d/campus_portal enable
/etc/init.d/campus_portal start
```

安装前可先校验哈希：

```sh
sha256sum luci-app-campus-portal_1.0.0-2_all.ipk
```

LuCI 菜单位置：

```text
服务 -> 校园网自动登录
```

### 方式二：放入 OpenWrt SDK / 源码树重新编译

把 [package/luci-app-campus-portal](./package/luci-app-campus-portal) 放入 OpenWrt 源码树的 `package/` 目录后执行：

```sh
./scripts/feeds update -a
./scripts/feeds install -a
make package/luci-app-campus-portal/compile V=s
```

## ⚙️ 配置项

| 配置项 | 默认值 | 说明 |
| --- | --- | --- |
| `enabled` | `1` | 是否执行检测与自动登录 |
| `account` | 空 | 校园网账号（学号） |
| `password` | 空 | 校园网密码 |

除以上三项外，其余参数均为重庆财经职业学院现网固定值，已写入守护脚本，不再提供配置入口。

静默时段（工作日 `00:00-05:00`）固定生效，是否工作日优先使用在线节假日接口判断，接口不可用时回退到周六/周日判断。时段归属以「时段所属日期」为准（例如周二凌晨 `00:00-05:00` 属于周二；周五晚 12 点后属于周六，休息日不静默）。

## 🖥️ LuCI 页面功能

- 📶 当前登录状态
- 🧪 最后一次联网检查
- 🕒 最后动作与说明
- 🩺 门户可达性与最近失败原因
- 🔁 链路自愈状态（连续不可达次数 / 已自愈次数 / 下次自愈级别 / 自愈接口）
- 🧭 自动识别接口与终端 IPv4 / MAC
- 📝 最近 5 次成功登录记录
- 📄 最近日志
- ⚙️ 仅提供「启用守护进程 / 账号 / 密码」三个设置项

## 🩹 更新记录

### v1.3.0

- 项目定位调整为**仅适配重庆财经职业学院**，不再提供其他学校/校区适配能力
- 移除网关地址、接口路径、`program_index` / `page_index`、账号前缀、参数加密、终端 IP/MAC、登录方式、语言、`jsVersion` 等门户适配配置，全部改为内置固定值
- 移除静默时段、节假日、重试退避、链路自愈等运行调优配置，保留默认行为
- LuCI 页面仅保留「启用守护进程」「账号」「密码」三个设置项，状态展示与日志保持不变

### v1.2.1

- 修复门户升级后「解密请求参数方法出现异常」导致认证全部失败的问题：按新版 eportal 规则对 `online_list` / `login` 的全部参数做异或加密（密钥由终端 IPv4 推导），并附加 `encrypt=1`
- 修正 MAC 探测：`tr -d ':-'` 在 BusyBox 下会被误判为字符区间，导致 MAC 带冒号且未大写；改为逐项删除并统一为 12 位大写十六进制
- 调整身份识别与 MAC 规范化顺序，确保自动探测到的 MAC 也会被规范化
- 新增配置项 `data_encrypt`（默认开启），兼容仍使用明文参数的老式门户

### v1.0.0-2

- 新增**链路自愈**：门户持续不可达时按级别自动重连上行网络（`renew` → `ifup` → `ifdown+ifup` → `wifi reload`），修复「掉线后必须重启路由器才能恢复」的问题
- 门户可达性判定升级为三态，并新增失败原因归类（网关 / 路由 / DNS / 上游）
- 门户与登录请求强制使用 IPv4，避免 IPv6 解析异常导致的假离线
- LuCI 状态页新增门户可达性、最近失败原因、链路自愈状态展示；新增 5 个自愈相关配置项

## 🙏 致谢与开源项目

本项目为独立开发的全新项目，在实现过程中参考了以下同类开源项目，在此一并致谢：

1. **LoginCqcfe** —— 重庆财经校园网登录客户端（`Vue 3 + Tauri`）
   - 仓库：https://github.com/yichen9247/LoginCqcfe
   - 登录接口参数与认证流程的思路参考自该项目

2. **openwrt-sjzpt-Campus-network-tools** —— OpenWrt 校园网自动认证工具（LuCI 插件框架）
   - 仓库：https://github.com/xnxiang666/openwrt-sjzpt-Campus-network-tools
   - OpenWrt 打包方式与 LuCI 页面的实现思路参考自该项目

## 📮 反馈

如有问题或建议，欢迎在 [GitHub Issues](https://github.com/huamili96-wq/openwrt-Cqcfe-Campus-network/issues) 反馈。

## 📜 许可

本项目按 `MIT` 许可整理发布，详见 [LICENSE](./LICENSE)。
