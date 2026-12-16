package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
)

const socketWriteTimeout = 5 * time.Second

// The server owns the room registry and serializes changes to membership.
type signalingServer struct {
	ctx      context.Context
	mu       sync.Mutex
	rooms    map[string]*room
	lastID   peerID
	turn     *turnIssuer
	maxPeers int
	closing  bool
	handlers sync.WaitGroup
}

func (s *signalingServer) handleSignal(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	if s.closing {
		s.mu.Unlock()
		http.Error(w, "signaling is shutting down", http.StatusServiceUnavailable)
		return
	}
	s.handlers.Add(1)
	s.mu.Unlock()
	defer s.handlers.Done()

	conn, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	defer conn.CloseNow()
	conn.SetReadLimit(maxInboundSize)

	ctx, cancel := context.WithCancel(s.ctx)
	p := &peer{cancel: cancel, outbound: make(chan message, 32)}
	writerDone := make(chan struct{})
	go func() {
		defer close(writerDone)
		defer cancel()
		writeMessages(ctx, conn, p.outbound)
	}()
	defer func() {
		cancel()
		s.remove(p)
		<-writerDone
	}()

	for {
		kind, data, err := conn.Read(ctx)
		if err != nil {
			return
		}
		req, valid := parseRequest(data)
		if kind != websocket.MessageText || !valid {
			p.send(message{Type: "error", Code: "invalid_message"})
			continue
		}
		s.handleRequest(p, req)
	}
}

func writeMessages(ctx context.Context, conn *websocket.Conn, outbound <-chan message) {
	for {
		select {
		case <-ctx.Done():
			return
		case out := <-outbound:
			writeCtx, cancel := context.WithTimeout(ctx, socketWriteTimeout)
			err := wsjson.Write(writeCtx, conn, out)
			cancel()
			if err != nil {
				return
			}
		}
	}
}

// serve takes ownership of the listener and shuts down when ctx is canceled.
func serve(ctx context.Context, listener net.Listener) error {
	return serveWithConfig(ctx, listener, nil, defaultMaxRoomMembers)
}

func serveWithTURN(ctx context.Context, listener net.Listener, turn *turnIssuer) error {
	return serveWithConfig(ctx, listener, turn, defaultMaxRoomMembers)
}

func serveWithConfig(ctx context.Context, listener net.Listener, turn *turnIssuer, maxPeers int) error {
	if maxPeers < minRoomMembers {
		maxPeers = minRoomMembers
	} else if maxPeers > maxAllowedRoomMembers {
		maxPeers = maxAllowedRoomMembers
	}

	serviceCtx, cancelService := context.WithCancel(ctx)
	service := &signalingServer{
		ctx:      serviceCtx,
		rooms:    make(map[string]*room),
		lastID:   1,
		turn:     turn,
		maxPeers: maxPeers,
	}
	defer func() {
		service.mu.Lock()
		service.closing = true
		service.mu.Unlock()
		cancelService()
		// HTTP shutdown does not wait for upgraded WebSocket connections.
		service.handlers.Wait()
	}()
	routes := http.NewServeMux()
	routes.HandleFunc("/signal", service.handleSignal)
	server := &http.Server{
		Handler:           routes,
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      socketWriteTimeout,
	}

	result := make(chan error, 1)
	go func() {
		err := server.Serve(listener)
		if errors.Is(err, http.ErrServerClosed) {
			err = nil
		}
		result <- err
	}()

	select {
	case err := <-result:
		return err
	case <-ctx.Done():
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdownCtx); err != nil {
			return errors.Join(err, server.Close(), <-result)
		}
		return <-result
	}
}
