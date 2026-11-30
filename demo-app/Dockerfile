# ---- Build ----
# No build step: the app has no dependencies, but we keep a builder stage so the
# published image only contains the runtime files.
FROM node:22-alpine AS build
WORKDIR /app
COPY package.json server.js ./

# ---- Runtime ----
FROM node:22-alpine
WORKDIR /app
ENV NODE_ENV=production PORT=8080
COPY --from=build /app/package.json /app/server.js ./
USER node
EXPOSE 8080
CMD ["node", "server.js"]