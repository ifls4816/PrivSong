# The gateway and the page it serves. The first stage needs npm; what runs is Node and dist/ alone.
FROM node:22-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN npm run build

FROM node:22-alpine
ENV NODE_ENV=production PRIVSONG_DATA=/data
WORKDIR /app
COPY package.json ./
COPY --from=build /app/dist ./dist
# Holds the key the sessions are sealed with. Without a volume, each new container signs everyone out.
RUN mkdir /data && chown node:node /data
VOLUME /data
USER node
EXPOSE 5180
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s CMD wget -qO /dev/null "http://127.0.0.1:${PORT:-5180}/api/health" || exit 1
CMD ["node", "dist/server/index.js"]
