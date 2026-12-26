package main

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"sync"

	"github.com/1password/onepassword-sdk-go"
)

// onePassword connects on first use. The SDK keeps one account per process, so another account needs another helper.
type onePassword struct {
	account string
	mutex   sync.Mutex
	// Changes read an item and put it back whole, so two at once could undo each other.
	writing sync.Mutex
	client  *onepassword.Client
}

func (o *onePassword) connected(ctx context.Context, instead *onepassword.Client) (*onepassword.Client, error) {
	o.mutex.Lock()
	defer o.mutex.Unlock()
	if o.client != nil && o.client != instead {
		return o.client, nil
	}
	client, err := onepassword.NewClient(ctx,
		onepassword.WithDesktopAppIntegration(o.account),
		onepassword.WithIntegrationInfo("Agentic Secret Management", version))
	if err != nil {
		return nil, err
	}
	o.client = client
	return client, nil
}

// call repeats a read once when 1Password has ended the session, which it does after ten idle minutes and when it locks.
func call[T any](ctx context.Context, o *onePassword, read func(*onepassword.Client) (T, error)) (T, error) {
	var none T
	client, err := o.connected(ctx, nil)
	if err != nil {
		return none, err
	}
	result, err := read(client)
	if !hasEnded(err) {
		return result, err
	}
	if client, err = o.connected(ctx, client); err != nil {
		return none, err
	}
	return read(client)
}

// hasEnded tells whether a new connection helps. When the 1Password app has forgotten the connection altogether, the SDK
// has only a message for it.
func hasEnded(err error) bool {
	var expired *onepassword.DesktopSessionExpiredError
	if err == nil || errors.As(err, &expired) {
		return err != nil
	}
	message := strings.ToLower(err.Error())
	return strings.Contains(message, "invalid client id") || strings.Contains(message, "session expired")
}

func (o *onePassword) vaults(ctx context.Context) ([]vault, error) {
	decrypt := true
	found, err := call(ctx, o, func(c *onepassword.Client) ([]onepassword.VaultOverview, error) {
		return c.Vaults().List(ctx, onepassword.VaultListParams{DecryptDetails: &decrypt})
	})
	return each(found, func(v onepassword.VaultOverview) vault {
		return vault{ID: v.ID, Name: v.Title, Version: v.ContentVersion, Personal: v.VaultType == onepassword.VaultTypePersonal}
	}), err
}

func (o *onePassword) items(ctx context.Context, vault string) ([]overview, error) {
	found, err := call(ctx, o, func(c *onepassword.Client) ([]onepassword.ItemOverview, error) {
		return c.Items().List(ctx, vault)
	})
	// The SDK has no type for this error.
	if err != nil && strings.Contains(err.Error(), "do not have the right permissions") {
		err = errNoAccess
	}
	return each(found, func(i onepassword.ItemOverview) overview {
		return overview{ID: i.ID, Title: i.Title, Vault: i.VaultID, Category: string(i.Category),
			Websites: each(i.Websites, toWebsite), Tags: each(i.Tags, same)}
	}), err
}

func (o *onePassword) item(ctx context.Context, vault, id string) (item, error) {
	i, err := call(ctx, o, func(c *onepassword.Client) (onepassword.Item, error) { return c.Items().Get(ctx, vault, id) })
	if err != nil {
		return item{}, err
	}
	sections := map[string]string{}
	for _, section := range i.Sections {
		sections[section.ID] = section.Title
	}
	fields := each(i.Fields, func(f onepassword.ItemField) field {
		made := field{ID: f.ID, Label: f.Title, Type: string(f.FieldType)}
		if f.SectionID != nil {
			made.Section = sections[*f.SectionID]
		}
		return made
	})
	if i.Notes != "" {
		fields = append(fields, field{ID: "notesPlain", Label: "notesPlain", Type: "Notes"})
	}
	files := each(i.Files, func(f onepassword.ItemFile) string { return f.Attributes.Name })
	if i.Document != nil {
		files = append(files, i.Document.Name)
	}
	return item{
		overview: overview{ID: i.ID, Title: i.Title, Vault: i.VaultID, Category: string(i.Category),
			Websites: each(i.Websites, toWebsite), Tags: each(i.Tags, same)},
		Addresses: addressesIn(i.Fields), Fields: fields, Files: files,
	}, nil
}

func (o *onePassword) resolve(ctx context.Context, references []string) ([]resolved, error) {
	found, err := call(ctx, o, func(c *onepassword.Client) (onepassword.ResolveAllResponse, error) {
		return c.Secrets().ResolveAll(ctx, references)
	})
	if err != nil {
		return nil, err
	}
	return each(references, func(reference string) resolved {
		one, there := found.IndividualResponses[reference]
		switch {
		case there && one.Content != nil:
			return resolved{Reference: reference, Value: one.Content.Secret}
		case there && one.Error != nil:
			return resolved{Reference: reference, Error: fmt.Sprint(one.Error.Type)}
		default:
			return resolved{Reference: reference, Error: "no answer from 1Password"}
		}
	}), nil
}

func toWebsite(w onepassword.Website) website {
	fill := "never"
	switch w.AutofillBehavior {
	case onepassword.AutofillBehaviorAnywhereOnWebsite:
		fill = "site"
	case onepassword.AutofillBehaviorExactDomain:
		fill = "host"
	}
	return website{URL: w.URL, Fill: fill}
}

// addressesIn gives only the scheme and host: the rest of an address can hold a token, as in a webhook.
func addressesIn(fields []onepassword.ItemField) []website {
	found := []website{}
	for _, f := range fields {
		if f.Value == "" || (f.FieldType != onepassword.ItemFieldTypeURL && f.ID != "hostname") {
			continue
		}
		text := f.Value
		if !strings.Contains(text, "://") {
			text = "https://" + text
		}
		if address, err := url.Parse(text); err == nil && address.Host != "" {
			found = append(found, website{URL: address.Scheme + "://" + address.Host, Fill: "host"})
		}
	}
	return found
}

func same(text string) string { return text }

// each never returns nil, so an empty list is [] in JSON.
func each[A, B any](list []A, change func(A) B) []B {
	made := make([]B, 0, len(list))
	for _, one := range list {
		made = append(made, change(one))
	}
	return made
}
