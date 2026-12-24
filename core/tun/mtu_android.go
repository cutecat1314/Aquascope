//go:build android && cgo

package tun

// Android 的 VpnService.setMtu 允许 1280..65535，默认沿用 9000
// （与上游 Android 客户端一致）。
const (
	tunMtuMin     = 1280
	tunMtuMax     = 65535
	tunMtuDefault = 9000
)
