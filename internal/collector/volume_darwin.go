package collector

import (
	"bytes"
	"sync"

	"github.com/ebitengine/purego"

	"labhub/internal/model"
)

// APFS can reclaim space for user data. macOS reports that capacity separately
// from the unallocated blocks returned by statfs.
type volumeAPI struct {
	fileURL      func(uintptr, string, int, bool) uintptr
	copyProperty func(uintptr, uintptr, *uintptr, uintptr) bool
	numberValue  func(uintptr, int, *int64) bool
	stringValue  func(uintptr, []byte, int, uint32) bool
	release      func(uintptr)
	typeID       func(uintptr) uintptr
	numberType   uintptr
	stringType   uintptr
	totalKey     uintptr
	availableKey uintptr
	nameKey      uintptr
}

var loadVolumeAPI = sync.OnceValue(func() *volumeAPI {
	lib, err := purego.Dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", purego.RTLD_LAZY|purego.RTLD_LOCAL)
	if err != nil {
		return nil
	}
	api := new(volumeAPI)
	purego.RegisterLibFunc(&api.fileURL, lib, "CFURLCreateFromFileSystemRepresentation")
	purego.RegisterLibFunc(&api.copyProperty, lib, "CFURLCopyResourcePropertyForKey")
	purego.RegisterLibFunc(&api.numberValue, lib, "CFNumberGetValue")
	purego.RegisterLibFunc(&api.stringValue, lib, "CFStringGetCString")
	purego.RegisterLibFunc(&api.release, lib, "CFRelease")
	purego.RegisterLibFunc(&api.typeID, lib, "CFGetTypeID")
	var numberTypeID, stringTypeID func() uintptr
	purego.RegisterLibFunc(&numberTypeID, lib, "CFNumberGetTypeID")
	purego.RegisterLibFunc(&stringTypeID, lib, "CFStringGetTypeID")
	api.numberType, api.stringType = numberTypeID(), stringTypeID()

	// Each exported key is a global CFStringRef, so dlsym returns its address.
	var symbol func(uintptr, string) *uintptr
	purego.RegisterLibFunc(&symbol, purego.RTLD_DEFAULT, "dlsym")
	key := func(name string) uintptr {
		if ptr := symbol(lib, name); ptr != nil {
			return *ptr
		}
		return 0
	}
	api.totalKey = key("kCFURLVolumeTotalCapacityKey")
	api.availableKey = key("kCFURLVolumeAvailableCapacityForImportantUsageKey")
	api.nameKey = key("kCFURLVolumeNameKey")
	return api
})

func (api *volumeAPI) property(url, key, expectedType uintptr) uintptr {
	var value uintptr
	if key == 0 || !api.copyProperty(url, key, &value, 0) || value == 0 {
		return 0
	}
	if api.typeID(value) != expectedType {
		api.release(value)
		return 0
	}
	return value
}

func (api *volumeAPI) capacity(url, key uintptr) int64 {
	ref := api.property(url, key, api.numberType)
	if ref == 0 {
		return -1
	}
	defer api.release(ref)
	const cfNumberSInt64Type = 4
	var value int64
	if !api.numberValue(ref, cfNumberSInt64Type, &value) {
		return -1
	}
	return value
}

func applyVolumeCapacity(d *model.Disk) {
	if d.Filesystem != "apfs" {
		return
	}
	api := loadVolumeAPI()
	if api == nil {
		return
	}
	url := api.fileURL(0, d.Path, len(d.Path), true)
	if url == 0 {
		return
	}
	defer api.release(url)
	if name := api.property(url, api.nameKey, api.stringType); name != 0 {
		defer api.release(name)
		const cfStringEncodingUTF8 = 0x08000100
		var buf [1024]byte
		if api.stringValue(name, buf[:], len(buf), cfStringEncodingUTF8) {
			d.VolumeName = string(bytes.TrimRight(buf[:], "\x00"))
		}
	}
	setAvailableCapacity(d, api.capacity(url, api.totalKey), api.capacity(url, api.availableKey))
}

func setAvailableCapacity(d *model.Disk, total, available int64) {
	if total <= 0 || available < 0 || available > total {
		return // The existing filesystem sample is still usable.
	}
	d.Total = uint64(total)
	d.Free = uint64(available)
	d.Used = d.Total - d.Free
	d.Percent = float64(d.Used) / float64(d.Total) * 100
}
