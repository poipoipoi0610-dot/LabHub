package hub

import (
	"maps"
	"net/http"
	"strings"
	"unicode"
	"unicode/utf8"

	"labhub/internal/config"
	"labhub/internal/model"
)

func (s *Server) canManage(r *http.Request, allowManagement bool) bool {
	return allowManagement && !s.demo && localManagement(r)
}

// deviceName resolves an alias without modifying snapshots or discovery records.
// Callers hold the server mutex while accessing the aliases map.
func (s *Server) deviceName(id, source string) model.DeviceName {
	if source == "" {
		source = id
	}
	name := model.DeviceName{Name: source, SourceName: source, CustomName: s.names[id]}
	if name.CustomName != "" {
		name.Name = name.CustomName
	}
	return name
}

func (s *Server) monitoredName(id string, peers []config.Peer) (model.DeviceName, bool) {
	if nodeID, ok := strings.CutPrefix(id, "ts:"); ok {
		if rec := s.tail.selected[nodeID]; rec != nil {
			return s.deviceName(id, rec.Node.Name), true
		}
	} else {
		for _, p := range peers {
			if p.ID == id {
				return s.deviceName(id, p.Name), true
			}
		}
	}
	return model.DeviceName{}, false
}

func invalidNameRune(r rune) bool {
	return unicode.IsControl(r) || r == '\u2028' || r == '\u2029'
}

func (s *Server) renameDevice(w http.ResponseWriter, r *http.Request, allowManagement bool) {
	cfg, err := s.configuration()
	if err != nil {
		failure(w, http.StatusServiceUnavailable, "configuration unavailable")
		return
	}
	if !s.viewer(r, cfg) {
		failure(w, http.StatusUnauthorized, "viewer authentication required")
		return
	}
	if !s.canManage(r, allowManagement) {
		failure(w, http.StatusForbidden, "只能在 Hub 本机修改设备名称")
		return
	}
	var body struct {
		Name         *string `json:"name"`
		PreviousName *string `json:"previous_name"`
	}
	if decode(w, r, &body) != nil || body.Name == nil || body.PreviousName == nil {
		failure(w, http.StatusBadRequest, "name and previous_name must be strings")
		return
	}
	name := strings.TrimSpace(*body.Name)
	if utf8.RuneCountInString(name) > 64 || strings.IndexFunc(*body.Name, invalidNameRune) >= 0 {
		failure(w, http.StatusBadRequest, "设备名称最多 64 个字符，且不能包含换行或控制字符")
		return
	}

	id := r.PathValue("id")
	s.mu.Lock()
	defer s.mu.Unlock()
	current, ok := s.monitoredName(id, cfg.Peers)
	if !ok {
		failure(w, http.StatusNotFound, "该设备已不在监控列表中")
		return
	}
	if current.CustomName != name {
		if current.CustomName != *body.PreviousName {
			failure(w, http.StatusConflict, "设备名称已在其他窗口修改，请刷新后重试")
			return
		}
		next := maps.Clone(s.names)
		if name == "" {
			delete(next, id)
		} else {
			next[id] = name
		}
		if s.cfg.StatePath != "" {
			if err := config.WriteAtomic(s.cfg.StatePath+".names.json", next); err != nil {
				failure(w, http.StatusInternalServerError, "无法保存设备名称")
				return
			}
		}
		s.names = next
	}
	reply(w, http.StatusOK, struct {
		ID string `json:"id"`
		model.DeviceName
	}{id, s.deviceName(id, current.SourceName)})
}
