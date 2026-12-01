package collector

import (
	"context"
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"labhub/internal/model"
)

func collectNVIDIA(ctx context.Context) ([]model.GPU, error) {
	result := []model.GPU{}
	path, err := exec.LookPath("nvidia-smi")
	if err != nil {
		return result, errors.New("nvidia-smi not installed or not on PATH")
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	data, err := exec.CommandContext(ctx, path, "--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu", "--format=csv,noheader,nounits").Output()
	if err != nil {
		return result, fmt.Errorf("query failed: %w", err)
	}
	return parseNVIDIA(string(data))
}

// NVIDIA can emit N/A or [Not Supported] for optional fields. Keep supported
// fields and return a warning rather than converting missing values to zero.
func parseNVIDIA(data string) ([]model.GPU, error) {
	result := []model.GPU{}
	var problems []string
	r := csv.NewReader(strings.NewReader(data))
	r.TrimLeadingSpace = true
	r.FieldsPerRecord = -1
	for row := 1; ; row++ {
		fields, err := r.Read()
		if err == io.EOF {
			break
		}
		if err != nil {
			problems = append(problems, fmt.Sprintf("row %d: invalid CSV", row))
			continue
		}
		if len(fields) != 5 || strings.TrimSpace(fields[0]) == "" {
			problems = append(problems, fmt.Sprintf("row %d: expected 5 fields", row))
			continue
		}
		gpu := model.GPU{Name: strings.TrimSpace(fields[0]), MemoryKind: "dedicated"}
		gpu.UtilizationPercent = optionalNumber(fields[1], 0, 100)
		gpu.TemperatureC = optionalNumber(fields[4], -50, 200)
		used, total := optionalNumber(fields[2], 0, 1<<40), optionalNumber(fields[3], 0, 1<<40)
		if used != nil && total != nil && *used <= *total && *total > 0 {
			gpu.MemoryUsed = uint64(*used * 1024 * 1024)
			gpu.MemoryTotal = uint64(*total * 1024 * 1024)
			gpu.MemoryUsedKnown = true
		} else {
			problems = append(problems, gpu.Name+": GPU memory unavailable")
		}
		if gpu.UtilizationPercent == nil {
			problems = append(problems, gpu.Name+": GPU utilization unavailable")
		}
		if gpu.TemperatureC == nil {
			problems = append(problems, gpu.Name+": GPU temperature unavailable")
		}
		result = append(result, gpu)
	}
	if len(result) == 0 && len(problems) == 0 {
		return result, errors.New("no NVIDIA GPUs detected")
	}
	if len(problems) > 0 {
		return result, errors.New(strings.Join(problems, "; "))
	}
	return result, nil
}

func optionalNumber(value string, min, max float64) *float64 {
	n, err := strconv.ParseFloat(strings.TrimSpace(value), 64)
	if err != nil || !finite(n) || n < min || n > max {
		return nil
	}
	return &n
}
