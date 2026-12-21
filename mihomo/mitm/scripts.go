package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	script "mihomo-hmos/core/bridge/script"
)

// Script manifests are exported by the ArkTS layer before the proxy starts:
//
//	scripts/manifest.json
//	{"scripts":[{"name":"rewrite","phase":"request","requiresBody":true,"code":"..."}]}
//
// Keeping the code inline (instead of separate files) makes the snapshot
// atomic: the app writes one file and the proxy never sees a half export.
const (
	maxHookScripts   = 32
	maxHookScriptLen = 16 * 1024
)

type manifestScript struct {
	Name         string `json:"name"`
	Phase        string `json:"phase"`
	Code         string `json:"code"`
	RequiresBody bool   `json:"requiresBody"`
	// Argument carries the module's [Argument] values for this script; the
	// engine exposes them to the script as $argument.
	Argument map[string]string `json:"argument,omitempty"`
}

type compiledHook struct {
	name         string
	code         string
	requiresBody bool
	argument     map[string]string
}

// manifestMap is one Map Local entry: a URL regex answered with a local body.
// Headers are "Name: value" lines so the ArkTS side does not have to build a
// dynamic JSON object (ArkTS forbids index signatures).
type manifestMap struct {
	Pattern string `json:"pattern"`
	Status  int    `json:"status"`
	// Headers is the simple "Name: value" form; HeadersJSON carries a legacy
	// document's header object verbatim so ArkTS never builds a dynamic object.
	Headers     []string `json:"headers,omitempty"`
	HeadersJSON string   `json:"headersJson,omitempty"`
	Body        string   `json:"body"`
}

// scriptSet is the compiled snapshot for one proxy instance.
type scriptSet struct {
	request        []*compiledHook
	response       []*compiledHook
	rewrites       []*rewriteRule
	blocks         []*blockRule
	maps           []*mapRule
	headerRewrites []*headerRewriteRule
	bodyRewrites   []*bodyRewriteRule
}

// loadScripts reads dir/manifest.json. A missing directory or manifest means
// "no hooks" rather than an error, so enabling MITM without scripts stays cheap.
func loadScripts(dir string) (*scriptSet, error) {
	set := &scriptSet{}
	if strings.TrimSpace(dir) == "" {
		return set, nil
	}
	data, err := os.ReadFile(filepath.Join(dir, "manifest.json"))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return set, nil
		}
		return nil, fmt.Errorf("read script manifest: %w", err)
	}
	var manifest struct {
		Scripts        []manifestScript        `json:"scripts"`
		Rewrites       []string                `json:"rewrites"`
		Blocks         []string                `json:"blocks"`
		Maps           []manifestMap           `json:"maps"`
		HeaderRewrites []manifestHeaderRewrite `json:"headerRewrites"`
		BodyRewrites   []manifestBodyRewrite   `json:"bodyRewrites"`
	}
	if err := json.Unmarshal(data, &manifest); err != nil {
		return nil, fmt.Errorf("parse script manifest: %w", err)
	}
	if len(manifest.Scripts) > maxHookScripts {
		return nil, fmt.Errorf("too many hook scripts: %d (max %d)", len(manifest.Scripts), maxHookScripts)
	}
	for _, entry := range manifest.Scripts {
		if strings.TrimSpace(entry.Code) == "" {
			return nil, fmt.Errorf("hook script %q has empty code", entry.Name)
		}
		if len(entry.Code) > maxHookScriptLen {
			return nil, fmt.Errorf("hook script %q is too large: %d bytes (max %d)", entry.Name, len(entry.Code), maxHookScriptLen)
		}
		if err := script.ValidateArgument(entry.Argument); err != nil {
			return nil, fmt.Errorf("hook script %q: %w", entry.Name, err)
		}
		var argument map[string]string
		if len(entry.Argument) > 0 {
			argument = make(map[string]string, len(entry.Argument))
			for k, v := range entry.Argument {
				argument[k] = v
			}
		}
		hook := &compiledHook{name: entry.Name, code: entry.Code, requiresBody: entry.RequiresBody, argument: argument}
		switch strings.ToLower(strings.TrimSpace(entry.Phase)) {
		case "request":
			set.request = append(set.request, hook)
		case "response":
			set.response = append(set.response, hook)
		default:
			return nil, fmt.Errorf("hook script %q has unknown phase %q", entry.Name, entry.Phase)
		}
	}
	rewrites, err := loadRewrites(manifest.Rewrites)
	if err != nil {
		return nil, fmt.Errorf("rewrite manifest: %w", err)
	}
	set.rewrites = rewrites
	blocks, err := loadBlocks(manifest.Blocks)
	if err != nil {
		return nil, fmt.Errorf("block manifest: %w", err)
	}
	set.blocks = blocks
	maps, err := loadMaps(manifest.Maps)
	if err != nil {
		return nil, fmt.Errorf("map manifest: %w", err)
	}
	set.maps = maps
	headerRewrites, err := loadHeaderRewrites(manifest.HeaderRewrites)
	if err != nil {
		return nil, fmt.Errorf("header rewrite manifest: %w", err)
	}
	set.headerRewrites = headerRewrites
	bodyRewrites, err := loadBodyRewrites(manifest.BodyRewrites)
	if err != nil {
		return nil, fmt.Errorf("body rewrite manifest: %w", err)
	}
	set.bodyRewrites = bodyRewrites
	return set, nil
}

func (s *scriptSet) HasRequest() bool  { return s != nil && len(s.request) > 0 }
func (s *scriptSet) HasResponse() bool { return s != nil && len(s.response) > 0 }

// NeedsRequestBody reports whether any request hook opted into requires-body.
func (s *scriptSet) NeedsRequestBody() bool {
	if s == nil {
		return false
	}
	for _, hook := range s.request {
		if hook.requiresBody {
			return true
		}
	}
	return false
}

// Names lists the compiled hooks for status/log lines.
func (s *scriptSet) Names() []string {
	if s == nil {
		return nil
	}
	names := make([]string, 0, len(s.request)+len(s.response))
	for _, hook := range s.request {
		names = append(names, "request:"+hook.name)
	}
	for _, hook := range s.response {
		names = append(names, "response:"+hook.name)
	}
	sort.Strings(names)
	return names
}
