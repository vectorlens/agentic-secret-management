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
	Fields []field  `json:"fields"`
	Files  []string `json:"files"`
}

type resolved struct {
	Reference string `json:"reference"`
	Value     string `json:"value,omitempty"`
	Error     string `json:"error,omitempty"`
}

type source interface {
	vaults(context.Context) ([]vault, error)
	items(ctx context.Context, vault string) ([]overview, error)
	item(ctx context.Context, vault, id string) (item, error)
	resolve(ctx context.Context, references []string) ([]resolved, error)
}

type request struct {
	ID         uint64   `json:"id"`
	Method     string   `json:"method"`
	Vault      string   `json:"vault"`
	Item       string   `json:"item"`
	References []string `json:"references"`
}

type response struct {
	ID     uint64 `json:"id"`
	Result any    `json:"result,omitempty"`
	Error  string `json:"error,omitempty"`
	// The person's account sees the vault but may not read it.
	Denied bool `json:"denied,omitempty"`
}

var errNoAccess = errors.New("this account may not read that vault")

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
				reply = response{ID: asked.ID, Error: err.Error(), Denied: errors.Is(err, errNoAccess)}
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
