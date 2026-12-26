package main

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/1password/onepassword-sdk-go"
)

const (
	createdTag      = "agentic-secret-management"
	unconfirmedTag  = "agentic-secret-management/unconfirmed"
	confirmedCode   = "one-time password"
	unconfirmedCode = "one-time password (unconfirmed)"
	newSection      = "agentic-secret-management"
	earlierCode     = "earlier two-factor secret"
)

func (o *onePassword) get(ctx context.Context, vault, id string) (onepassword.Item, error) {
	return call(ctx, o, func(c *onepassword.Client) (onepassword.Item, error) { return c.Items().Get(ctx, vault, id) })
}

// change reads an item, changes it, writes it and reads it again.
func (o *onePassword) change(ctx context.Context, vault, id string, edit func(*onepassword.Item) error) (onepassword.Item, error) {
	o.writing.Lock()
	defer o.writing.Unlock()
	return call(ctx, o, func(c *onepassword.Client) (onepassword.Item, error) {
		item, err := c.Items().Get(ctx, vault, id)
		if err != nil {
			return item, err
		}
		if err := refuseIfLossy(item); err != nil {
			return item, err
		}
		if err := edit(&item); err != nil {
			return item, err
		}
		if _, err := c.Items().Put(ctx, item); err != nil {
			return item, unsure(err)
		}
		saved, err := c.Items().Get(ctx, vault, id)
		return saved, unsure(err)
	})
}

func unsure(err error) error {
	// An ended session means nothing was sent, and the call is made again.
	if err == nil || hasEnded(err) {
		return err
	}
	return fmt.Errorf("%w: %w", errUnsure, err)
}

func (o *onePassword) login(ctx context.Context, vault, id string) (login, error) {
	item, err := o.get(ctx, vault, id)
	if err != nil {
		return login{}, err
	}
	return login{
		Username: valueOf(item, "username"),
		HasCode: slices.ContainsFunc(item.Fields, func(f onepassword.ItemField) bool {
			return f.FieldType == onepassword.ItemFieldTypeTOTP && f.Title != unconfirmedCode
		}),
		Unconfirmed: slices.Contains(item.Tags, unconfirmedTag),
	}, nil
}

func (o *onePassword) signInValue(ctx context.Context, vault, id, kind string) (string, error) {
	item, err := o.get(ctx, vault, id)
	if err != nil {
		return "", err
	}
	switch kind {
	case "username", "password":
		return valueOf(item, kind), nil
	case "otp":
		return codeOf(find(item, func(f onepassword.ItemField) bool { return f.FieldType == onepassword.ItemFieldTypeTOTP })), nil
	default:
		return "", errors.New("unknown kind of value")
	}
}

// createLogin saves the new password before any page sees it, so it cannot be lost.
func (o *onePassword) createLogin(ctx context.Context, made newLogin) (string, error) {
	generated, err := onepassword.Secrets.GeneratePassword(ctx, onepassword.NewPasswordRecipeTypeVariantRandom(
		&onepassword.PasswordRecipeRandomInner{IncludeDigits: true, IncludeSymbols: true, Length: 24}))
	if err != nil {
		return "", err
	}
	item, err := call(ctx, o, func(c *onepassword.Client) (onepassword.Item, error) {
		return c.Items().Create(ctx, onepassword.ItemCreateParams{
			Category: onepassword.ItemCategoryLogin,
			VaultID:  made.vault,
			Title:    made.title,
			Tags:     []string{createdTag, unconfirmedTag},
			Websites: []onepassword.Website{{URL: made.website, Label: "website", AutofillBehavior: onepassword.AutofillBehaviorAnywhereOnWebsite}},
			Fields: []onepassword.ItemField{
				{ID: "username", Title: "username", FieldType: onepassword.ItemFieldTypeText, Value: made.username},
				{ID: "password", Title: "password", FieldType: onepassword.ItemFieldTypeConcealed, Value: generated.Password},
			},
		})
	})
	return item.ID, err
}

func (o *onePassword) confirmLogin(ctx context.Context, vault, id string) error {
	_, err := o.change(ctx, vault, id, func(item *onepassword.Item) error {
		item.Tags = slices.DeleteFunc(item.Tags, func(tag string) bool { return tag == unconfirmedTag })
		return nil
	})
	return err
}

func (o *onePassword) checkSecret(ctx context.Context, vault, id, label string) (bool, error) {
	item, err := o.get(ctx, vault, id)
	if err != nil {
		return false, err
	}
	existing, err := fieldToOverwrite(item, label)
	return existing != nil, err
}

func (o *onePassword) storeSecret(ctx context.Context, vault, id string, secret secretField) (stored, error) {
	fieldID := ""
	saved, err := o.change(ctx, vault, id, func(item *onepassword.Item) (err error) {
		fieldID, err = putSecret(item, secret)
		return err
	})
	if err != nil {
		return stored{}, err
	}
	field := savedField(saved, fieldID)
	if field == nil || field.Value != secret.value {
		return stored{}, unsure(errors.New("1Password shows a different value than the one saved"))
	}
	return stored{Reference: fmt.Sprintf("op://%s/%s/%s", vault, id, field.ID)}, nil
}

func (o *onePassword) addCode(ctx context.Context, vault, id, address string) (string, error) {
	fieldID := ""
	saved, err := o.change(ctx, vault, id, func(item *onepassword.Item) (err error) {
		fieldID, err = putCode(item, address)
		return err
	})
	if err != nil {
		return "", err
	}
	field := savedField(saved, fieldID)
	if codeOf(field) == "" {
		return "", errors.New("1Password cannot make codes from this secret")
	}
	return field.ID, nil
}

func (o *onePassword) code(ctx context.Context, vault, id, field string) (string, error) {
	item, err := o.get(ctx, vault, id)
	return codeOf(savedField(item, field)), err
}

func (o *onePassword) confirmCode(ctx context.Context, vault, id, field string) error {
	_, err := o.change(ctx, vault, id, func(item *onepassword.Item) error {
		if saved := savedField(*item, field); saved != nil {
			saved.Title = confirmedCode
		}
		return nil
	})
	return err
}

func putSecret(item *onepassword.Item, secret secretField) (string, error) {
	existing, err := fieldToOverwrite(*item, secret.label)
	if err != nil {
		return "", err
	}
	if existing == nil {
		return addField(item, onepassword.ItemField{Title: secret.label, FieldType: onepassword.ItemFieldTypeConcealed, Value: secret.value}), nil
	}
	if !secret.overwrite {
		return "", fmt.Errorf("the field %q appeared in the meantime", secret.label)
	}
	existing.FieldType, existing.Value = onepassword.ItemFieldTypeConcealed, secret.value
	return existing.ID, nil
}

func putCode(item *onepassword.Item, address string) (string, error) {
	if err := refuseIfLossy(*item); err != nil {
		return "", err
	}
	for _, field := range item.Fields {
		if field.FieldType == onepassword.ItemFieldTypeTOTP && field.Title != unconfirmedCode {
			return "", errors.New("the item already has a working two-factor code")
		}
	}
	// The site may have accepted the earlier secret after all, and then this is its only copy.
	for _, field := range item.Fields {
		if field.FieldType == onepassword.ItemFieldTypeTOTP {
			addField(item, onepassword.ItemField{Title: earlierCode, FieldType: onepassword.ItemFieldTypeConcealed, Value: field.Value})
		}
	}
	item.Fields = slices.DeleteFunc(item.Fields, func(f onepassword.ItemField) bool { return f.FieldType == onepassword.ItemFieldTypeTOTP })
	return addField(item, onepassword.ItemField{Title: unconfirmedCode, FieldType: onepassword.ItemFieldTypeTOTP, Value: address}), nil
}

func addField(item *onepassword.Item, field onepassword.ItemField) string {
	if !slices.ContainsFunc(item.Sections, func(s onepassword.ItemSection) bool { return s.ID == newSection }) {
		item.Sections = append(item.Sections, onepassword.ItemSection{ID: newSection, Title: "Agentic Secret Management"})
	}
	section := newSection
	field.ID, field.SectionID = "agentic-secret-management-"+strings.ToLower(rand.Text()), &section
	item.Fields = append(item.Fields, field)
	return field.ID
}

// fieldToOverwrite points into the item, or is nil when the field would be new.
func fieldToOverwrite(item onepassword.Item, label string) (*onepassword.ItemField, error) {
	if err := refuseIfLossy(item); err != nil {
		return nil, err
	}
	var found *onepassword.ItemField
	for i := range item.Fields {
		if !strings.EqualFold(item.Fields[i].Title, label) {
			continue
		}
		if found != nil {
			return nil, fmt.Errorf("the item has several fields called %q", label)
		}
		found = &item.Fields[i]
	}
	switch {
	case found == nil:
		return nil, nil
	case item.Category == onepassword.ItemCategoryLogin && (found.ID == "username" || found.ID == "password"):
		return nil, errors.New("only the person changes the username and password of a login")
	case found.FieldType != onepassword.ItemFieldTypeConcealed && found.FieldType != onepassword.ItemFieldTypeText:
		return nil, fmt.Errorf("the field %q cannot hold a key", label)
	}
	return found, nil
}

func refuseIfLossy(item onepassword.Item) error {
	if slices.ContainsFunc(item.Fields, func(f onepassword.ItemField) bool { return f.FieldType == onepassword.ItemFieldTypeUnsupported }) {
		return errors.New("the item has fields that a change could lose, so only the person can edit it")
	}
	return nil
}

// savedField finds a field again after saving: 1Password puts a prefix such as "TOTP_" before some new IDs.
func savedField(item onepassword.Item, id string) *onepassword.ItemField {
	if exact := find(item, func(f onepassword.ItemField) bool { return f.ID == id }); exact != nil {
		return exact
	}
	return find(item, func(f onepassword.ItemField) bool { return strings.HasSuffix(f.ID, "_"+id) })
}

func find(item onepassword.Item, matches func(onepassword.ItemField) bool) *onepassword.ItemField {
	if i := slices.IndexFunc(item.Fields, matches); i >= 0 {
		return &item.Fields[i]
	}
	return nil
}

func valueOf(item onepassword.Item, id string) string {
	if field := find(item, func(f onepassword.ItemField) bool { return f.ID == id }); field != nil {
		return field.Value
	}
	return ""
}

func codeOf(field *onepassword.ItemField) string {
	if field == nil || field.Details == nil || field.Details.Type != onepassword.ItemFieldDetailsTypeVariantOTP {
		return ""
	}
	if details := field.Details.OTP(); details != nil && details.Code != nil {
		return *details.Code
	}
	return ""
}
