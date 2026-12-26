package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"testing"
	"time"
)

// fake holds one vault. Items in the vault "slow" wait until release is closed.
type fake struct {
	// Only what a test calls is written out below.
	source
	release chan struct{}
}

func (f fake) vaults(context.Context) ([]vault, error) {
	return []vault{{ID: "v1", Name: "Development", Version: 3}}, nil
}

func (f fake) items(ctx context.Context, vault string) ([]overview, error) {
	if vault == "slow" {
		<-f.release
	}
	if vault == "locked" {
		return nil, errNoAccess
	}
	return []overview{}, nil
}

func (f fake) item(context.Context, string, string) (item, error) {
	return item{}, errors.New("no such item")
}

func (f fake) resolve(_ context.Context, references []string) ([]resolved, error) {
	answers := []resolved{}
	for _, r := range references {
		answers = append(answers, resolved{Reference: r, Value: "value of " + r})
	}
	return answers, nil
}

type reply struct {
	ID     uint64
	Result json.RawMessage
	Error  string
	Denied bool
}

type client struct {
	t    *testing.T
	in   *io.PipeWriter
	out  *io.PipeReader
	done chan error
}

func start(t *testing.T, from source) client {
	inRead, inWrite := io.Pipe()
	outRead, outWrite := io.Pipe()
	c := client{t, inWrite, outRead, make(chan error, 1)}
	go func() { c.done <- serve(inRead, outWrite, from) }()
	t.Cleanup(func() { inWrite.Close(); outRead.Close() })
	return c
}

func (c client) send(r request) {
	c.t.Helper()
	if err := writeFrame(c.in, r); err != nil {
		c.t.Fatal(err)
	}
}

func (c client) receive() reply {
	c.t.Helper()
	frame, err := readFrame(c.out)
	if err != nil {
		c.t.Fatal(err)
	}
	var r reply
	if err := json.Unmarshal(frame, &r); err != nil {
		c.t.Fatal(err)
	}
	return r
}

func TestAnswersAndErrorsCarryTheRequestID(t *testing.T) {
	c := start(t, fake{})
	c.send(request{ID: 7, Method: "vaults"})
	if r := c.receive(); r.ID != 7 || !strings.Contains(string(r.Result), `"Development"`) {
		t.Fatalf("got %+v", r)
	}
	c.send(request{ID: 8, Method: "item"})
	if r := c.receive(); r.ID != 8 || r.Error != "no such item" || r.Result != nil {
		t.Fatalf("got %+v", r)
	}
	c.send(request{ID: 9, Method: "items", Vault: "locked"})
	if r := c.receive(); !r.Denied || r.Error == "" {
		t.Fatalf("got %+v", r)
	}
	c.send(request{ID: 9, Method: "delete"})
	if r := c.receive(); r.ID != 9 || r.Error == "" {
		t.Fatalf("got %+v", r)
	}
	c.send(request{ID: 10, Method: "resolve", References: []string{"b", "a"}})
	var answers []resolved
	if err := json.Unmarshal(c.receive().Result, &answers); err != nil || len(answers) != 2 || answers[0].Value != "value of b" {
		t.Fatalf("got %+v, %v", answers, err)
	}
}

func TestSlowCallDoesNotHoldUpAnother(t *testing.T) {
	release := make(chan struct{})
	c := start(t, fake{release: release})
	c.send(request{ID: 1, Method: "items", Vault: "slow"})
	c.send(request{ID: 2, Method: "vaults"})
	if r := c.receive(); r.ID != 2 {
		t.Fatalf("the fast call waited for the slow one: %+v", r)
	}
	close(release)
	if r := c.receive(); r.ID != 1 || string(r.Result) != "[]" {
		t.Fatalf("got %+v", r)
	}
}

func TestStopsWithItsInput(t *testing.T) {
	c := start(t, fake{})
	c.in.Close()
	select {
	case err := <-c.done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("still running")
	}
}

func TestRefusesOversizedAndMalformedRequests(t *testing.T) {
	size := binary.LittleEndian.AppendUint32(nil, largestRequest+1)
	if serve(bytes.NewReader(size), io.Discard, fake{}) == nil {
		t.Fatal("accepted an oversized request")
	}
	if serve(bytes.NewReader(append(binary.LittleEndian.AppendUint32(nil, 1), '{')), io.Discard, fake{}) == nil {
		t.Fatal("accepted a malformed request")
	}
}
