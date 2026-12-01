package collector

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/shirou/gopsutil/v4/disk"
)

func TestNVIDIAParsesMultipleGPUsAndQuotedNames(t *testing.T) {
	gpus, err := parseNVIDIA("NVIDIA RTX 4090, 42, 1024, 24564, 61\n\"NVIDIA, A100\", 0, 0, 40960, 29\n")
	if err != nil {
		t.Fatal(err)
	}
	if len(gpus) != 2 || gpus[1].Name != "NVIDIA, A100" || gpus[0].MemoryUsed != 1024*1024*1024 || *gpus[0].UtilizationPercent != 42 || !gpus[0].MemoryUsedKnown || gpus[0].MemoryKind != "dedicated" {
		t.Fatalf("unexpected GPUs: %+v", gpus)
	}
}

func TestNVIDIADoesNotFabricateUnsupportedValues(t *testing.T) {
	gpus, err := parseNVIDIA("NVIDIA A100, N/A, [Not Supported], 40960, NaN\nwrong, columns\nNVIDIA RTX 3090, 21, 100, 24576, 40\n")
	if err == nil {
		t.Fatal("expected capability warning")
	}
	if len(gpus) != 2 || gpus[0].UtilizationPercent != nil || gpus[0].TemperatureC != nil || gpus[0].MemoryTotal != 0 || gpus[0].MemoryUsedKnown || *gpus[1].UtilizationPercent != 21 {
		t.Fatalf("missing metrics were fabricated or valid row lost: %+v", gpus)
	}
}

func TestStoragePartitionFiltersHelpersAndReadOnlyVolumes(t *testing.T) {
	cases := []struct {
		os, path, fs string
		opts         []string
		want         bool
	}{
		{"linux", "/", "overlay", []string{"rw"}, true},
		{"linux", "/var/lib/docker/overlay2/merged", "overlay", []string{"rw"}, false},
		{"linux", "/run", "tmpfs", []string{"rw"}, false},
		{"linux", "/data", "ext4", []string{"rw", "relatime"}, true},
		{"linux", "/snap/app", "squashfs", []string{"ro"}, false},
		{"darwin", "/", "apfs", []string{"ro"}, false},
		{"darwin", "/System/Volumes/Data", "apfs", []string{"rw", "nobrowse"}, true},
		{"darwin", "/System/Volumes/Preboot", "apfs", []string{"rw"}, false},
		{"darwin", "/Volumes/Recovery", "apfs", []string{"rw", "nobrowse"}, false},
		{"darwin", "/Volumes/Recovery", "exfat", []string{"rw"}, true},
		{"darwin", "/Volumes/External", "exfat", []string{"rw"}, true},
		{"windows", "C:\\", "NTFS", []string{"rw"}, true},
	}
	for _, tc := range cases {
		t.Run(tc.os+tc.path, func(t *testing.T) {
			p := disk.PartitionStat{Mountpoint: tc.path, Fstype: tc.fs, Opts: tc.opts}
			if got := storagePartition(p, tc.os); got != tc.want {
				t.Errorf("got %v, want %v", got, tc.want)
			}
		})
	}
}

func TestCollectHonorsCancellation(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	start := time.Now()
	_, err := Collect(ctx, "test", "Test")
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("got %v, want context.DeadlineExceeded", err)
	}
	if time.Since(start) > 150*time.Millisecond {
		t.Fatal("CPU sampling ignored context deadline")
	}
}
