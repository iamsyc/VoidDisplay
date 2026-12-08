package main

import (
	"context"
	"io"
	"log/slog"
	"os"
	"strings"
	"testing"
	"time"
)

func TestReadControlTokenRequiresBoundedNewlineTerminatedValue(t *testing.T) {
	token, err := readControlToken(strings.NewReader("secret-token\n"))
	if err != nil {
		t.Fatal(err)
	}
	if token != "secret-token" {
		t.Fatalf("token = %q, want secret-token", token)
	}

	invalid := []string{
		"",
		"missing-newline",
		"\n",
		strings.Repeat("x", maxControlTokenBytes+1) + "\n",
	}
	for _, input := range invalid {
		if _, err := readControlToken(strings.NewReader(input)); err == nil {
			t.Fatalf("readControlToken accepted invalid input of length %d", len(input))
		}
	}
}

func TestMonitorParentPipeWaitsForEOF(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()

	go monitorParentPipe(reader, cancel, logger)
	// The write makes the test exercise the open pipe before delivering EOF.
	if _, err := writer.Write([]byte("ignored")); err != nil {
		t.Fatal(err)
	}
	select {
	case <-ctx.Done():
		t.Fatal("relay stopped with parent pipe still open")
	default:
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("expected EOF to cancel relay context")
	}
}
