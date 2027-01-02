package main

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/1password/onepassword-sdk-go"
)

// edit changes what is not secret. Empty parts stay as they are.
type edit struct {
	Title   string      `json:"title"`
	Website string      `json:"website"`
	Fields  []fieldEdit `json:"fields"`
}

type fieldEdit struct {
	Label string `json:"label"`
	Value string `json:"value"`
	// What the person saw. Nil for a field that is not there yet.
	Was *string `json:"was"`
}

// previewEdit fills in what is there now, or says why the edit cannot be made. Writes nothing.
func (o *onePassword) previewEdit(ctx context.Context, vault, id string, wanted edit) (edit, error) {
	item, err := o.get(ctx, vault, id)
	if err != nil {
		return edit{}, err
	}
	for i := range wanted.Fields {
		found, err := fieldToEdit(item, wanted.Fields[i].Label)
		if err != nil {
			return edit{}, err
		}
		wanted.Fields[i].Was = nil
		if found != nil {
			wanted.Fields[i].Was = &found.Value
		}
	}
	return wanted, applyEdit(&item, wanted)
}

func (o *onePassword) editItem(ctx context.Context, vault, id string, agreed edit) error {
	_, err := o.change(ctx, vault, id, func(item *onepassword.Item) error { return applyEdit(item, agreed) })
	return err
}

func applyEdit(item *onepassword.Item, agreed edit) error {
	if err := refuseIfLossy(*item); err != nil {
		return err
	}
	for _, wanted := range agreed.Fields {
		found, err := fieldToEdit(*item, wanted.Label)
		switch {
		case err != nil:
			return err
		case (found == nil) != (wanted.Was == nil) || (found != nil && found.Value != *wanted.Was):
			return fmt.Errorf("the field %q changed in the meantime", wanted.Label)
		case found == nil:
			addField(item, onepassword.ItemField{Title: wanted.Label, FieldType: onepassword.ItemFieldTypeText, Value: wanted.Value})
		default:
			found.Value = wanted.Value
		}
	}
	if agreed.Title != "" {
		item.Title = agreed.Title
	}
	if agreed.Website != "" {
		if item.Category != onepassword.ItemCategoryLogin && item.Category != onepassword.ItemCategoryPassword {
			return errors.New("only logins and passwords have websites")
		}
		item.Websites = append(item.Websites, onepassword.Website{URL: agreed.Website, Label: "website", AutofillBehavior: onepassword.AutofillBehaviorExactDomain})
	}
	return nil
}

// fieldToEdit points into the item, or is nil when the field would be new. It never gives a secret.
func fieldToEdit(item onepassword.Item, name string) (*onepassword.ItemField, error) {
	if strings.EqualFold(name, "notesPlain") || strings.EqualFold(name, "notes") {
		return nil, errors.New("only the person changes the notes")
	}
	matching := func(matches func(onepassword.ItemField) bool) []int {
		found := []int{}
		for i, field := range item.Fields {
			if matches(field) {
				found = append(found, i)
			}
		}
		return found
	}
	found := matching(func(f onepassword.ItemField) bool { return f.ID == name })
	if len(found) == 0 {
		found = matching(func(f onepassword.ItemField) bool { return strings.EqualFold(f.Title, name) })
	}
	switch {
	case len(found) == 0:
		return nil, nil
	case len(found) > 1:
		return nil, fmt.Errorf("the item has several fields called %q; use the ID at the end of the field's reference", name)
	}
	field := &item.Fields[found[0]]
	editable := []onepassword.ItemFieldType{onepassword.ItemFieldTypeText, onepassword.ItemFieldTypeEmail, onepassword.ItemFieldTypeURL, onepassword.ItemFieldTypePhone}
	if !slices.Contains(editable, field.FieldType) {
		return nil, fmt.Errorf("the field %q holds a secret or something else that is not plain text, so only the person changes it", name)
	}
	return field, nil
}
