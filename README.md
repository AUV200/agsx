<img width="2736" height="912" alt="dfa3add1-1ef4-471d-8654-54f940de5afe" src="https://github.com/user-attachments/assets/1f21c23f-807c-476e-93d1-3d6bc7a669e4" />
 AUV一键脚本

一键搭建脚本，Sing-box + Xray 双内核

打开生成器网页，照着 1 → 4 步勾完，命令自动生成，复制命令到服务器上按回车就能装好（对小白非常友好）

进入命令生成器网页→https://auv200.github.io/agsx/

## 三步装好

1. 打开生成器网页（`index.html`，或本仓库的 GitHub Pages 地址），勾选想要的协议
2. 复制网页生成的安装命令
3. 粘贴到服务器的 SSH 里，回车，等它装完，复制打印出来的节点链接导入客户端

## 支持的协议（17 个）

**Xray 内核**：Vless-tcp-reality-enc、Vless-ws-enc、Vless-tcp-vision-tls、Vless-ws-tls、Vless-xhttp-reality-enc、Vless-xhttp-enc、Vless-xhttp-tls-UDP、Vless-xhttp-tls-TCP/UDP

**Sing-box 内核**：Hysteria2、Vmess-ws、Tuic、AnyTLS、Snell-v6、Naiveproxy、Any-reality、Shadowsocks-2022、Socks5

还支持：Argo 临时/固定隧道、Clash 订阅链接、WARP 出站、CDN 优选、Hy2 端口跳跃。

## 快捷命令（装完后在服务器上用）

| 命令 | 干嘛的 |
|---|---|
| `agsx list` | 节点显示命令 |
| `agsx rep` | 改完设置重跑（配合生成器网页：把旧命令粘贴回网页改好，再回服务器跑这个） |
| `agsx res` | 重启脚本命令 |
| `agsx del` | 卸载脚本命令 |
| `agsx upx` | 升级 Xray 内核 |
| `agsx ups` | 升级 Sing-box 内核 |
| `agsx upa` | 升级 Argo 内核 |

## 一键安装命令长这样

在生成器网页里拼好，形如：

```bash
vlpt="" hypt="" vwpt="" argo="vwpt" bash <(curl -Ls https://raw.githubusercontent.com/AUV200/agsx/main/agsx.sh)
```

端口留空 = 随机分配，最省心。

## 注意

- 生成的命令里包含你的节点密码（UUID），请自己保存好，不要截图、不要发给别人
- Cloudflare 隧道 Token（agk）是钥匙，不要外传
- 内核全部从官方源下载：Sing-box（SagerNet）、Xray（XTLS）、cloudflared（Cloudflare）

## 许可证

MIT，见 `LICENSE`。
