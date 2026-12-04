# AUV一键脚本 · SAP 免费版说明书

把节点装到 **SAP BTP Cloud Foundry 免费层**上白嫖的一套脚本。
先把丑话说在前面：这套东西**没有在真实 SAP 账号上实测过**，脚本都过了
bash 语法校验、配置逻辑按 sing-box / Cloudflare 官方文档写的，但 SAP
免费层的政策和界面说变就变，真跑的时候遇到报错，把日志发回来再改。

---

## 一、SAP 免费层是什么脾气（先看，省得白忙）

- 应用是**容器方式**跑的：没有 systemd、不能指望 root 持久化，
  磁盘是临时的——**应用一重启，下载的内核、生成的证书全没了**，
  脚本每次启动都会重新下载、重新生成（所以启动比 VPS 慢）。
- 平台只给应用**一个对外入口端口**（环境变量 `PORT`，老名字
  `VCAP_APP_PORT`），而且走的是 HTTP 路由：**只转发 TCP 的
  HTTP / WebSocket 流量，不转发 UDP，也不转发裸 TCP**。
  这一条决定了下面很多事：
  - VLESS + WebSocket 是唯一能正大光明对外的协议；
  - Hysteria2（UDP）进程能跑，但默认**连不进来**；
  - AnyTLS、Shadowsocks 这种裸 TCP 协议同理，默认出不了门。
- 免费层内存小（约 512MB–1GB），只适合跑一个 sing-box 轻着用。
- 免费试用账号有期限，过期或政策调整，应用可能被停——别拿它当主力。

---

## 二、四个脚本分别是干嘛的

| 文件 | 内容 | 能不能真用 |
|---|---|---|
| `sap.sh` | 通用版：sing-box + VLESS-WS，可选 Argo 临时/固定隧道 | ✅ 免费层真正能用的就是它 |
| `saph.sh` | Hysteria2 版（自签证书） | ⚠️ 进程能跑，UDP 默认进不来，只出候选链接 |
| `sapsbx.sh` | sing-box 精简多协议：VLESS-WS / AnyTLS / SS2022 选着开 | ✅ WS 能用；另两个默认只在内部监听（见第五节） |
| `sapsbxh.sh` | 组合版：VLESS-WS（对外）+ Hy2（同端口 UDP）一个进程搞定 | ✅ WS 可用；Hy2 同上，看直达地址 |

和 VPS 主脚本 `agsx.sh` 的一个区别：SAP 版 sing-box 的 VLESS-WS 是
**普通版，没有 Xray 那套 ENC 加密层**（sing-box 不支持那个），
靠 CF / Argo 在外面套 TLS，UUID 仍然是节点密码。

---

## 三、注册 SAP 免费账号（大概步骤，界面以官网为准）

1. 打开 SAP 官网注册 **SAP BTP Trial（免费试用）**账号，用邮箱注册、
   验证、登录。
2. 进入 BTP Cockpit，创建一个 **Trial 子账户**（区域就近选，
   比如新加坡；不同区域的免费额度、速度不一样）。
3. 在子账户里启用 **Cloud Foundry 环境**，创建一个 **Org** 和
   一个 **Space**（试用版通常向导里一并建好）。
4. 记下这个 Space 的 **API Endpoint**（形如
   `https://api.cf.<区域>.hana.ondemand.com`），等下命令行登录要用。

---

## 四、部署（命令行方式，最稳）

1. 本地装 **Cloud Foundry CLI**（`cf` 命令，SAP 官网有各系统安装包）。
2. 登录并对准你的空间：

   ```bash
   cf login -a https://api.cf.<你的区域>.hana.ondemand.com
   cf target -o <你的Org> -s <你的Space>
   ```

3. 把本仓库拉到本地，进仓库目录。打开 `manifest.yml` 看一眼：
   默认启用的就是 `sap.sh`；想换脚本就改里面注释写的那两处
   （`name` 和 `command`）。
4. 先把密钥类环境变量设好（**别写进 manifest 提交 Git**）：

   ```bash
   cf set-env agsx-sap UUID <你自己生成的一个UUID>
   cf set-env agsx-sap NAME 大哥-SAP
   # 要固定隧道再加这两行（可选）：
   cf set-env agsx-sap AGN argo.你的域名
   cf set-env agsx-sap AGK <CF隧道Token>
   ```

5. 推送：

   ```bash
   cf push
   ```

6. 看日志确认链接打出来了：

   ```bash
   cf logs agsx-sap --recent
   ```

   日志里会打印节点链接，复制进客户端即可。

改了环境变量之后要 `cf restart agsx-sap` 才生效。

---

## 五、环境变量总表

| 变量 | 干嘛的 | 不填会怎样 |
|---|---|---|
| `UUID` | 节点密码（Hy2 密码、SS 密码都由它派生） | 每次启动随机，**链接每次都变**，强烈建议固定填 |
| `NAME` | 节点名前缀 | 用各脚本默认名 |
| `WS_PATH` | WebSocket 路径 | 按 UUID 派生，重启不变 |
| `ARGO` | `y` = 启用临时 Argo 隧道 | 不开隧道，走 CF 自带路由 |
| `AGN` | 固定隧道绑好的子域名 | 填了 AGK 就必须填它 |
| `AGK` | 固定隧道 Token | ⚠️ 密钥！只填平台环境变量，别进 Git |
| `AGQC` | 隧道模式：`udp` = QUIC，其余 = http2(TCP) | 默认 http2，兼容性最好 |
| `DOMAIN` | 手动指定对外域名 | 自动从 CF 路由解析；解析不到时手动填 |
| `SAP_PROTOCOLS` | 仅 sapsbx.sh：`vwpt,anpt,sspt` 逗号分隔选协议 | 默认只开 vwpt |
| `EXPOSE` | 仅 sapsbx.sh：哪个协议占对外 PORT | 默认优先 vwpt |
| `SS_PWD` | 手动指定 SS2022 密码（16 字节 base64） | 按 UUID 派生，重启不变 |
| `HY2_SNI` | Hy2 自签证书的 SNI | 默认 `www.bing.com` |
| `PUBLIC_HOST` | 平台给了直达地址时填（sapsbx.sh） | 不填就不给 AnyTLS/SS 出链接 |
| `PUBLIC_UDP_HOST` / `PUBLIC_UDP_PORT` | Hy2 直达地址/端口（saph、sapsbxh） | 不填 Hy2 只有候选链接 |
| `PORT` / `VCAP_APP_PORT` | 平台给的入口端口 | 平台自动注入，不用管 |

---

## 六、几个容易踩的坑

- **链接每次重启都变？** 八成是没固定 `UUID`。UUID 固定后，
  WS 路径和 SS 密码都是由它派生的，链接就稳了。临时隧道的域名
  本身每次都会变，想长期用就上固定隧道（AGN+AGK）。
- **固定隧道记得在 Cloudflare 面板里**把 AGN 那个子域名指到
  `http://localhost:<PORT>`（PORT 是平台实际给的端口，日志里有），
  脚本只负责拿 Token 把隧道连出去，指向关系在 CF 那边配。
- **Hy2 连不上不是脚本坏了**，是免费层不转发 UDP（第一节说了）。
  真想用 Hy2，还是回 VPS 版 `agsx.sh`。
- **应用启动慢**是正常的：每次启动都要现下载内核、生成证书，
  内存又小，别急着判它死了，先看 `cf logs --recent`。
- **免费层额度和试用期**以 SAP 当时的政策为准，重要节点别只押这里。

---

## 七、和勇哥 SAP 版的思路差异（顺带说明）

思路相同（把节点适配进 CF 免费环境、靠 WS+隧道对外），实现是这边
原创的：变量名跟 `agsx.sh` 全面对齐、链接拼装规则一致、密钥全部走
环境变量不落仓库，并且把 UDP/裸 TCP 在免费层不可达这件事在脚本输出
和本文档里明说了，不拼假链接。
