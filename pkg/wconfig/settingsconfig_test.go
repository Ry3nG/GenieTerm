// Copyright 2026, GenieTerm. Apache-2.0.

package wconfig

import (
	"encoding/json"
	"fmt"
	"sync"
	"testing"

	"github.com/Ry3nG/GenieTerm/pkg/wavebase"
	"github.com/Ry3nG/GenieTerm/pkg/waveobj"
)

func settingsConfigFixture(t *testing.T) {
	t.Helper()
	previous := wavebase.ConfigHome_VarCache
	wavebase.ConfigHome_VarCache = t.TempDir()
	t.Cleanup(func() { wavebase.ConfigHome_VarCache = previous })
}

func TestSetBaseConfigValueConcurrent(t *testing.T) {
	settingsConfigFixture(t)

	for i := 0; i < 30; i++ {
		theme := fmt.Sprintf("theme-%d", i)
		size := float64(12 + (i % 10))
		var wg sync.WaitGroup
		wg.Add(2)
		var errA, errB error
		go func() {
			defer wg.Done()
			errA = SetBaseConfigValue(waveobj.MetaMapType{"term:theme": theme})
		}()
		go func() {
			defer wg.Done()
			errB = SetBaseConfigValue(waveobj.MetaMapType{"term:fontsize": size})
		}()
		wg.Wait()
		if errA != nil || errB != nil {
			t.Fatalf("round %d: errors: %v, %v", i, errA, errB)
		}
		cfg := ReadFullConfig()
		if cfg.Settings.TermTheme != theme || cfg.Settings.TermFontSize != size {
			t.Fatalf("round %d: lost concurrent update: got theme=%q fontsize=%v, want theme=%q fontsize=%v",
				i, cfg.Settings.TermTheme, cfg.Settings.TermFontSize, theme, size)
		}
	}
}

func TestReadFullConfigPreservesFalseBooleans(t *testing.T) {
	settingsConfigFixture(t)

	keys := []string{
		"autoupdate:enabled",
		"autoupdate:installonquit",
		"window:nativetitlebar",
		"conn:wshenabled",
		"term:ligatures",
		"window:confirmclose",
		"window:savelastwindow",
		"term:commandcomposer",
		"editor:minimapenabled",
		"app:rightclickpaste",
	}
	patch := make(waveobj.MetaMapType, len(keys))
	for _, k := range keys {
		patch[k] = false
	}
	if err := SetBaseConfigValue(patch); err != nil {
		t.Fatalf("SetBaseConfigValue failed: %v", err)
	}
	cfg := ReadFullConfig()
	raw, err := json.Marshal(cfg.Settings)
	if err != nil {
		t.Fatalf("json.Marshal failed: %v", err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("json.Unmarshal failed: %v", err)
	}
	for _, k := range keys {
		val, ok := decoded[k]
		if !ok {
			t.Fatalf("key %q was omitted when set to false", k)
		}
		if b, ok := val.(bool); !ok || b {
			t.Fatalf("key %q = %v, want false", k, val)
		}
	}
}
