package main

import (
	"context"
	"net"
	"net/http"
	"testing"
	"time"
)

func TestServeSkeleton(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	address := listener.Addr().String()

	ctx, cancel := context.WithCancel(context.Background())
	var serveErr error
	done := make(chan struct{})
	go func() {
		defer close(done)
		serveErr = serve(ctx, listener)
	}()
	t.Cleanup(func() {
		cancel()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("serve did not return after cancellation")
		}
	})

	client := &http.Client{Timeout: 5 * time.Second}
	t.Cleanup(client.CloseIdleConnections)
	response, err := client.Get("http://" + address + "/signal")
	if err != nil {
		t.Fatalf("GET /signal: %v", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusUpgradeRequired {
		t.Errorf("GET /signal returned %d, want %d", response.StatusCode, http.StatusUpgradeRequired)
	}
	if upgrade := response.Header.Get("Upgrade"); upgrade != "websocket" {
		t.Errorf("GET /signal advertised %q, want websocket", upgrade)
	}

	cancel()
	select {
	case <-done:
		if serveErr != nil {
			t.Fatalf("serve returned an error after cancellation: %v", serveErr)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("serve did not return after cancellation")
	}

	connection, err := net.DialTimeout("tcp", address, time.Second)
	if err == nil {
		connection.Close()
		t.Error("listener still accepted a connection after shutdown")
	}
}
