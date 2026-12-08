package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/signal"
	"syscall"

	"voiddisplay-relay/internal/relay"
)

func main() {
	var controlTokenStdin bool
	var loopbackHTTP string
	var listenUDP string
	var watchParentStdin bool
	flag.BoolVar(&controlTokenStdin, "control-token-stdin", false, "read the shared control token from standard input")
	flag.StringVar(&loopbackHTTP, "loopback-http", "127.0.0.1:0", "loopback HTTP listen address")
	flag.StringVar(&listenUDP, "listen-udp", ":0", "UDP4 listen address for WebRTC traffic")
	flag.BoolVar(&watchParentStdin, "watch-parent-stdin", false, "shut down when the parent closes standard input")
	flag.Parse()

	logger := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelInfo}))
	if !controlTokenStdin {
		logger.Error("control token input is required")
		os.Exit(2)
	}
	controlToken, err := readControlToken(os.Stdin)
	if err != nil {
		logger.Error("failed to read control token", "error", err)
		os.Exit(2)
	}
	server := relay.NewServer(relay.Config{
		ControlToken: controlToken,
		ListenUDP:    listenUDP,
		Logger:       logger,
	})

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if watchParentStdin {
		go monitorParentPipe(os.Stdin, stop, logger)
	}

	err = server.ListenAndServe(ctx, loopbackHTTP, func(loopback string) {
		fmt.Fprintln(os.Stdout, relay.ReadyJSON(loopback))
	})
	if err != nil {
		logger.Error("relay stopped with error", "error", err)
		os.Exit(1)
	}
}

const maxControlTokenBytes = 256

func readControlToken(reader io.Reader) (string, error) {
	buffered := bufio.NewReaderSize(io.LimitReader(reader, maxControlTokenBytes+2), maxControlTokenBytes+2)
	line, err := buffered.ReadString('\n')
	if err != nil {
		return "", errors.New("control_token_line_missing")
	}
	token := line[:len(line)-1]
	if len(token) > 0 && token[len(token)-1] == '\r' {
		token = token[:len(token)-1]
	}
	if token == "" {
		return "", errors.New("control_token_empty")
	}
	if len(token) > maxControlTokenBytes {
		return "", errors.New("control_token_too_large")
	}
	return token, nil
}

func monitorParentPipe(input io.Reader, cancel context.CancelFunc, logger *slog.Logger) {
	defer cancel()
	if _, err := io.Copy(io.Discard, input); err != nil {
		logger.Warn("relay parent pipe read failed", "error", err)
		return
	}
	logger.Info("relay parent pipe closed")
}
