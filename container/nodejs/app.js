// AUV一键脚本（agsx）容器版 —— 入口 HTTP 服务
//
// 干两件事：
//   1) 对外装样子：普通访问返回一个伪装页面，应付平台健康检查，看着像个正常小站。
//   2) 给节点让路：路径命中 WS_PATH 的请求（含 WebSocket 升级）原样转发给
//      本机内部的 Xray Vless-ws-enc 入站。这样在「只给一个对外端口」的平台上，
//      节点流量和网页流量共用同一个端口进来，再在这里分流。
//
// 零依赖，只用 Node 自带模块。

const http = require('http');
const net = require('net');

const PORT = parseInt(process.env.PORT || '8080', 10);
const WS_PATH = process.env.WS_PATH || '/agsx';
const WS_PORT = parseInt(process.env.WS_PORT || '10001', 10);

const PAGE = `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Field Notes</title>
<style>
  body { font-family: Georgia, serif; margin: 0; color: #222; background: #faf8f4; }
  header { padding: 48px 24px 8px; max-width: 680px; margin: 0 auto; }
  h1 { font-size: 28px; margin: 0 0 6px; }
  header p { color: #777; margin: 0; font-size: 14px; }
  main { max-width: 680px; margin: 0 auto; padding: 24px; }
  article { border-top: 1px solid #e3ddd2; padding: 18px 0; }
  article h2 { font-size: 19px; margin: 0 0 6px; }
  article p { color: #555; line-height: 1.6; margin: 0; font-size: 15px; }
  article time { color: #999; font-size: 12px; }
  footer { max-width: 680px; margin: 0 auto; padding: 24px; color: #aaa; font-size: 12px; }
</style>
</head>
<body>
<header>
  <h1>Field Notes</h1>
  <p>Occasional notes on tools, travel and other small things.</p>
</header>
<main>
  <article>
    <time>2026-11-18</time>
    <h2>Keeping a small server tidy</h2>
    <p>A few habits that keep a tiny VPS easy to live with: automatic security
    updates, one directory per project, and a monthly look at the disk usage.</p>
  </article>
  <article>
    <time>2026-10-02</time>
    <h2>Notes on a slow train ride</h2>
    <p>The line along the coast is slower than the express, but the windows are
    bigger and the stations still sell printed timetables.</p>
  </article>
  <article>
    <time>2026-08-21</time>
    <h2>A reading list for the autumn</h2>
    <p>Three essays, one novel, and a field guide I keep coming back to.</p>
  </article>
</main>
<footer>&copy; 2026 Field Notes</footer>
</body>
</html>`;

function isWsPath(url) {
  return url === WS_PATH || url.startsWith(WS_PATH + '?') || url.startsWith(WS_PATH + '/');
}

const server = http.createServer((req, res) => {
  if (isWsPath(req.url)) {
    // 普通 HTTP 请求转发给内部 WS 入站（一般只有升级请求才是真流量）
    const proxy = http.request(
      { host: '127.0.0.1', port: WS_PORT, path: req.url, method: req.method, headers: req.headers },
      (pres) => {
        res.writeHead(pres.statusCode || 502, pres.headers);
        pres.pipe(res);
      }
    );
    proxy.on('error', () => {
      if (!res.headersSent) res.writeHead(502, { 'Content-Type': 'text/plain' });
      res.end('Bad Gateway');
    });
    req.pipe(proxy);
    return;
  }
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(PAGE);
});

// WebSocket 升级：把原始 TCP 流整段对接到内部 Xray WS 入站
server.on('upgrade', (req, socket, head) => {
  if (!isWsPath(req.url)) {
    socket.destroy();
    return;
  }
  const upstream = net.connect(WS_PORT, '127.0.0.1', () => {
    const lines = [`${req.method} ${req.url} HTTP/${req.httpVersion}`];
    for (let i = 0; i + 1 < req.rawHeaders.length; i += 2) {
      lines.push(`${req.rawHeaders[i]}: ${req.rawHeaders[i + 1]}`);
    }
    upstream.write(lines.join('\r\n') + '\r\n\r\n');
    if (head && head.length) upstream.write(head);
    upstream.pipe(socket);
    socket.pipe(upstream);
  });
  upstream.on('error', () => socket.destroy());
  socket.on('error', () => upstream.destroy());
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`[app] 入口服务已启动 :${PORT}，WS 路径 ${WS_PATH} -> 127.0.0.1:${WS_PORT}`);
});
