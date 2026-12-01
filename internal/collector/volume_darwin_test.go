package collector

import (
	"math"
	"testing"

	"github.com/shirou/gopsutil/v4/disk"

	"labhub/internal/model"
)

func TestAvailableCapacityIncludesReclaimableSpace(t *testing.T) {
	raw := model.Disk{Total: 494_332_366_848, Free: 317_322_317_824}
	updated := raw
	setAvailableCapacity(&updated, int64(raw.Total), 333_258_019_038)
	if updated.Free != 333_258_019_038 || updated.Used != 161_074_347_810 || math.Round(updated.Percent) != 33 {
		t.Fatalf("inconsistent display metrics: %+v", updated)
	}
	setAvailableCapacity(&updated, int64(raw.Total), 0)
	if updated.Free != 0 || updated.Used != raw.Total || updated.Percent != 100 {
		t.Fatalf("full volume: %+v", updated)
	}
	for _, pair := range [][2]int64{{0, 0}, {100, -1}, {100, 101}} {
		updated = raw
		setAvailableCapacity(&updated, pair[0], pair[1])
		if updated != raw {
			t.Fatalf("invalid system measurement %v replaced fallback: %+v", pair, updated)
		}
	}
}

func TestNativeAPFSVolumeProperties(t *testing.T) {
	path := t.TempDir()
	u, err := disk.Usage(path)
	if err != nil {
		t.Fatal(err)
	}
	if u.Fstype != "apfs" {
		t.Skip("requires a local APFS volume")
	}
	d := model.Disk{Path: path, Filesystem: u.Fstype}
	applyVolumeCapacity(&d)
	if d.VolumeName == "" || d.Total == 0 || d.Free > d.Total || d.Used != d.Total-d.Free {
		t.Fatalf("expected native volume properties, got %+v", d)
	}
}
