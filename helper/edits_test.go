package main

import (
	"testing"

	"github.com/1password/onepassword-sdk-go"
)

func text(value string) *string { return &value }

func TestPlainFieldsAreEditedOnlyAsAgreed(t *testing.T) {
	item := sample()
	agreed := edit{Title: "Shop", Website: "https://shop.example.com", Fields: []fieldEdit{{"Username", "you", text("me")}, {"Plan", "basic", nil}}}
	if err := applyEdit(&item, agreed); err != nil {
		t.Fatal(err)
	}
	if valueOf(item, "username") != "you" || item.Title != "Shop" || len(item.Fields) != 4 || item.Fields[3].Value != "basic" {
		t.Errorf("not as agreed: %+v", item)
	}
	if len(item.Websites) != 1 || item.Websites[0].AutofillBehavior != onepassword.AutofillBehaviorExactDomain {
		t.Errorf("website: %+v", item.Websites)
	}
	for _, stale := range []fieldEdit{{"username", "x", text("me")}, {"username", "x", nil}, {"Region", "x", text("eu")}} {
		if applyEdit(&item, edit{Fields: []fieldEdit{stale}}) == nil {
			t.Errorf("made an edit the person did not see: %+v", stale)
		}
	}
}

func TestSecretsAndNotesAreNotEdited(t *testing.T) {
	item := sample()
	for _, name := range []string{"password", "api key", "k1", "notes", "notesPlain"} {
		if _, err := fieldToEdit(item, name); err == nil {
			t.Errorf("would edit %s", name)
		}
	}
	item.Category = onepassword.ItemCategoryAPICredentials
	if applyEdit(&item, edit{Website: "https://example.com"}) == nil {
		t.Error("added a website where 1Password has none")
	}
	item.Fields = append(item.Fields, onepassword.ItemField{ID: "x", FieldType: onepassword.ItemFieldTypeUnsupported})
	if applyEdit(&item, edit{Title: "x"}) == nil {
		t.Error("changed an item that could lose a field")
	}
}
