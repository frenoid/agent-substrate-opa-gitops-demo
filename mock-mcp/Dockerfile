FROM golang:1.24-alpine AS builder
WORKDIR /src
COPY go.mod ./
COPY mock-mcp/ ./mock-mcp/
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/trade-mcp-server ./mock-mcp

FROM alpine:3.21
COPY --from=builder /out/trade-mcp-server /usr/local/bin/trade-mcp-server
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/trade-mcp-server"]
