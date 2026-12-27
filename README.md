<p align="center">
  <img src="res/logo-header.svg" alt="RustDesk Unattended - Privacy-First Remote Desktop" width="320"><br>
  <strong>RustDesk Unattended · 无人值守隐私远控定制版</strong><br>
  <sub>Privacy-First Unattended Self-Hosted RustDesk（自动防偷窥黑屏 · 断开自动锁屏 · 手机黑屏三层盲输入 · 一键 / AI 部署）</sub><br><br>
  <a href="../../releases/latest"><strong>📦 直接下载最新版 (Releases)</strong></a> •
  <a href="#一3-分钟快速上手小白直接看这里"><strong>⚡ 3 分钟上手</strong></a> •
  <a href="#二核心功能怎么用手把手教程"><strong>📱 黑屏盲输与防偷窥教程</strong></a> •
  <a href="#三进阶教程把家里-nas--路由器--校园网安全打通">📖 进阶安全组网</a> •
  <a href="#五底层改动清单与-fork-云编译开发者查阅">🔧 补丁清单 (B1–P8)</a>
</p>

---

## 这是什么？比原版好用在哪？

这是一个基于开源远控软件 [RustDesk](https://github.com/rustdesk/rustdesk) 改造的**「无人值守 & 防偷窥」定制版**。如果你经常要把电脑或安卓手机留在**家里 / 宿舍 / 授权公司工位**，人不在旁边时远程连接操作（如**外出办公、大学异地连家里电脑与 NAS、寄宿制高中生/竞赛生校内远程收家里手机验证码**），它帮你一次性解决 5 个最头疼的问题：

1. **装上就能用，不再烦人拦截**：自建服务器后彻底告别「所在国家不支持手机远控」；去掉 Android 每次开共享的 **12 秒防诈骗倒计时**；Windows 点击「安装」时**自动弹出 UAC 管理员授权**，不再报权限错误（`0xD0000022`）。
2. **真·防偷窥，不怕旁边有人看**：
   - 连上 Windows 电脑解锁桌面后，**自动把现场显示器变全黑，同时锁死现场鼠标键盘**（你远端看得清清楚楚，旁边路过的人什么都看不到、也动不了）；
   - 操控完点断开，或者遇到 Wi-Fi 突然掉线、直接合上笔记本，**电脑和安卓手机都会自动锁屏**。
3. **手机锁屏 / 微信 / 支付宝黑屏也能照常输密码（三层盲输入兜底，ADB 掉了也能用！）**：
   - **第 1 层（最顺手）**：手机开 Shizuku 后，无线远控遇到黑屏**直接敲电脑键盘（含小键盘数字）**就能输进去；
   - **第 2 层（USB 有线保底）**：Windows 首页点 **「USB 手机熄屏」→「黑屏盲输密码 / 锁屏解锁」**，输入掩码密码一键解锁或直接向支付框发按键；
   - **第 3 层（零 ADB / 零 Shizuku 终极兜底）**：ADB 掉线也不怕！远控工具栏一键开启 **「黑屏盲操定位框」**，上传一张锁屏或支付键盘截图 → 拖拽对齐 → 点 **「锁定透传盲操」**，鼠标隔着半透明参考图直接点穿到黑屏按键上！
4. **Windows 原生集成「USB 手机熄屏」控制台**：手机插着电脑 USB 线，点一下即可通过 `scrcpy` **物理关闭手机屏幕和触控**（内置中国大陆高速镜像源一键下载），还能远程一键补授权录屏、一键救活 Shizuku。
5. **零编译门槛，3 种部署任选**：普通人直接下现成安装包；想自建服务器有 1 行一键脚本；用 AI 助手还有现成 Prompt 直接复制。

> [!CAUTION]
> **合规与安全提示**：本软件仅限用于**个人合法设备**及**经单位 IT 明确授权的办公设备**，完整保留原版所有防暴力破解、连接限制与安全校验机制。严禁用于任何未经授权的远程访问。

---

## 一、3 分钟快速上手（小白直接看这里）

**普通使用者不需要 Fork 代码，也不需要自己编译！** 按下面 2 步就能用起来：

### 第 1 步：下载并安装定制版客户端（2 分钟）
打开本仓库的 **[Releases 最新版页面](../../releases/latest)**，下载对应安装包（版本号格式如 `v1.5.5-r4`，底部附中英双语更新说明与 SHA-256 校验码）：

- **Windows 电脑**：下载 `rustdesk-*-x86_64.exe`
  - **被控电脑（留在家/工位）**：双击打开后点左侧 **安装（Install）**（会自动弹出 UAC 提权，点「是」即可装成系统服务，这样电脑锁屏或刚开机时也能远程连入）；
  - **随身控制电脑**：直接双击便携运行，或者安装都可以。
- **Android 手机**：下载 `rustdesk-*-arm64-v8a.apk` 安装
  - 现代 64 位安卓手机通用（Android 7.0+）。

### 第 2 步：填上你自己的服务器地址和 Key（1 分钟）
> **为什么要自建中继服务器？**  
> 原版默认连 RustDesk 官方公共服务器，不仅对部分地区直接限制手机远控，跨网速度也慢。只要你有一台 **Linux 云服务器（VPS）** 或 **威联通 / 群晖 NAS**，3 分钟搭好自己的免费中继，速度拉满且零地区限制。

- **如果你还没搭中继服务器**，先看下面任一方式（选最省事的就行）：
  - **方式 A · 本仓库一键 Docker 脚本（NAS / Linux 推荐，内置国内镜像加速）**：
    ```sh
    curl -fsSL https://raw.githubusercontent.com/HXHXXYXH/rustdesk-unattended/master/custom/deploy-server.sh -o deploy-server.sh
    sh deploy-server.sh
    ```
    跑完后终端会直接打印一串以 `=` 结尾的 **公钥 `Key`**，复制下来。
  - **方式 B · 纯 Linux VPS 官方无 Docker 一键脚本**（参考 [官方自建文档](https://rustdesk.com/docs/zh-cn/self-host/rustdesk-server-oss/install/)）：
    ```sh
    wget https://raw.githubusercontent.com/techahold/rustdeskinstall/master/install.sh
    chmod +x install.sh && ./install.sh
    ```
  - **方式 C · 🤖 懒人福利：直接复制 Prompt 让 AI 编程助手帮你全自动部署**：
    <details>
    <summary>👉 点此展开可复制的 AI Agent 部署 / 二次定制 Prompt（适用于 Antigravity / Cursor / Claude Code / Codex）</summary>

    **场景 1：让 AI 帮你从零搭好整套自建远控 + WireGuard 加密回连**
    ```text
    请先阅读仓库 https://github.com/HXHXXYXH/rustdesk-unattended 的 README.md 与 custom/deploy-server.sh。
    我的环境与需求如下：
    - 服务端设备：【填写：如 QNAP NAS / 群晖 / Ubuntu VPS，架构 x86_64 或 arm64】
    - 是否有公网 IP：【填写：有家宽公网 IP / 无公网 IP / 有云服务器公网 IP】
    - 使用场景：【填写：外出出差 / 远程公司电脑 / 校园网异地 / 寄宿校内收手机验证码】
    - 被控设备：【填写：Windows 电脑 + Android 手机】

    请帮我完成：
    1. 运行 custom/deploy-server.sh 部署强制 -k _ 加密的 hbbs + hbbr 服务端，校验端口连通并把私钥 id_ed25519 权限收紧为 600；
    2. 设计最小暴露面回连方案（优先 WireGuard Split Tunnel 仅开放 1 个高位 UDP 端口，不影响校园网/公司内网）；
    3. 给我写一份通俗易懂的本地实机操作手册（含客户端填写参数、零短信强认证与防偷窥验收清单）。
    注意：严禁把我的任何真实域名、IP、密码、私钥或 Token 写入公开 Git 仓库。
    ```

    **场景 2：让 AI 帮你在自己 Fork 的仓库里新增功能并触发云编译**
    ```text
    请先阅读本仓库的 custom/apply_patches.py、custom/resolve_upstream.py 和 .github/workflows/custom-build.yml。
    我想在自己 Fork 的仓库里做以下定制：【填写你想新增/调整的功能】。
    请帮我：
    1. 以幂等补丁方式更新 custom/apply_patches.py（不直接改子模块 libs/hbb_common，保持每周日自动同步兼容）；
    2. 本地跑两遍 python -W error custom/apply_patches.py 校验幂等性，并做敏感词脱敏审计；
    3. 通过单仓库最小权限 Fine-grained Token 推送并触发 custom-build.yml 云编译，生成双端 Releases 安装包。
    ```
    </details>

- **填入客户端（控制端和被控端两边都要填！）**：
  1. 打开 `Settings（设置） → Network（网络） → ID/Relay Server`；
  2. **ID Server** 填你的服务器 IP 或域名；**Key** 填刚才复制的公钥；其余留空；
  3. 回到首页，底部亮起绿点 **Ready（就绪）** 就配置成功了！

---

## 二、核心功能怎么用？（手把手教程）

### 2.1 防偷窥黑屏 & 断开自动锁屏（开箱即用）

- **被控端是 Windows 电脑**：
  1. 确认已点「安装」装成系统服务，并在被控电脑的 `Settings → Security → Permissions` 中确认 **Enable privacy mode（启用隐私模式）** 是勾选状态；
  2. 以后远控连入并解锁桌面后，**1 秒内现场屏幕会自动变全黑、现场鼠标键盘全部失效**（如果你想临时给旁边的人看屏幕，在远控顶部工具栏手动关一下 Privacy Mode 即可）；
  3. 用完断开（或者遇到突然断网、直接合上笔记本），电脑会**先锁屏再撤掉黑屏**，不会闪一下桌面暴露内容；
  4. 如果不想让被控电脑右下角挂着连接提示窗，可在 `Settings → Security` 勾选已解锁的 **Hide connection management window（隐藏连接管理窗口）**。
- **被控端是 Android 手机**：
  1. 在手机 RustDesk 的 **共享屏幕（Share screen）** 页开启「无障碍控制（Input）」与「录屏（Screen Capture）」；
  2. **无 Shizuku 时**：连上后自动把手机屏幕背光压到 `0.4%` 极暗防偷窥（你远端画面依然 100% 明亮），断开自动锁屏熄屏；
  3. **有 Shizuku 时（推荐）**：打开手机 Shizuku 后，在 RustDesk 共享页权限列表最底部找到 **「Shizuku 物理真熄屏」** 点一下「授权」并打开开关——之后每次连上自动彻底关闭物理屏幕供电，断开自动锁屏。

---

### 2.2 遇到手机「锁屏 / 微信 / 支付宝黑屏」，怎么盲输入？

> **为什么输密码或付款时画面会变纯黑？**  
> 这是 Android 系统底层的防截屏安全机制（`FLAG_SECURE`）：所有锁屏密码页、微信/支付宝/银行密码键盘都会被系统强制涂成黑屏，未 Root 手机的普通录屏都看不到画面。  
> **本定制版为你内置了 3 套盲输入方案，按场景自动互补：**

| 优先顺序 | 方案名称 | 需要什么条件？ | 怎么操作？ |
|---|---|---|---|
| **① 最顺手** | **直接敲电脑键盘 / 无线 Shizuku 键入弹窗**（`P7`） | 手机已授权 **Shizuku**（纯无线，不用插线） | 看到黑屏时既可以**直接敲电脑键盘（含小键盘数字）**，也可以点远控顶部工具栏的 **拨号键盘图标（`黑屏 Shizuku 无线键入 / 锁屏解锁`）**（或定位框里的 `Shizuku键入` 按钮）掩码输入密码，走加密通道直达手机 Shizuku 完成支付盲输或一键唤醒上滑解锁！*（注：小米需开「USB 调试（安全设置）」；OPPO/一加需关「禁止权限监控」）* |
| **② 有线保底** | **ADB 盲输密码 / 锁屏解锁**（`P5`） | 手机 USB 插着家里 Windows 电脑 | 在电脑 RustDesk 首页左侧点 **「USB 手机熄屏」** → 点 **「🔐 黑屏盲输密码 / 锁屏解锁」**：<br>• 付款黑屏选 **「支付/黑屏密码框直接盲输」**（不唤醒不上滑、默认不补回车）；<br>• 锁屏黑屏选 **「锁屏一键唤醒解锁」**（自动亮屏→上滑→逐位输码→回车）。<br>密码全程掩码显示、发完立刻清内存，绝不存盘。 |
| **③ 终极兜底** | **上传参考截图 + 定位框盲点**（`P8`） | **什么都不需要！** ADB 掉线、没开 Shizuku、甚至银行自定义防键盘安全键盘都能用！ | 见下方 **3 步图文流程**，只要 RustDesk 还能点击屏幕就 100% 好使！ |

#### 手把手教你用「上传截图 + 透传定位框」（3 步搞定）
1. **点开定位框**：
   - **电脑控制端**：在远控顶部工具栏点 **`[ ]` 定位框图标**（悬停提示 `黑屏盲操定位框 (上传参考截图)`）；
   - **手机控制端**：点底部栏最右侧 **`⋮` 更多菜单** → 点第一项 **`黑屏盲操定位框 (上传截图)`**。
2. **上传截图并对齐（只需调一次，之后可存预设！）**：
   - 点悬浮小条上的 **「上传截图」**，选一张你手机锁屏键盘或支付键盘的参考图（如果是用另一台手机拍的，简单裁到屏幕边缘即可；**不传图也可以直接用内置的 `3×4` 九宫格定位框**）；
   - 传完后会自动进入 **🟧 微调模式**（带防误触保护罩，此时拖拽绝对不会误点到手机！）：
     - 完整全屏截图直接点 **「1:1 全屏」** 就会像素级对齐；
     - 只截了键盘区域的图可以点 **「下半屏键盘」**，再用鼠标拖拽框体和四角手柄微调到严丝合缝，拉动滑块调整合适透明度；
   - 点小条上的 **书签图标（保存预设）**，起个名字如 **`锁屏密码`** 或 **`微信支付`** 存下来。
3. **锁定透传，隔着图直接点！**
   - 点绿色按钮 **「锁定透传盲操」**（此时框体变青色，所有鼠标点击/触屏操作 100% 直接穿透到下层黑屏上）；
   - 需要时把悬浮小条拖到一边或点折叠收成 1 行，照着半透明图上的 `1 2 3 4 5 6` 和「确认」直接点下去即可；下次遇到同样黑屏，点预设列表秒切秒用！

---

### 2.3 Windows 首页「USB 手机熄屏」控制台怎么用？（`P5`）

如果你的备用安卓机平时就用 USB 数据线插在家里 Windows 电脑上供电，**不需要另外折腾命令行**：
1. 打开 Windows 版 RustDesk，点击左侧栏 **「USB 手机熄屏」**；
2. 顶部下拉框自动列出所有已连 USB 的手机（连多台手机时用序列号隔离，互不干扰）；
3. 首次使用点 **「自动下载官方 scrcpy」**：内置 **6 个中国大陆可直连镜像源自动测速切换 + 实时进度条 + 官方 SHA-256 校验**，下载失败自动换源；
4. 常用一键按钮：
   - **「启动真熄屏操控」**：物理关闭手机屏幕和触摸屏，电脑窗口 60fps 丝滑操控，关掉窗口自动锁屏（若检测到手机正连着 RustDesk，会弹窗提醒并支持一键用兼容模式防冲突）；
   - **「一键授权 RustDesk 永久录屏」**：写入 `PROJECT_MEDIA allow`，以后重启不再每次弹「是否允许录屏」；
   - **「一键激活手机 Shizuku」**：手机重启后 Shizuku 掉了？远程连上家里电脑点一下这颗按钮直接复活！

---

## 三、进阶教程：把家里 NAS + 路由器 + 校园网安全打通

> **核心安全思路（一句话懂）**：  
> **千万别把远控端口、Windows 远程桌面（3389）、NAS 管理页直接暴露在公网上！**  
> 只需要在路由器上开 **唯一 1 个 WireGuard 加密 UDP 端口**（没密钥的人扫不到也收不到任何回包，公网隐身），并且配好 **Split Tunnel（分流）**——连上后只有访问你家内网才走加密隧道，**刷网页、看知网、登学校教务系统、打视频会议全部照常本地直出，丝毫不卡顿！**

```mermaid
flowchart TD
    subgraph Remote["你在外地（宿舍 / 图书馆 / 酒店 / 高铁 / 5G 热点）"]
        C1["随身笔记本 / 手机\n开 WireGuard 分流隧道 + RustDesk 定制版"]
        C2["日常上网 / 知网 / 校园内网\n走本地网络直出（不绕路、不卡顿）"]
        C1 -->|"本地直出"| C2
    end

    subgraph TargetNet["家里 / 授权办公内网（有公网 IP + DDNS）"]
        R["主路由器\n仅开放 1 个高位 UDP 端口（无密钥静默丢包）"]
        subgraph NAS["NAS（如威联通 QNAP）"]
            WG["WireGuard Server（免费）\n私钥 + 预共享密钥双认证"]
            RD["RustDesk 中继 (hbbs + hbbr)\n强制 -k _ 密钥校验"]
        end
        PC["被控 Windows 电脑\n自动黑屏锁键鼠 + 断开锁屏 + 断电自启/WoL"]
        AND["被控 Android 备用机\nUSB 连 PC 供电 + 熄屏防偷窥 + 三层黑屏盲输"]
    end

    C1 ==>|"仅访问家里网段走加密隧道"| R
    R ==>|"1 条 UDP 端口转发"| WG
    WG -->|"进入内网 192.168.x.0/24"| RD
    RD -->|"端到端加密远控"| PC
    RD -->|"端到端加密远控"| AND
    PC <-->|"USB 有线供电 + scrcpy/ADB 远程救回"| AND
```

### 典型适用场景速览
- **💼 外出出差 / 酒店咖啡厅办公**：公共 Wi-Fi 全程加密回连，离开座位或合盖自动锁屏；
- **🖥️ 异地远程授权公司工位电脑**：连入自动黑屏并锁死工位键鼠，路过同事看不到也点不动；
- **🎓 大学校园网跨学期异地**：分流路由不耽误教务系统与知网，教学楼封 UDP 时有 3 级降级预案；
- **🏫 寄宿高中 / 竞赛生校内收家中手机验证码**：机房电脑连家中常供电手机秒收短信 OTP，全程熄屏/极暗，用完自动锁屏。

### Step 1：配好 DDNS、免费 SSL 与 WireGuard 分流（以威联通 QNAP 为例）
1. **动态域名 & 免费 HTTPS 证书**：在 **myQNAPcloud → DDNS** 开免费二级域名，在 **SSL Certificate** 选免费的 **Let's Encrypt** 并开启自动续签。
2. **开启免费 WireGuard Server**：打开 **QVPN Service → 左侧「VPN 服务器 → WireGuard」**（⚠️ 忽略带“试用”的 `QuWAN Express`，左侧原版 WireGuard 永久免费！）：
   - 端口建议改为高位随机端口（如 **`51888`**）；
   - 给你的笔记本、手机**分别建独立 Peer**，务必勾选生成 **Preshared Key（预共享密钥）**。
3. **关键一步：把客户端改成 Split Tunnel 分流**（编辑导出的 `.conf` 文件）：
   ```ini
   [Peer]
   PublicKey = <NAS_WireGuard_PublicKey>
   PresharedKey = <该设备专属 PresharedKey>
   Endpoint = <你的域名>.mycloudnas.com:51888
   # 只让家里内网网段和 VPN 网段走隧道，日常上网/知网/校内网全走本地！
   AllowedIPs = 192.168.x.0/24, 198.18.7.0/24
   PersistentKeepalive = 25
   ```
4. **路由器只加 1 条端口转发**：给 NAS 绑固定内网 IP（如 `192.168.x.144`），转发外部 `51888` → NAS `51888`，协议选 **仅 `UDP`**。
5. **如果酒店/教学楼封锁 UDP 怎么办？（3 级应急预案）**：
   - **第 1 级（最快）**：随身手机切 5G 流量开热点给电脑连 WireGuard；
   - **第 2 级（TCP 备选）**：路由器额外转发 RustDesk 的 `21115 (TCP)`、`21116 (TCP+UDP)`、`21117 (TCP)`，客户端 ID Server 改填域名（**此时务必开启下方「强密码 + 白名单 + 离线 2FA」**）；
   - **第 3 级（冷备）**：NAS 装 Tailscale 开启 `--advertise-routes=192.168.x.0/24` 走 TCP 443 穿透，平时关着应急才开。

### Step 2：没备用手机收短信？零短信强认证加固清单
在每台被控电脑/手机上按顺序勾好这 4 项，安全拉满：
1. **固定强密码**：`Settings → Security → Password` 选 **Use permanent password**，用离线密码本 **KeePassXC** 生成 20 位以上随机密码（关闭一次性密码）；
2. **ID 白名单**：`Settings → Security → Use ID whitelisting` 里只填你自己随身设备的 RustDesk ID，陌生设备直接拒之门外；
3. **离线 2FA + 永久信任设备**（公网直连或远程公司电脑必开）：开启 **Enable 2FA** 把密钥存入随身 **KeePassXC**，同时开 **Enable trusted devices** 并将有效期设为 **`0`（永不过期）**，出发前连一次勾选 **Trust this device**；
4. **关闭高风险选项**：保持 `Allow insecure TLS fallback` 关闭，桌面端禁止远端改 Settings。

### Step 3：长期无人值守不失联「双三保险」
- **被控 Windows 电脑（三保险）**：
  1. 主板 BIOS 开启 **`Restore on AC Power Loss = Power On`**（停电来电自动开机）+ 网卡 **Wake-on-LAN（远程唤醒）**；
  2. RustDesk 必须安装为 **Windows Service**，系统电源设为**永不休眠**；
  3. 仅在局域网内开启 Windows 远程桌面（RDP，**绝不映射公网 3389**），连上 WireGuard 后可作为应急第二通道。
- **被控 Android 手机（三保险）**：
  1. 用 USB 数据线常插家里 Windows 电脑供电，并开启手机电池保护（如限充 80%）；
  2. 电池优化设为**不受限制**、允许自启动和后台弹窗、多任务加锁、开无障碍服务，并用首页「USB 手机熄屏」点一次 **「一键授权永久录屏」**；
  3. 万一手机重启掉后台，随时远控家里电脑 → 点 **「USB 手机熄屏」** 一键拉起 `scrcpy` 救回手机、激活 Shizuku！

<details>
<summary>📂 进阶选读：QNAP NAS 单卷多用户「0 额外空间」只读共享架构（Bind Mount + SMB ABE + 硬链接）</summary>

如果家里的 NAS 主卷既有个人私密资料，又想零额外占用共享给家人或客厅电视播放，同时防误删：
- **核心原理**：同卷执行 `mount --bind 源目录 目标目录 && mount -o remount,ro,bind 目标目录`（0 字节额外占用、新增文件秒同步，内核级强制只读防删改）；
- **隐身隔离**：SMB 全局与共享开启 `access based share enum = yes`（ABE），客厅电视账号只看得到影视文件夹，完全看不到个人和 Docker 共享；
- **重启自愈 & 不唤醒休眠盘**：用 `crontab` 每 2 分钟仅比对内存里的 `/proc/mounts` 自动补挂，并配合 `/etc/rcK.d/` 关机前自动卸载，避免固件更新报 `target is busy`；
- **单文件分享**：隐私目录里的个别文件可用同卷 `ln` / `cp -al` 一键硬链接分享，删链接绝不影响原文件。

</details>

---

## 四、常见问题速查（遇到问题先看这里）

| 遇到什么问题？ | 为什么会这样？ | 怎么 1 分钟解决？ |
|---|---|---|
| **手机输锁屏密码或微信/支付宝付款时画面变黑** | Android 系统底层防截屏保护（`FLAG_SECURE`），原版和所有无 Root 录屏都会黑 | 用本版三层盲输入：① 开 Shizuku 直接敲电脑键盘；② 插 USB 用首页「黑屏盲输密码」；③ **ADB 掉线直接点工具栏 `[ ]` 定位框传截图透传盲点**！ |
| **无线连手机时，电脑键盘打不进字/数字** | 原版在 Android 13–15 上遇到密码框/桌面会丢弃键盘事件 | 升级到 `v1.5.5-r3` 及以上版本并给手机开启 **Shizuku**（`P7` 硬件级键盘注入）；小米需开「USB 调试（安全设置）」，OPPO/一加需关「禁止权限监控」。 |
| **Windows 点「安装」报错 `0xD0000022`（无法访问 `Windows\Temp`）** | 普通权限启动便携版无权写入系统临时目录 | 升级到 `v1.5.5-r2` 及以上版本（`P6` 已自动唤起 UAC 管理员提权弹窗，点「是」即可）。 |
| **「USB 手机熄屏」里下载 `scrcpy` 卡住不动** | 国内直连 GitHub Releases 易超时 | 升级到 `v1.5.5-r2` 及以上版本，已内置 6 个大陆高速镜像源自动切换，也支持手动填入自定义加速前缀。 |
| **连上 WireGuard 后打不开校园网/知网，或刷网页很慢** | 客户端配置里 `AllowedIPs` 填成了 `0.0.0.0/0`（全局代理） | 改成 **Split Tunnel 分流**：`AllowedIPs = <家里网段>/24, <VPN网段>/24`。 |
| **远控 Windows 电脑没有自动黑屏** | ① 没点「安装」装成系统服务；② 关闭了 `Enable privacy mode`；③ 电脑还停在锁屏页 | 先输密码解锁进桌面（解锁后 1 秒内自动黑屏），并确认已安装为 Windows Service 且开启了隐私模式权限。 |
| **连手机依然提示「你的国家不支持手机远控」** | 控制端或被控端有一边没填自建服务器，还在连官方服务器 | **电脑端和手机端两边**都必须填同一个自建 `ID Server` 和 `Key`。 |
| **底部不亮绿点 `Ready` 或提示 `Key mismatch`** | 没先开 WireGuard 却填了内网 IP，或复制 `Key` 时漏了末尾的 `=` | 先确认 WireGuard 握手正常，再完整核对 44 位公钥（含末尾 `=`，不要带多余空格）。 |

---

## 五、底层改动清单与 Fork 云编译（开发者查阅）

<details>
<summary>🔧 点此展开完整源码补丁清单（<code>B1–P8</code>，由 <code>custom/apply_patches.py</code> 幂等维护）</summary>

| 编号 | 功能说明 | 涉及源码文件 | 底层实现要点 |
|---|---|---|---|
| **B1** | 去 Android 12 秒防诈倒计时 | `flutter/lib/mobile/pages/server_page.dart` | 点击 `Start service` / `Screen Capture` 直接启动，移除 12s 锁定弹窗。 |
| **B2** | 精简 Android 服务启动弹窗 | `flutter/lib/models/server_model.dart` | 跳过冗余日志目录与文件传输向导，保留系统必要权限弹窗。 |
| **E2** | 解锁 Desktop `hide_cm` | `src/ipc.rs`、`desktop_setting_page.dart`、`server_model.dart` | 解除开源自建 Server 下的 Pro/Custom Client 限制，桌面端设置页直接显示开关。 |
| **P1** | Windows 自动防偷窥黑屏 + 锁物理键鼠 | `src/server/connection.rs` | 远控解锁桌面后 1s 内自动拉起 Privacy Mode 1（`WDA_EXCLUDEFROMCAPTURE` + 底层拦截物理键鼠），支持工具栏手动临时关闭并尊重宿主机权限设置。 |
| **P2** | 全平台默认断开自动锁屏 + 零闪屏时序 | `src/server/connection.rs`、`src/common.rs` | 默认勾选 `Lock after session end`（仅交互会话、多端并发防误锁、含异常断网/合盖触发），Windows 强制先锁屏再延时 350ms 撤黑幕。 |
| **P3** | Android 断开自动锁屏熄屏（API 28+） | `src/server/connection.rs`、`MainService.kt`、`toolbar.dart` | 通过无障碍服务调用 `GLOBAL_ACTION_LOCK_SCREEN`，并在控制端工具栏放开开关。 |
| **P4** | Android Shizuku 物理真熄屏 + 极暗兜底 | `AndroidPrivacyHelper.kt`、`DisplayPowerUserService.kt`、`IDisplayPowerService.aidl`、`MainService.kt`、`MainActivity.kt`、`server_page.dart`、`connection.rs` | 授权 Shizuku 后经 `UID 2000` UserService 调用 `DisplayControl`/`SurfaceControl.setDisplayPowerMode(0)`（兼容 Android 9–15+，支持多会话计数与实时切换）；无 Shizuku 时自动降级 `0.4%` 极暗背光。 |
| **P5** | Windows 内置 USB 安卓真熄屏控制台 + ADB 盲输 | `scrcpy_usb_dialog.dart`、`desktop_home_page.dart` | 多设备 `-s` 选控、活跃 RustDesk/scrcpy 冲突保护、6 个中国大陆镜像源自动切换 + SHA-256 校验、一键 ADB 永久录屏/激活 Shizuku、掩码临时内存 ADB `KEYCODE` 盲输支付/解锁密码。 |
| **P6** | Windows 安装/卸载自动唤起 UAC 提权 | `src/ui_interface.rs`、`src/core_main.rs` | 触发 `--install` / `--uninstall` / `--silent-install` 等入口时非管理员自动 `ShellExecuteW("runas")`（带 `--uac-elevated` 防循环），彻底解决 `0xD0000022`。 |
| **P7** | Android Shizuku 硬件级真键盘映射 | `IDisplayPowerService.aidl`、`DisplayPowerUserService.kt`、`AndroidPrivacyHelper.kt`、`InputService.kt` | 经 `UID 2000 InputManagerGlobal`/`InputManager.injectInputEvent` 注入硬件级按键并归一化小键盘 `NUMPAD_0..9`，修复 Android 13–15 锁屏/支付黑屏及无 `InputConnection` 场景键盘失效（保留中文 IME 兼容）。 |
| **P8** | 免 ADB / 免 Shizuku 黑屏盲操参考截图与定位框 | `flutter/lib/common/widgets/blind_overlay.dart`、`remote_toolbar.dart`、`desktop/pages/remote_page.dart`、`mobile/pages/remote_page.dart` | 基于 `CanvasModel` 实时画布坐标 1:1 映射，支持上传本地截图、防误触微调模式（拖拽移动/四角缩放/3×4 九宫格/透明度/多预设本地保存）与 `IgnorePointer` 100% 点击透传盲操，Desktop & Mobile 双端内置。 |
| **E4** | （可选）允许 HTTPS API 保留 `:21114` | `custom/apply_patches.py --allow-https-21114` | 默认关闭；手动触发 Workflow 时按需勾选。 |

</details>

<details>
<summary>☁️ 点此展开：如何 Fork 本仓库并启用 GitHub Actions 免费云编译 & 每周自动同步上游</summary>

本仓库已清理全部 11 条上游冗余工作流，仅保留唯一的精简流水线 [`.github/workflows/custom-build.yml`](.github/workflows/custom-build.yml)（内置 Google Maven Mirror 防 Gradle `HTTP 429` 限流与依赖缓存）：

1. **Fork 本仓库**到你自己的 GitHub 账号下；
2. 打开你 Fork 仓库的 **Actions** 标签页，点击绿色按钮 **I understand my workflows, go ahead and enable them**；
3. 左侧点 **Custom Build (Android arm64-v8a & Windows x64 + Auto Sync)** → 右侧点 **Run workflow**：
   - `source`：`fork_master`（编译当前仓库源码）或 `upstream_release`（实时拉取上游最新 Release 并自动打补丁）；
   - `build_android` / `build_windows`：默认均为 `true`；
   - `revision`：留空自动递增版本号（`v1.5.5-r1` → `r2` → `r3`…）；
4. 等待约 **25–45 分钟** 即可在仓库 **Releases** 页面下载双端安装包；
5. **每周日自动追踪上游**：每周日北京时间 `10:00`（UTC `02:00`）自动检测 `rustdesk/rustdesk` 最新 Release → 解析上游依赖版本（[custom/resolve_upstream.py](custom/resolve_upstream.py)）→ 跑幂等补丁校验 → 自动发版；如未来上游改版导致 Patch 冲突，会自动建一条 **Issue** 提醒更新。

> **安全提醒**：如使用本地 Git Push 推送修改，建议使用单仓库限时 Fine-grained Token（仅开 `Actions`/`Contents`/`Workflows` R/W），用完立刻 Revoke；日常每周自动构建仅依赖仓库内置 `GITHUB_TOKEN`。

</details>

---

## 原版 RustDesk 说明

本项目基于开源 [RustDesk](https://github.com/rustdesk/rustdesk)（AGPL-3.0）构建，完整上游构建说明与多语言文档请参阅 [docs/README-ZH.md](docs/README-ZH.md) 与 [上游官方仓库](https://github.com/rustdesk/rustdesk)。
