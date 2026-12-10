package reminderstore

import (
	"context"
	"testing"

	"github.com/pdfowler/fruit-forwarder/internal/config"
	"github.com/pdfowler/fruit-forwarder/internal/model"
)

func TestUpdatePatchPreservesOmittedFieldsAndClearsExplicitValues(t *testing.T) {
	store := NewWithRunner(&config.Config{Lists: []config.List{{ID: "allowed", Name: "Tasks"}}}, &patchRunner{})
	item, err := store.UpdatePatch(context.Background(), "allowed", model.ItemPatch{
		UID: "item", Summary: "Renamed", Status: "needs_action",
	})
	if err != nil {
		t.Fatal(err)
	}
	if item.Description != "preserved" || item.Due != "2026-01-01" {
		t.Fatalf("omitted fields were not preserved: %#v", item)
	}
	if item.Priority == nil || *item.Priority != 3 || item.URL == nil || *item.URL != "https://example.com/task" {
		t.Fatalf("omitted priority or URL was not preserved: %#v", item)
	}
	empty := ""
	zero := 0
	item, err = store.UpdatePatch(context.Background(), "allowed", model.ItemPatch{
		UID: "item", Summary: "Renamed", Status: "needs_action", Description: &empty, Due: &empty, Priority: &zero, URL: &empty,
	})
	if err != nil {
		t.Fatal(err)
	}
	if item.Description != "" || item.Due != "" {
		t.Fatalf("explicit clears were not preserved: %#v", item)
	}
	if item.Priority == nil || *item.Priority != 0 || item.URL == nil || *item.URL != "" {
		t.Fatalf("explicit priority or URL clear was lost: %#v", item)
	}
}

func TestPriorityValidation(t *testing.T) {
	for _, priority := range []int{-1, 10} {
		if err := validateItem(model.Item{Summary: "Task", Priority: &priority}, false, true); err == nil {
			t.Fatalf("accepted invalid priority %d", priority)
		}
	}
	for _, priority := range []int{0, 1, 9} {
		if err := validateItem(model.Item{Summary: "Task", Priority: &priority}, false, true); err != nil {
			t.Fatalf("rejected priority %d: %v", priority, err)
		}
	}
}

type patchRunner struct{}

func (*patchRunner) Run(_ context.Context, input request) (response, error) {
	switch input.Action {
	case "snapshot":
		priority, url := 3, "https://example.com/task"
		return response{Lists: []model.List{{ID: "allowed", Name: "Tasks", Items: []model.Item{{
			UID: "item", Summary: "Original", Status: "needs_action", Description: "preserved", Due: "2026-01-01", Priority: &priority, URL: &url,
		}}}}}, nil
	case "update":
		return response{Item: &input.Item}, nil
	default:
		return response{}, nil
	}
}
