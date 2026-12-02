package model

import "time"

type Memory struct {
	Total     uint64  `json:"total"`
	Used      uint64  `json:"used"`
	Available uint64  `json:"available"`
	Percent   float64 `json:"percent"`
}

type Disk struct {
	Path       string  `json:"path"`
	VolumeName string  `json:"volume_name,omitempty"`
	Device     string  `json:"device"`
	Filesystem string  `json:"filesystem"`
	Total      uint64  `json:"total"`
	Used       uint64  `json:"used"`
	Free       uint64  `json:"free"`
	Percent    float64 `json:"percent"`
}

type Network struct {
	SentBytes uint64 `json:"sent_bytes"`
	RecvBytes uint64 `json:"recv_bytes"`
}

type GPU struct {
	Name               string   `json:"name"`
	MemoryKind         string   `json:"memory_kind"`
	MemoryUsedKnown    bool     `json:"memory_used_known"`
	UtilizationPercent *float64 `json:"utilization_percent,omitempty"`
	MemoryUsed         uint64   `json:"memory_used"`
	MemoryTotal        uint64   `json:"memory_total"`
	TemperatureC       *float64 `json:"temperature_c,omitempty"`
}

type Temperature struct {
	Sensor  string  `json:"sensor"`
	Celsius float64 `json:"celsius"`
}

type Snapshot struct {
	ID            string        `json:"id"`
	Name          string        `json:"name"`
	OS            string        `json:"os"`
	Arch          string        `json:"arch"`
	Hostname      string        `json:"hostname"`
	IPs           []string      `json:"ips"`
	Timestamp     time.Time     `json:"timestamp"`
	UptimeSeconds uint64        `json:"uptime_seconds"`
	CPUPercent    float64       `json:"cpu_percent"`
	Memory        Memory        `json:"memory"`
	Disks         []Disk        `json:"disks"`
	Network       Network       `json:"network"`
	GPUs          []GPU         `json:"gpus"`
	Temperatures  []Temperature `json:"temperatures"`
	Warnings      []string      `json:"warnings"`
}

type HistoryPoint struct {
	Timestamp     time.Time `json:"timestamp"`
	CPUPercent    float64   `json:"cpu_percent"`
	MemoryPercent float64   `json:"memory_percent"`
	DiskPercent   float64   `json:"disk_percent"`
}

type Alert struct {
	Level    string `json:"level"`
	Code     string `json:"code"`
	Resource string `json:"resource,omitempty"`
	Message  string `json:"message"`
}

type DeviceName struct {
	Name       string `json:"name"`
	SourceName string `json:"source_name"`
	CustomName string `json:"custom_name"`
}

type Device struct {
	DeviceName
	ID       string         `json:"id"`
	OS       string         `json:"os,omitempty"`
	IPs      []string       `json:"ips,omitempty"`
	Status   string         `json:"status"`
	LastSeen *time.Time     `json:"last_seen"`
	Snapshot *Snapshot      `json:"snapshot"`
	History  []HistoryPoint `json:"history"`
	Alerts   []Alert        `json:"alerts"`
}

type DevicesResponse struct {
	CanRename           bool      `json:"can_rename"`
	Devices             []Device  `json:"devices"`
	ServerTime          time.Time `json:"server_time"`
	Demo                bool      `json:"demo"`
	Version             string    `json:"version"`
	PollIntervalSeconds int       `json:"poll_interval_seconds"`
	StaleAfterSeconds   int       `json:"stale_after_seconds"`
}
