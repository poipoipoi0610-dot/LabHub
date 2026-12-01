.PHONY: build test release
build:
	go build -trimpath -ldflags='-s -w' -o dist/labhub ./cmd/labhub
test:
	go test ./...
	go vet ./...
release:
	./scripts/build-release.sh
