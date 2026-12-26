package main

import (
	"errors"
	"slices"
	"testing"

	"github.com/1password/onepassword-sdk-go"
)

func sample() onepassword.Item {
	return onepassword.Item{Category: onepassword.ItemCategoryLogin, Fields: []onepassword.ItemField{
		{ID: "username", Title: "username", FieldType: onepassword.ItemFieldTypeText, Value: "me"},
		{ID: "password", Title: "password", FieldType: onepassword.ItemFieldTypeConcealed, Value: "old"},
		{ID: "k1", Title: "API key", FieldType: onepassword.ItemFieldTypeConcealed, Value: "old"},
	}}
}

func TestSecretIsStoredOnlyWhereAgreed(t *testing.T) {
	item := sample()
	if _, err := putSecret(&item, secretField{label: "api KEY", value: "new"}); err == nil {
		t.Error("overwrote a field without consent")
	}
	id, err := putSecret(&item, secretField{label: "api KEY", value: "new", overwrite: true})
	if err != nil || id != "k1" || valueOf(item, "k1") != "new" {
		t.Errorf("did not overwrite: %v %v", id, err)
	}
	id, err = putSecret(&item, secretField{label: "Token", value: "fresh"})
	if err != nil || valueOf(item, id) != "fresh" || len(item.Sections) != 1 {
		t.Errorf("did not add: %v %v", id, err)
	}
	for _, label := range []string{"password", "Username"} {
		if _, err := putSecret(&item, secretField{label: label, value: "new", overwrite: true}); err == nil {
			t.Errorf("changed the %s of a login", label)
		}
	}
}

func TestItemWithUnknownFieldsIsNotChanged(t *testing.T) {
	item := sample()
	item.Fields = append(item.Fields, onepassword.ItemField{ID: "x", FieldType: onepassword.ItemFieldTypeUnsupported})
	if _, err := putSecret(&item, secretField{label: "Token", value: "v"}); err == nil {
		t.Error("stored a secret")
	}
	if _, err := putCode(&item, "otpauth://totp/x?secret=A"); err == nil {
		t.Error("stored a code")
	}
}

func TestOnlyAnUnconfirmedCodeIsReplaced(t *testing.T) {
	item := sample()
	if _, err := putCode(&item, "one"); err != nil {
		t.Fatal(err)
	}
	id, err := putCode(&item, "two")
	if err != nil || len(item.Fields) != 5 || valueOf(item, id) != "two" {
		t.Fatalf("did not replace: %v, %d fields", err, len(item.Fields))
	}
	earlier := find(item, func(f onepassword.ItemField) bool { return f.Title == earlierCode })
	if earlier == nil || earlier.Value != "one" || earlier.FieldType != onepassword.ItemFieldTypeConcealed {
		t.Error("lost the earlier secret, which the site may have accepted")
	}
	// 1Password returns it under a longer ID.
	item.Fields[4].ID = "TOTP_" + id
	savedField(item, id).Title = confirmedCode
	if _, err := putCode(&item, "three"); err == nil {
		t.Error("replaced a working code")
	}
}

func TestAForgottenConnectionIsMadeAgain(t *testing.T) {
	for err, ended := range map[error]bool{
		nil: false, errors.New("invalid client id"): true, &onepassword.DesktopSessionExpiredError{}: true, errors.New("item not found"): false,
	} {
		if hasEnded(err) != ended {
			t.Errorf("%v: %v", err, !ended)
		}
		if err != nil && errors.Is(unsure(err), errUnsure) == ended {
			t.Errorf("%v: wrong about whether it was sent", err)
		}
	}
}

func TestAnAddressInAFieldGivesOnlyItsSite(t *testing.T) {
	field := func(id string, kind onepassword.ItemFieldType, value string) onepassword.ItemField {
		return onepassword.ItemField{ID: id, FieldType: kind, Value: value}
	}
	found := addressesIn([]onepassword.ItemField{
		field("hostname", onepassword.ItemFieldTypeText, "api.example.com"),
		field("f1", onepassword.ItemFieldTypeURL, "https://user:pass@hooks.example.com:8443/T0/secret?token=1#x"),
		field("f2", onepassword.ItemFieldTypeConcealed, "https://hidden.example.com"),
		field("f3", onepassword.ItemFieldTypeText, "https://note.example.com"),
		field("f4", onepassword.ItemFieldTypeURL, ""),
	})
	want := []website{{URL: "https://api.example.com", Fill: "host"}, {URL: "https://hooks.example.com:8443", Fill: "host"}}
	if !slices.Equal(found, want) {
		t.Errorf("%v", found)
	}
}
