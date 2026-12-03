// Copyright 2026, GenieTerm. Apache-2.0.

package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestSettingsSchema(t *testing.T) {
	schema := settingsSchema()
	settings := schema.Definitions["SettingsType"]
	if settings == nil {
		t.Fatal("settings definition is missing")
	}
	if len(settings.Required) != 0 {
		t.Fatalf("settings overrides must allow an empty object, got required fields %v", settings.Required)
	}
	for key, want := range map[string]string{"term:lineheight": "number", "term:ligatures": "boolean"} {
		property, ok := settings.Properties.Get(key)
		if !ok || property.Type != want {
			t.Errorf("%s must have type %s", key, want)
		}
	}
	path := filepath.Join(t.TempDir(), "settings.json")
	if err := writeSchema(schema, path); err != nil {
		t.Fatal(err)
	}
	generated, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	shipped, err := os.ReadFile(filepath.Join("..", "..", WaveSchemaSettingsFileName))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(shipped, generated) {
		t.Fatal("shipped settings schema is stale; run go run ./cmd/generateschema")
	}
}
