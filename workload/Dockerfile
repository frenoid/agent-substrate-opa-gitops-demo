FROM golang:1.24-alpine AS builder
WORKDIR /src
COPY go.mod ./
COPY workload/ ./workload/
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/trader-agent ./workload

FROM alpine:3.21
COPY --from=builder /out/trader-agent /usr/local/bin/trader-agent
EXPOSE 80
ENTRYPOINT ["/usr/local/bin/trader-agent"]