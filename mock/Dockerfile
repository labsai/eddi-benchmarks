# Build from the repository root:  docker build -f mock/Dockerfile -t workflow-mock .
FROM golang:1.23-alpine AS build
WORKDIR /src
COPY mock/ ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /workflow-mock .

FROM scratch
COPY --from=build /workflow-mock /workflow-mock
COPY scenario/ /scenario/
ENV MOCK_SCENARIO=/scenario/order-support.json
EXPOSE 11434
ENTRYPOINT ["/workflow-mock"]
