# AUV一键脚本（agsx）容器版
# 基于 Node 官方 Alpine 镜像：体积小，带 node 跑占位/入口服务，
# sing-box / Xray / cloudflared 二进制由 start.sh 在启动时从官方源下载，
# 镜像本身不打包内核，永远拉最新版。
FROM node:lts-alpine

# start.sh 需要的工具：bash、下载、解压、生成证书
RUN apk add --no-cache bash curl unzip tar openssl ca-certificates

WORKDIR /app
COPY package.json app.js start.sh ./
RUN chmod +x start.sh

# 平台会注入自己的 PORT，这里只是声明默认值
EXPOSE 8080

CMD ["bash", "start.sh"]
