// Package tailscale reads the official local client's node inventory.
package tailscale

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"os/exec"
	"runtime"
	"slices"
	"sort"
	"strings"
	"time"
)

const Port = 7332
const MetricsPath = "/api/metrics"

var ipv4 = netip.MustParsePrefix("100.64.0.0/10")
var ipv6 = netip.MustParsePrefix("fd7a:115c:a1e0::/48")

func IsOverlayIP(ip netip.Addr) bool {
	return ip.Zone() == "" && (ipv4.Contains(ip.Unmap()) || ipv6.Contains(ip))
}

type Device struct {
	ID     string   `json:"id"`
	Name   string   `json:"name"`
	OS     string   `json:"os"`
	IPs    []string `json:"ips"`
	Self   bool     `json:"self"`
	Online bool     `json:"online"`
}

type peer struct {
	ID, DNSName, HostName, OS string
	TailscaleIPs              []netip.Addr
	Online, ShareeNode        bool
	InNetworkMap              *bool
}

// Discover invokes the CLI installed with the user's existing Tailscale client.
func Discover(ctx context.Context) ([]Device, error) {
	cli, err := exec.LookPath("tailscale")
	if err != nil && runtime.GOOS == "darwin" {
		cli, err = exec.LookPath("/Applications/Tailscale.app/Contents/MacOS/Tailscale")
	}
	if err != nil {
		return nil, errors.New("未找到 Tailscale 客户端，请安装并登录官方客户端")
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, cli, "status", "--json")
	if runtime.GOOS == "darwin" {
		// The macOS app binary also launches its GUI. Without a terminal
		// (e.g. a LaunchAgent), select its CLI explicitly for this command.
		cmd.Env = append(cmd.Environ(), "TAILSCALE_BE_CLI=true")
	}
	output, err := cmd.Output()
	if err != nil {
		return nil, errors.New("无法读取 Tailscale 状态，请检查本机客户端是否已启动并登录")
	}
	return parseStatus(output)
}

func parseStatus(data []byte) ([]Device, error) {
	var status struct {
		BackendState string
		Self         peer
		Peer         map[string]peer
	}
	if err := json.Unmarshal(data, &status); err != nil {
		return nil, errors.New("Tailscale 客户端返回了无效的设备列表")
	}
	if status.BackendState != "Running" {
		return nil, fmt.Errorf("Tailscale 尚未连接（%s），请在官方客户端登录并连接", status.BackendState)
	}
	if status.Self.ID == "" {
		return nil, errors.New("Tailscale 未提供本机节点 ID")
	}
	devices := make([]Device, 0, len(status.Peer)+1)
	seen := make(map[string]bool)
	add := func(p peer, self bool) {
		if p.ID == "" || seen[p.ID] || (!self && (p.ShareeNode || (p.InNetworkMap != nil && !*p.InNetworkMap))) {
			return
		}
		seen[p.ID] = true
		name := strings.SplitN(strings.TrimSuffix(p.DNSName, "."), ".", 2)[0]
		if name == "" {
			name = p.HostName
		}
		if name == "" {
			name = p.ID
		}
		addrs := make([]netip.Addr, 0, len(p.TailscaleIPs))
		for _, ip := range p.TailscaleIPs {
			if IsOverlayIP(ip) {
				addrs = append(addrs, ip.Unmap())
			}
		}
		slices.SortFunc(addrs, netip.Addr.Compare)
		ips := []string{}
		for _, ip := range slices.Compact(addrs) {
			ips = append(ips, ip.String())
		}
		devices = append(devices, Device{ID: p.ID, Name: name, OS: p.OS, IPs: ips, Self: self, Online: p.Online})
	}
	add(status.Self, true)
	for _, p := range status.Peer {
		add(p, false)
	}
	sort.Slice(devices, func(i, j int) bool { return devices[i].ID < devices[j].ID })
	return devices, nil
}
