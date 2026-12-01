//go:build !darwin

package collector

import "labhub/internal/model"

func applyVolumeCapacity(*model.Disk) {}
