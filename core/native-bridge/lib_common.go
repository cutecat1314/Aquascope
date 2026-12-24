//go:build !cgo

package native_bridge

import "unsafe"

func SetEventCallback(_ unsafe.Pointer) {}

func ClearEventCallback() {}

func HasEventCallback() bool { return false }

func HasReceiver() bool { return false }

func SetRemoteMode(_ bool) {}

func IsRemoteMode() bool { return false }

func PollEvents() []string { return nil }

func SendToPort(_ int64, _ string) bool { return false }
