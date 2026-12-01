package collector

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"labhub/internal/model"
)

// AMD's Linux driver exports these counters without a subprocess or root.
// Integrated GPUs without a reported VRAM allocation are omitted. The driver
// can also report a system-memory carveout on APUs, so we do not label it as
// physically dedicated memory without a reliable architecture probe.
func collectAMD() []model.GPU {
	result := []model.GPU{}
	files, _ := filepath.Glob("/sys/class/drm/card[0-9]*/device/mem_info_vram_total")
	seen := map[string]bool{}
	for _, file := range files {
		dir, err := filepath.EvalSymlinks(filepath.Dir(file))
		if err != nil || seen[dir] {
			continue
		}
		seen[dir] = true
		if strings.TrimSpace(readText(filepath.Join(dir, "vendor"))) != "0x1002" {
			continue
		}
		total, err := strconv.ParseUint(strings.TrimSpace(readText(file)), 10, 64)
		if err != nil || total == 0 {
			continue
		}
		name := strings.TrimSpace(readText(filepath.Join(dir, "product_name")))
		if name == "" {
			name = "AMD GPU (" + filepath.Base(filepath.Dir(filepath.Dir(file))) + ")"
		}
		gpu := model.GPU{Name: name, MemoryKind: "unknown", MemoryTotal: total}
		if used, err := strconv.ParseUint(strings.TrimSpace(readText(filepath.Join(dir, "mem_info_vram_used"))), 10, 64); err == nil && used <= total {
			gpu.MemoryUsed = used
			gpu.MemoryUsedKnown = true
		}
		gpu.UtilizationPercent = optionalNumber(readText(filepath.Join(dir, "gpu_busy_percent")), 0, 100)
		temps, _ := filepath.Glob(filepath.Join(dir, "hwmon", "hwmon*", "temp1_input"))
		for _, temp := range temps {
			if milli := optionalNumber(readText(temp), -50000, 200000); milli != nil {
				celsius := *milli / 1000
				gpu.TemperatureC = &celsius
				break
			}
		}
		result = append(result, gpu)
	}
	return result
}

func readText(path string) string {
	data, _ := os.ReadFile(path)
	return string(data)
}
