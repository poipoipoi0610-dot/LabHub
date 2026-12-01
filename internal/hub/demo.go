package hub

import (
	"labhub/internal/model"
	"math"
	"time"
)

func demoDevices(now time.Time, includeHistory bool) []model.Device {
	gb := uint64(1 << 30)
	type spec struct {
		id, name, os, arch, ip string
		ram, disk, free        uint64
		cpu, mem               float64
		gpu                    string
		vram, used             uint64
		offline                bool
	}
	specs := []spec{
		{"macbook", "MacBook Pro", "darwin", "arm64", "100.73.12.8", 36, 1024, 381, 18, 46, "Apple M3 Pro", 36, 0, false},
		{"workstation", "深度学习工作站", "windows", "amd64", "100.96.28.16", 64, 2048, 112, 74, 71, "NVIDIA RTX 4090", 24, 21, false},
		{"ubuntu", "Ubuntu 训练服务器", "linux", "amd64", "100.82.7.21", 128, 4096, 2640, 62, 58, "NVIDIA RTX 3090", 24, 16, false},
		{"nas", "家庭 NAS", "linux", "amd64", "100.110.5.3", 16, 8192, 5300, 8, 24, "", 0, 0, true},
	}
	out := []model.Device{}
	for index, x := range specs {
		seen := now
		if x.offline {
			seen = now.Add(-37 * time.Minute)
		}
		path := "/"
		if x.os == "windows" {
			path = "C:\\"
		}
		if x.os == "darwin" {
			path = "/System/Volumes/Data"
		}
		cpu := math.Max(0, x.cpu+math.Sin(float64(now.Unix())/15+float64(index))*3)
		p := model.Snapshot{ID: x.id, Name: x.name, OS: x.os, Arch: x.arch, Hostname: x.id, IPs: []string{x.ip}, Timestamp: seen, UptimeSeconds: 284920, CPUPercent: cpu, Memory: model.Memory{Total: x.ram * gb, Used: uint64(float64(x.ram*gb) * x.mem / 100), Available: uint64(float64(x.ram*gb) * (1 - x.mem/100)), Percent: x.mem}, Disks: []model.Disk{{Path: path, Device: "system", Filesystem: "APFS / NTFS / ext4", Total: x.disk * gb, Used: (x.disk - x.free) * gb, Free: x.free * gb, Percent: float64(x.disk-x.free) / float64(x.disk) * 100}}, GPUs: []model.GPU{}, Temperatures: []model.Temperature{}, Warnings: []string{}}
		if x.gpu != "" {
			g := model.GPU{Name: x.gpu, MemoryKind: "dedicated", MemoryTotal: x.vram * gb, MemoryUsed: x.used * gb, MemoryUsedKnown: true}
			if x.os == "darwin" {
				g.MemoryKind = "unified"
				g.MemoryUsedKnown = false
				p.Warnings = append(p.Warnings, "Apple Silicon 使用统一内存，当前不采集 GPU 独占用量")
			}
			p.GPUs = append(p.GPUs, g)
		}
		d := model.Device{ID: x.id, DeviceName: model.DeviceName{Name: x.name, SourceName: x.name}, Status: "online", LastSeen: &seen, Snapshot: &p, History: []model.HistoryPoint{}}
		if x.offline {
			d.Status = "offline"
		}
		if includeHistory {
			for i := 59; i >= 0; i-- {
				d.History = append(d.History, model.HistoryPoint{Timestamp: seen.Add(-time.Duration(i) * time.Minute), CPUPercent: math.Max(1, math.Min(99, x.cpu+math.Sin(float64(i)*.57+float64(index))*12)), MemoryPercent: x.mem + math.Sin(float64(i)*.2)*4, DiskPercent: p.Disks[0].Percent})
			}
		}
		d.Alerts = alerts(d)
		out = append(out, d)
	}
	return out
}
