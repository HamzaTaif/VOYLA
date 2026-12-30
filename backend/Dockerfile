FROM dart:stable AS build

WORKDIR /app
COPY packages/viola_shared ./packages/viola_shared
COPY backend ./backend

WORKDIR /app/backend
RUN dart pub get
RUN dart compile exe bin/server.dart -o /app/viola_cafe_server

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y ca-certificates tzdata && rm -rf /var/lib/apt/lists/*
ENV TZ=Asia/Karachi

WORKDIR /app
COPY --from=build /app/viola_cafe_server /app/viola_cafe_server
COPY backend/migrations /app/migrations
COPY backend/public /app/public

EXPOSE 8080
ENTRYPOINT ["/app/viola_cafe_server"]
