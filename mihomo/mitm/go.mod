module aquascope/mitm

go 1.23.0

toolchain go1.24.5

require (
	github.com/andybalholm/brotli v1.1.1
	github.com/klauspost/compress v1.17.9
	golang.org/x/text v0.22.0
	mihomo-hmos/core/bridge v0.0.0
)

require (
	github.com/dlclark/regexp2 v1.12.0 // indirect
	github.com/dop251/goja v0.0.0-20230806174421-c933cf95e127 // indirect
	github.com/go-sourcemap/sourcemap v2.1.3+incompatible // indirect
	github.com/google/pprof v0.0.0-20240727154555-813a5fbdbec8 // indirect
)

replace mihomo-hmos/core/bridge => ../core/mihomo-bridge
