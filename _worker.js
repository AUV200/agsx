// ============================================================
// AUV一键脚本 · Cloudflare Workers 版（单文件）
// 功能：在 Cloudflare Workers 上跑一个 VLESS over WebSocket 节点
//
//
// 1. 打开 Cloudflare 控制台 → Workers & Pages → 创建 Worker，随便起个名
// 2. 把本文件全部内容粘贴进 Worker 的代码编辑器，点「部署」
// 3. 在 Worker 的「设置 → 变量和机密」里添加环境变量 UUID，填你自己的 UUID
// （不设也行，会用下面 DEFAULT_UUID，但那是公开的默认值，必须改！）
//
//
// - UUID ：节点密码（UUID 格式），强烈建议设置
// - PROXYIP ：回落代理 IP。直连目标失败时改走它，例如 proxyip.example.com 或 1.2.3.4
//
//
// - Workers 只能转发 TCP，不能转发 UDP，所以 Hysteria2 / TUIC 这类 UDP 协议用不了
// - 免费版 Workers 每天有请求数上限（通常 10 万次/天），超了当天就停
// - 访问 / → 伪装页面
// - 访问 /<你的UUID> → 显示节点链接和订阅内容
// ============================================================

import { connect} from 'cloudflare:sockets';

// 未设置环境变量 UUID 时的兜底值（公开的，人人可用，务必改掉）
const DEFAULT_UUID = 'd342d11e-d424-4583-b36e-524ab1f0afa4';

// ---------- 小工具 ----------

// 把 "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" 转成 16 字节数组，方便和报文里的 UUID 比对
function uuidToBytes(uuid) {
const hex = uuid.replace(/-/g, '');
const bytes = new Uint8Array(16);
for (let i = 0; i < 16; i++) {
bytes[i] = parseInt(hex.substr(i * 2, 2), 16);
}
return bytes;
}

// 校验报文里的 16 字节是否等于配置的 UUID
function uuidMatches(bytes, offset, uuidBytes) {
for (let i = 0; i < 16; i++) {
if (bytes[offset + i]!== uuidBytes[i]) return false;
}
return true;
}

// base64url 解码（WebSocket 早期数据 0-RTT 用的就是这个编码）
function base64UrlDecode(str) {
const b64 = str.replace(/-/g, '+').replace(/_/g, '/');
const bin = atob(b64.padEnd(Math.ceil(b64.length / 4) * 4, '='));
const bytes = new Uint8Array(bin.length);
for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
return bytes;
}

function base64Encode(str) {
return btoa(unescape(encodeURIComponent(str)));
}

// ---------- VLESS 报文解析 ----------
// VLESS 请求头格式：
// [1字节 版本][16字节 UUID][1字节 附加信息长度][附加信息][1字节 命令]
// [2字节 端口][1字节 地址类型][地址][原始数据...]
// 地址类型：1=IPv4(4字节) 2=域名(1字节长度+域名) 3=IPv6(16字节)
// 命令：1=TCP 2=UDP（本脚本只处理 TCP）
function parseVlessHeader(buf, uuidBytes) {
const bytes = new Uint8Array(buf);
if (bytes.length < 24) throw new Error('报文太短');

let offset = 0;
const version = bytes[offset++];
if (!uuidMatches(bytes, offset, uuidBytes)) throw new Error('UUID 不对');
offset += 16;

const addonLen = bytes[offset++];
offset += addonLen;

const command = bytes[offset++];
if (command!== 1) throw new Error('只支持 TCP（命令=1），UDP 请用别的协议');

const port = (bytes[offset] << 8) | bytes[offset + 1];
offset += 2;

const addrType = bytes[offset++];
let host = '';
if (addrType === 1) {
host = `${bytes[offset]}.${bytes[offset + 1]}.${bytes[offset + 2]}.${bytes[offset + 3]}`;
offset += 4;
} else if (addrType === 2) {
const len = bytes[offset++];
host = new TextDecoder().decode(bytes.slice(offset, offset + len));
offset += len;
} else if (addrType === 3) {
const parts = [];
for (let i = 0; i < 8; i++) {
parts.push(((bytes[offset + i * 2] << 8) | bytes[offset + i * 2 + 1]).toString(16));
}
host = `[${parts.join(':')}]`;
offset += 16;
} else {
throw new Error('未知地址类型');
}

// payload 是头部之后剩下的原始数据，要原样转发给目标
return { version, host, port, payload: bytes.slice(offset)};
}

// ---------- WebSocket <-> TCP 互转 ----------

async function handleWebSocket(request, env) {
const uuid = (env.UUID || DEFAULT_UUID).toLowerCase();
const uuidBytes = uuidToBytes(uuid);
const proxyIP = env.PROXYIP || '';

const pair = new WebSocketPair();
const [client, server] = Object.values(pair);
server.accept();

let remoteSocket = null;
let remoteWriter = null;
let remoteReader = null;
let headerSent = false; // VLESS 响应头只需要在第一个回包前加一次
let closed = false;

const cleanup = () => {
if (closed) return;
closed = true;
try { remoteWriter?.releaseLock();} catch (_) {}
try { remoteReader?.cancel();} catch (_) {}
try { remoteSocket?.close();} catch (_) {}
try { server.close();} catch (_) {}
};

// 把目标返回的数据持续推回 WebSocket
const pumpRemoteToWs = async (version) => {
try {
while (true) {
const { done, value} = await remoteReader.read();
if (done) break;
if (!value || value.byteLength === 0) continue;
if (!headerSent) {
headerSent = true;
// VLESS 响应头：[版本号, 0]，拼在第一块数据前面
const out = new Uint8Array(value.byteLength + 2);
out[0] = version;
out[1] = 0;
out.set(value, 2);
server.send(out);
} else {
server.send(value);
}
}
} catch (_) {
// 对端断开很常见，静默清理即可
}
cleanup();
};

// 建立到目标的 TCP 连接；直连失败且配了 PROXYIP 时，用 PROXYIP 再试一次
const openRemote = async (host, port) => {
try {
return connect({ hostname: host, port});
} catch (_) {
if (proxyIP) return connect({ hostname: proxyIP, port});
throw new Error('连接目标失败');
}
};

// 处理客户端发来的一块数据：第一块要解析 VLESS 头并建连，之后直接转发
const handleChunk = async (chunk) => {
const data = chunk instanceof ArrayBuffer? chunk: chunk.buffer || chunk;
if (remoteWriter) {
await remoteWriter.write(data);
return;
}
const { version, host, port, payload} = parseVlessHeader(data, uuidBytes);
remoteSocket = await openRemote(host, port);
remoteWriter = remoteSocket.writable.getWriter();
remoteReader = remoteSocket.readable.getReader();
if (payload.byteLength > 0) await remoteWriter.write(payload);
pumpRemoteToWs(version); // 不 await，后台跑
};

// 0-RTT 早期数据：客户端可能把第一块数据放在握手头里
const earlyData = request.headers.get('sec-websocket-protocol');
if (earlyData) {
try {
handleChunk(base64UrlDecode(earlyData).buffer).catch(cleanup);
} catch (_) { /* 早期数据坏了就等正常消息 */}
}

server.addEventListener('message', (event) => {
handleChunk(event.data).catch(cleanup);
});
server.addEventListener('close', cleanup);
server.addEventListener('error', cleanup);

return new Response(null, { status: 101, webSocket: client});
}

// ---------- 页面与订阅 ----------

function decoyPage() {
const html = `<!DOCTYPE html>
<html lang="zh-CN">
<head><meta charset="utf-8"><title>Welcome</title></head>
<body style="font-family:sans-serif;text-align:center;margin-top:15%">
<h1>Welcome</h1>
<p>网站建设中，敬请期待。</p>
</body>
</html>`;
return new Response(html, { headers: { 'Content-Type': 'text/html; charset=utf-8'}});
}

// 访问 /<UUID> 时生成节点信息：裸链接 + base64 订阅 + Clash / sing-box 配置片段
function subscriptionPage(request, env) {
const uuid = (env.UUID || DEFAULT_UUID).toLowerCase();
const url = new URL(request.url);
const host = url.hostname;
const name = 'AUV-Workers';
const link = `vless://${uuid}@${host}:443?encryption=none&security=tls&sni=${host}&type=ws&host=${host}&path=%2F#${encodeURIComponent(name)}`;

const clash = `- name: "${name}"
type: vless
server: ${host}
port: 443
uuid: ${uuid}
udp: false
tls: true
servername: ${host}
network: ws
ws-opts:
path: /
headers:
Host: ${host}`;

const singbox = {
type: 'vless',
tag: name,
server: host,
server_port: 443,
uuid,
tls: { enabled: true, server_name: host},
transport: { type: 'ws', path: '/', headers: { Host: host}},
};

const text = [
'节点链接（VLESS）：',
link,
'',
'通用订阅内容（base64，可直接粘贴到客户端的订阅框）：',
base64Encode(link),
'',
'Clash 配置片段：',
clash,
'',
'sing-box 出站配置片段：',
JSON.stringify(singbox, null, 2),
'',
'提醒：Workers 只能走 TCP，udp 请保持关闭。',
].join('\n');

return new Response(text, { headers: { 'Content-Type': 'text/plain; charset=utf-8'}});
}

// ---------- 入口 ----------

export default {
async fetch(request, env) {
const url = new URL(request.url);
const uuid = (env.UUID || DEFAULT_UUID).toLowerCase();

// WebSocket 升级请求 = 节点流量
if (request.headers.get('Upgrade') === 'websocket') {
return handleWebSocket(request, env);
}

// /<UUID> 返回订阅信息，其余一律伪装页
if (url.pathname === `/${uuid}`) {
return subscriptionPage(request, env);
}
return decoyPage();
},
};
