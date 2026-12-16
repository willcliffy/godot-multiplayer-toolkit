package main

import (
	"context"
	"flag"
	"log"
	"net"
	"os"
	"os/signal"
	"syscall"
)

func main() {
	address := flag.String("listen", "127.0.0.1:8080", "HTTP listen address")
	turnURL := flag.String("turn-url", "", "Public TURN URL (e.g. turn:game.example.com:3478)")
	maxPeers := flag.Int("max-peers", defaultMaxRoomMembers, "Maximum peers per room (2-32)")
	requireInvite := flag.Bool("require-invite", true, "Require an invite token when -turn-url is configured")
	flag.Parse()

	turn, err := loadTURN(*turnURL, os.Getenv("CREDENTIALS_DIRECTORY"), *requireInvite)
	if err != nil {
		log.Fatal(err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	listener, err := net.Listen("tcp", *address)
	if err != nil {
		log.Fatal(err)
	}
	if err := serveWithConfig(ctx, listener, turn, *maxPeers); err != nil {
		log.Fatal(err)
	}
}
