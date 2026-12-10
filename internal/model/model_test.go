package model

import (
	"encoding/json"
	"testing"
)

func TestReminderMetadataWireRoundTrip(t *testing.T) {
	for _, input := range []string{
		`{"uid":"1","summary":"Task","status":"needs_action"}`,
		`{"uid":"1","summary":"Task","status":"needs_action","priority":0,"url":""}`,
		`{"uid":"1","summary":"Task","status":"needs_action","priority":3,"url":"https://example.com/issue"}`,
	} {
		var first, second Item
		if err := json.Unmarshal([]byte(input), &first); err != nil {
			t.Fatal(err)
		}
		encoded, err := json.Marshal(first)
		if err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(encoded, &second); err != nil {
			t.Fatal(err)
		}
		if (first.Priority == nil) != (second.Priority == nil) || (first.URL == nil) != (second.URL == nil) {
			t.Fatalf("metadata presence changed after round trip: %s", encoded)
		}
		if first.Priority != nil && *first.Priority != *second.Priority {
			t.Fatalf("priority changed: %s", encoded)
		}
		if first.URL != nil && *first.URL != *second.URL {
			t.Fatalf("URL changed: %s", encoded)
		}
	}
}
