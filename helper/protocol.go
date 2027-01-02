package main

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"sync"
)

const (
	largestRequest = 1 << 20
	callsAtOnce    = 4
)

type vault struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Version uint32 `json:"version"`
	// The vault that belongs to this person alone.
	Personal bool `json:"personal"`
}

type website struct {
	URL string `json:"url"`
	// "site" (with subdomains), "host" (only this one) or "never".
	Fill string `json:"fill"`
}

type overview struct {
	ID       string    `json:"id"`
	Title    string    `json:"title"`
	Vault    string    `json:"vault"`
	Category string    `json:"category"`
	Websites []website `json:"websites"`
	Tags     []string  `json:"tags"`
}

type field struct {
	ID      string `json:"id"`
	Label   string `json:"label"`
	Section string `json:"section,omitempty"`
	Type    string `json:"type"`
}

// item describes an entry without its values. Those leave the helper only through resolve.
type item struct {
	overview
	// Sites named in fields: only logins and passwords have websites, an API credential keeps its address in a field.
	Addresses []website `json:"addresses"`
	Fields    []field   `json:"fields"`
	Files     []string  `json:"files"`
}

type resolved struct {
	Reference string `json:"reference"`
	Value     string `json:"value,omitempty"`
	Error     string `json:"error,omitempty"`
}

// login is what a sign-in window is chosen by. Of the values, only the username is in it.
type login struct {
	Username string `json:"username"`
	// The item has a two-factor code that a site has accepted.
	HasCode     bool `json:"hasCode"`
	Unconfirmed bool `json:"unconfirmed"`
}

type newLogin struct{ vault, title, username, website string }

type secretField struct {
	label, value string
	// What the person agreed to. A field that appeared since then is not overwritten.
	overwrite bool
}

type stored struct {
	Reference string `json:"reference"`
}

type source interface {
	vaults(context.Context) ([]vault, error)
	items(ctx context.Context, vault string) ([]overview, error)
	item(ctx context.Context, vault, id string) (item, error)
	resolve(ctx context.Context, references []string) ([]resolved, error)

	login(ctx context.Context, vault, item string) (login, error)
	// signInValue is "" when the item has no such value. The kind is "username", "password" or "otp".
	signInValue(ctx context.Context, vault, item, kind string) (string, error)
	createLogin(ctx context.Context, made newLogin) (string, error)
	confirmLogin(ctx context.Context, vault, item string) error
	// checkSecret says whether storeSecret would overwrite, or why it cannot write.
	checkSecret(ctx context.Context, vault, item, label string) (bool, error)
	storeSecret(ctx context.Context, vault, item string, secret secretField) (stored, error)
	// addCode answers with the ID of the new field, marked as unconfirmed.
	addCode(ctx context.Context, vault, item, address string) (string, error)
	code(ctx context.Context, vault, item, field string) (string, error)
	confirmCode(ctx context.Context, vault, item, field string) error
	previewEdit(ctx context.Context, vault, item string, wanted edit) (edit, error)
	editItem(ctx context.Context, vault, item string, agreed edit) error
}

type request struct {
	ID         uint64   `json:"id"`
	Method     string   `json:"method"`
	Vault      string   `json:"vault"`
	Item       string   `json:"item"`
	References []string `json:"references"`
	Kind       string   `json:"kind"`
	Title      string   `json:"title"`
	Username   string   `json:"username"`
	Website    string   `json:"website"`
	Field      string   `json:"field"`
	Label      string   `json:"label"`
	Value      string   `json:"value"`
	Overwrite  bool     `json:"overwrite"`
	Edit       edit     `json:"edit"`
}

type response struct {
	ID     uint64 `json:"id"`
	Result any    `json:"result,omitempty"`
	Error  string `json:"error,omitempty"`
	// The person's account sees the vault but may not read it.
	Denied bool `json:"denied,omitempty"`
	// Something was being saved and may have gone through.
	Unsure bool `json:"unsure,omitempty"`
}

var (
	errNoAccess = errors.New("this account may not read that vault")
	errUnsure   = errors.New("it may have been saved")
)

// serve answers until the input ends. Answers can come in a different order than the requests.
func serve(in io.Reader, out io.Writer, from source) error {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var writing sync.Mutex
	slots := make(chan struct{}, callsAtOnce)
	for {
		frame, err := readFrame(in)
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		var asked request
		if err := json.Unmarshal(frame, &asked); err != nil {
			return errors.New("malformed request")
		}
		slots <- struct{}{}
		go func() {
			defer func() { <-slots }()
			result, err := answer(ctx, asked, from)
			reply := response{ID: asked.ID, Result: result}
			if err != nil {
				reply = response{ID: asked.ID, Error: err.Error(), Denied: errors.Is(err, errNoAccess), Unsure: errors.Is(err, errUnsure)}
			}
			writing.Lock()
			defer writing.Unlock()
			// A failed write means the app is gone; the next read ends the loop.
			_ = writeFrame(out, reply)
		}()
	}
}

func answer(ctx context.Context, asked request, from source) (any, error) {
	switch asked.Method {
	case "vaults":
		return from.vaults(ctx)
	case "items":
		return from.items(ctx, asked.Vault)
	case "item":
		return from.item(ctx, asked.Vault, asked.Item)
	case "resolve":
		return from.resolve(ctx, asked.References)
	case "login":
		return from.login(ctx, asked.Vault, asked.Item)
	case "signInValue":
		return from.signInValue(ctx, asked.Vault, asked.Item, asked.Kind)
	case "createLogin":
		return from.createLogin(ctx, newLogin{asked.Vault, asked.Title, asked.Username, asked.Website})
	case "confirmLogin":
		return true, from.confirmLogin(ctx, asked.Vault, asked.Item)
	case "checkSecret":
		return from.checkSecret(ctx, asked.Vault, asked.Item, asked.Label)
	case "storeSecret":
		return from.storeSecret(ctx, asked.Vault, asked.Item, secretField{asked.Label, asked.Value, asked.Overwrite})
	case "addCode":
		return from.addCode(ctx, asked.Vault, asked.Item, asked.Value)
	case "code":
		return from.code(ctx, asked.Vault, asked.Item, asked.Field)
	case "confirmCode":
		return true, from.confirmCode(ctx, asked.Vault, asked.Item, asked.Field)
	case "previewEdit":
		return from.previewEdit(ctx, asked.Vault, asked.Item, asked.Edit)
	case "editItem":
		return true, from.editItem(ctx, asked.Vault, asked.Item, asked.Edit)
	default:
		return nil, fmt.Errorf("unknown method %q", asked.Method)
	}
}

func readFrame(in io.Reader) ([]byte, error) {
	var size uint32
	if err := binary.Read(in, binary.LittleEndian, &size); err != nil {
		return nil, err
	}
	if size > largestRequest {
		return nil, errors.New("request too large")
	}
	frame := make([]byte, size)
	_, err := io.ReadFull(in, frame)
	return frame, err
}

func writeFrame(out io.Writer, message any) error {
	body, err := json.Marshal(message)
	if err != nil {
		return err
	}
	_, err = out.Write(append(binary.LittleEndian.AppendUint32(nil, uint32(len(body))), body...))
	return err
}
