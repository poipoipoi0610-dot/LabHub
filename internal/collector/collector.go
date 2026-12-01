// Package collector samples the local machine. It does not open a listener,
// execute remote commands, or require elevated privileges.
package collector

import (
	"context"
	"fmt"
	"math"
	stdnet "net"
	"net/netip"
	"os"
	"runtime"
	"sort"
	"strings"
	"time"

	"github.com/shirou/gopsutil/v4/cpu"
	"github.com/shirou/gopsutil/v4/disk"
	"github.com/shirou/gopsutil/v4/host"
	"github.com/shirou/gopsutil/v4/mem"
	"github.com/shirou/gopsutil/v4/net"
	"github.com/shirou/gopsutil/v4/sensors"

	"labhub/internal/model"
)

// Collect takes a fresh CPU sample over 200 ms. A failure to obtain CPU or
// memory returns an error, so an inaccessible machine cannot look healthy by
// publishing zeroes. Unsupported optional measurements are listed in Warnings.
func Collect(ctx context.Context, id, name string) (model.Snapshot, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	s := model.Snapshot{
		ID: id, Name: name, OS: runtime.GOOS, Arch: runtime.GOARCH,
		Disks: []model.Disk{}, IPs: []string{}, GPUs: []model.GPU{}, Temperatures: []model.Temperature{}, Warnings: []string{},
	}
	if err := ctx.Err(); err != nil {
		return s, err
	}
	percent, err := cpu.PercentWithContext(ctx, 200*time.Millisecond, false)
	if err != nil {
		return s, fmt.Errorf("sample CPU: %w", err)
	}
	if len(percent) == 0 || !finite(percent[0]) {
		return s, fmt.Errorf("sample CPU: no valid measurement")
	}
	s.CPUPercent = math.Max(0, math.Min(100, percent[0]))
	vm, err := mem.VirtualMemoryWithContext(ctx)
	if err != nil {
		return s, fmt.Errorf("sample memory: %w", err)
	}
	if vm.Total == 0 || !finite(vm.UsedPercent) {
		return s, fmt.Errorf("sample memory: no valid measurement")
	}
	s.Memory = model.Memory{Total: vm.Total, Used: vm.Used, Available: vm.Available, Percent: math.Max(0, math.Min(100, vm.UsedPercent))}
	s.Hostname, err = os.Hostname()
	if err != nil {
		s.Warnings = append(s.Warnings, "Hostname unavailable: "+err.Error())
	}
	if s.Name == "" {
		s.Name = s.Hostname
	}
	s.UptimeSeconds, err = host.UptimeWithContext(ctx)
	if err != nil {
		s.Warnings = append(s.Warnings, "Uptime unavailable: "+err.Error())
	}
	s.Disks, s.Warnings = collectDisks(ctx, s.Warnings)
	collectNetwork(ctx, &s)
	s.IPs, err = collectIPs()
	if err != nil {
		s.Warnings = append(s.Warnings, "IP address discovery incomplete: "+err.Error())
	}
	s.GPUs, err = collectNVIDIA(ctx)
	if runtime.GOOS == "linux" {
		amd := collectAMD()
		s.GPUs = append(s.GPUs, amd...)
		if len(amd) > 0 && len(s.GPUs) == len(amd) {
			err = nil
		}
	}
	if runtime.GOOS == "darwin" && runtime.GOARCH == "arm64" {
		s.GPUs = append(s.GPUs, model.GPU{Name: "Apple Silicon", MemoryKind: "unified", MemoryTotal: s.Memory.Total, MemoryUsedKnown: false})
		err = nil
		s.Warnings = append(s.Warnings, "Apple Silicon GPU shares system memory; GPU-only memory usage and utilization are unavailable. Unified memory capacity is not additional dedicated VRAM.")
	}
	if err != nil {
		if runtime.GOOS == "darwin" {
			s.Warnings = append(s.Warnings, "GPU telemetry unavailable: Apple/AMD GPU utilization is not supported; Apple Silicon unified memory is included in system memory.")
		} else {
			s.Warnings = append(s.Warnings, "GPU telemetry unavailable (optional NVIDIA nvidia-smi): "+err.Error())
		}
	}
	temps, err := sensors.TemperaturesWithContext(ctx)
	if err != nil {
		s.Warnings = append(s.Warnings, "Temperature sensors unavailable: "+err.Error())
	}
	for _, t := range temps {
		if finite(t.Temperature) && t.Temperature > -50 && t.Temperature < 200 && t.Temperature != 0 {
			s.Temperatures = append(s.Temperatures, model.Temperature{Sensor: t.SensorKey, Celsius: t.Temperature})
		}
	}
	if len(s.Temperatures) == 0 && err == nil {
		s.Warnings = append(s.Warnings, "No readable temperature sensors on this platform.")
	}
	if err := ctx.Err(); err != nil {
		return s, err
	}
	s.Timestamp = time.Now().UTC()
	return s, nil
}

func finite(v float64) bool { return !math.IsNaN(v) && !math.IsInf(v, 0) }

func collectDisks(ctx context.Context, warnings []string) ([]model.Disk, []string) {
	result := []model.Disk{}
	partitions, err := disk.PartitionsWithContext(ctx, true)
	if err != nil {
		warnings = append(warnings, "Disk discovery incomplete: "+err.Error())
	}
	// On macOS, prefer the writable Data volume over the sealed system volume.
	sort.SliceStable(partitions, func(i, j int) bool {
		if runtime.GOOS == "darwin" && (partitions[i].Mountpoint == "/System/Volumes/Data" || partitions[j].Mountpoint == "/System/Volumes/Data") {
			return partitions[i].Mountpoint == "/System/Volumes/Data" && partitions[j].Mountpoint != "/System/Volumes/Data"
		}
		return len(partitions[i].Mountpoint) < len(partitions[j].Mountpoint)
	})
	seenDevices, seenPaths := map[string]bool{}, map[string]bool{}
	for _, p := range partitions {
		if ctx.Err() != nil {
			break
		}
		if !storagePartition(p, runtime.GOOS) || seenPaths[p.Mountpoint] {
			continue
		}
		if p.Device != "" && seenDevices[p.Device] {
			continue
		}
		// Container bind mounts can be individual files (e.g. /etc/hosts).
		fi, statErr := os.Stat(p.Mountpoint)
		if statErr != nil || !fi.IsDir() {
			continue
		}
		u, usageErr := disk.UsageWithContext(ctx, p.Mountpoint)
		if usageErr != nil {
			warnings = append(warnings, fmt.Sprintf("Disk %s unavailable: %v", p.Mountpoint, usageErr))
			continue
		}
		if u.Total == 0 || !finite(u.UsedPercent) {
			continue
		}
		volume := model.Disk{Path: p.Mountpoint, Device: p.Device, Filesystem: p.Fstype, Total: u.Total, Used: u.Used, Free: u.Free, Percent: math.Max(0, math.Min(100, u.UsedPercent))}
		applyVolumeCapacity(&volume)
		result = append(result, volume)
		seenPaths[p.Mountpoint] = true
		if p.Device != "" {
			seenDevices[p.Device] = true
		}
	}
	if len(result) == 0 {
		warnings = append(warnings, "No readable writable storage volumes; disk capacity is unknown.")
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Path < result[j].Path })
	return result, warnings
}

func storagePartition(p disk.PartitionStat, goos string) bool {
	if p.Mountpoint == "" {
		return false
	}
	for _, opt := range p.Opts {
		for _, item := range strings.Split(opt, ",") {
			// macOS mounts hidden APFS helpers such as Recovery under /Volumes.
			// The writable Data volume also has nobrowse, but is user storage.
			if item == "ro" || (goos == "darwin" && item == "nobrowse" && strings.HasPrefix(p.Mountpoint, "/Volumes/")) {
				return false
			}
		}
	}
	if goos == "darwin" {
		// APFS helper volumes share the main storage pool and would inflate totals.
		return p.Mountpoint == "/System/Volumes/Data" || strings.HasPrefix(p.Mountpoint, "/Volumes/") || p.Mountpoint == "/"
	}
	if goos == "windows" {
		return true
	}
	switch strings.ToLower(p.Fstype) {
	case "proc", "sysfs", "tmpfs", "devtmpfs", "devpts", "cgroup", "cgroup2", "securityfs", "pstore", "debugfs", "tracefs", "configfs", "fusectl", "mqueue", "hugetlbfs", "rpc_pipefs", "binfmt_misc", "nsfs", "autofs", "squashfs", "iso9660":
		return false
	case "overlay", "aufs":
		return p.Mountpoint == "/"
	}
	return !strings.HasPrefix(p.Mountpoint, "/proc/") && !strings.HasPrefix(p.Mountpoint, "/sys/") && !strings.HasPrefix(p.Mountpoint, "/dev/")
}

func collectNetwork(ctx context.Context, s *model.Snapshot) {
	interfaces, err := stdnet.Interfaces()
	if err != nil {
		s.Warnings = append(s.Warnings, "Network interface discovery unavailable: "+err.Error())
		return
	}
	active := map[string]bool{}
	for _, iface := range interfaces {
		if iface.Flags&stdnet.FlagLoopback == 0 && iface.Flags&stdnet.FlagUp != 0 && !virtualInterface(iface.Name) {
			active[iface.Name] = true
		}
	}
	counters, err := net.IOCountersWithContext(ctx, true)
	if err != nil {
		s.Warnings = append(s.Warnings, "Network counters unavailable: "+err.Error())
		return
	}
	for _, c := range counters {
		if active[c.Name] {
			s.Network.SentBytes += c.BytesSent
			s.Network.RecvBytes += c.BytesRecv
		}
	}
}

func virtualInterface(name string) bool {
	name = strings.ToLower(name)
	for _, prefix := range []string{"tailscale", "tun", "tap", "utun", "wg", "docker", "veth", "virbr", "br-", "awdl", "llw", "p2p"} {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}

// collectIPs deliberately includes overlay addresses such as Tailscale even
// though virtual interfaces are excluded from traffic totals.
func collectIPs() ([]string, error) {
	result := []string{}
	interfaces, err := stdnet.Interfaces()
	if err != nil {
		return result, err
	}
	seen := map[netip.Addr]bool{}
	var lastErr error
	for _, iface := range interfaces {
		if iface.Flags&stdnet.FlagUp == 0 || iface.Flags&stdnet.FlagLoopback != 0 {
			continue
		}
		addresses, err := iface.Addrs()
		if err != nil {
			lastErr = err
			continue
		}
		for _, address := range addresses {
			prefix, err := netip.ParsePrefix(address.String())
			if err != nil {
				continue
			}
			ip := prefix.Addr().Unmap()
			if !ip.IsGlobalUnicast() || ip.IsLoopback() || ip.IsLinkLocalUnicast() || seen[ip] {
				continue
			}
			seen[ip] = true
			result = append(result, ip.String())
		}
	}
	sort.Slice(result, func(i, j int) bool {
		a, b := netip.MustParseAddr(result[i]), netip.MustParseAddr(result[j])
		if a.Is4() != b.Is4() {
			return a.Is4()
		}
		return a.Less(b)
	})
	return result, lastErr
}
