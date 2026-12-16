package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
)

const testTimeout = 5 * time.Second

type wireMessage struct {
	Type     string          `json:"type"`
	RoomCode string          `json:"room_code"`
	PeerID   int32           `json:"peer_id"`
	Peers    []int32         `json:"peers"`
	From     int32           `json:"from"`
	To       int32           `json:"to"`
	Attempt  int32           `json:"attempt"`
	Payload  json.RawMessage `json:"payload"`
	Code     string          `json:"code"`
	TURN     *turnCredential `json:"turn"`
}

func TestWebSocketTURNAdmission(t *testing.T) {
	issuer := &turnIssuer{
		url:           "turn:relay.example:3478",
		invite:        "test-invite",
		requireInvite: true,
		secret:        []byte("test-secret"),
	}
	url, _ := startSignalingWithTURN(t, issuer)
	host := dialSignaling(t, url)
	guest := dialSignaling(t, url)
	sendSignal(t, host, `{"type":"create"}`)
	expectSignalError(t, host, "invite_required")
	admit := func(conn *websocket.Conn, payload string) wireMessage {
		t.Helper()
		sendSignal(t, conn, payload)
		got := receiveSignal(t, conn)
		if got.Type != "joined" || got.TURN == nil || got.TURN.URL != issuer.url ||
			got.TURN.Username == "" || got.TURN.Password == "" {
			t.Fatal("admission did not return TURN credentials")
		}
		timestamp, _, _ := strings.Cut(got.TURN.Username, ":")
		expires, err := strconv.ParseInt(timestamp, 10, 64)
		if remaining := time.Until(time.Unix(expires, 0)); err != nil ||
			remaining > turnLifetime || remaining < turnLifetime-testTimeout {
			t.Fatal("TURN username does not carry the expected expiry")
		}
		mac := hmac.New(sha1.New, issuer.secret)
		mac.Write([]byte(got.TURN.Username))
		if got.TURN.Password != base64.StdEncoding.EncodeToString(mac.Sum(nil)) {
			t.Fatal("TURN password does not match the signed username")
		}
		return got
	}
	created := admit(host, `{"type":"create","invite":"test-invite"}`)
	sendSignal(t, guest, joinRoomRequest(created.RoomCode))
	expectSignalError(t, guest, "invite_required")
	joined := admit(guest, fmt.Sprintf(`{"type":"join","room_code":%q,"invite":"test-invite"}`, created.RoomCode))
	if joined.TURN.Username == created.TURN.Username || joined.TURN.Password == created.TURN.Password {
		t.Fatal("admissions received identical credentials")
	}
	if event := receiveSignal(t, host); event.Type != "peer_joined" || event.TURN != nil {
		t.Fatal("membership notification included unexpected data")
	}
	extra := dialSignaling(t, url)
	for range 10 {
		sendSignal(t, extra, `{"type":"join","room_code":"AAAAAAAA","invite":"test-invite"}`)
		expectSignalError(t, extra, "room_not_found")
	}
	sendSignal(t, extra, `{"type":"create","invite":"test-invite"}`)
	expectSignalError(t, extra, "rate_limited")
}

func TestWebSocketOpenTURNAndCustomMaxPeers(t *testing.T) {
	dir := t.TempDir()
	secretHex := strings.Repeat("ab", 32)
	if err := os.WriteFile(filepath.Join(dir, "turn-secret"), []byte(secretHex), 0600); err != nil {
		t.Fatal(err)
	}
	issuer, err := loadTURN("turn:relay.example:3478", dir, false)
	if err != nil {
		t.Fatalf("loadTURN open mode: %v", err)
	}
	url, _ := startSignalingWithConfig(t, issuer, 2)

	p1 := dialSignaling(t, url)
	sendSignal(t, p1, `{"type":"create"}`)
	room := receiveSignal(t, p1)
	if room.Type != "joined" || room.TURN == nil {
		t.Fatalf("open TURN create: got %+v, want joined with TURN", room)
	}

	p2 := dialSignaling(t, url)
	joinSignalingRoom(t, p2, room.RoomCode, room.PeerID)

	p3 := dialSignaling(t, url)
	sendSignal(t, p3, joinRoomRequest(room.RoomCode))
	expectSignalError(t, p3, "room_full")
}

func TestWebSocketNegotiation(t *testing.T) {
	url, _ := startSignaling(t)
	host := dialSignaling(t, url)
	room := createSignalingRoom(t, host)
	guest := dialSignaling(t, url)
	guestJoined := joinSignalingRoom(t, guest, room.RoomCode, room.PeerID)
	expectPeerEvent(t, host, "peer_joined", guestJoined.PeerID)
	outsider := dialSignaling(t, url)
	otherRoom := createSignalingRoom(t, outsider)
	if room.RoomCode == otherRoom.RoomCode || slices.Contains([]int32{room.PeerID, guestJoined.PeerID}, otherRoom.PeerID) {
		t.Fatalf("second room reused a code or peer ID: %+v", otherRoom)
	}

	sendSignal(t, guest, `{"type":"create"}`)
	expectSignalError(t, guest, "already_in_room")
	relay := func(kind, payload string, sender, receiver *websocket.Conn, from, to int32) {
		t.Helper()
		sendSignal(t, sender, negotiation(kind, to, payload))
		got := receiveSignal(t, receiver)
		if got.Type != kind || got.From != from || got.To != to || got.Attempt != 7 || string(got.Payload) != payload {
			t.Fatalf("%s relay: got %+v, payload %s; want from %d, to %d, attempt 7, payload %s",
				kind, got, got.Payload, from, to, payload)
		}
	}

	offer := `{"sdp":"v=0\r\ns=offer"}`
	answer := `{"sdp":"v=0\r\ns=answer"}`
	candidate := `{"mid":"data","mline_index":0,"candidate":"candidate:1 1 UDP 1 192.0.2.1 2000 typ host"}`
	relay("offer", offer, host, guest, room.PeerID, guestJoined.PeerID)
	relay("answer", answer, guest, host, guestJoined.PeerID, room.PeerID)

	bystander := dialSignaling(t, url)
	bystanderJoined := joinSignalingRoom(t, bystander, room.RoomCode, room.PeerID, guestJoined.PeerID)
	expectPeerEvent(t, host, "peer_joined", bystanderJoined.PeerID)
	expectPeerEvent(t, guest, "peer_joined", bystanderJoined.PeerID)
	relay("offer", offer, host, guest, room.PeerID, guestJoined.PeerID)
	relay("answer", answer, guest, host, guestJoined.PeerID, room.PeerID)
	relay("candidate", candidate, host, guest, room.PeerID, guestJoined.PeerID)

	sendSignal(t, host, negotiation("offer", otherRoom.PeerID, offer))
	expectSignalError(t, host, "peer_not_found")
	sendSignal(t, outsider, negotiation("answer", guestJoined.PeerID, answer))
	expectSignalError(t, outsider, "peer_not_found")
	sendSignal(t, guest, negotiation("candidate", guestJoined.PeerID, candidate))
	expectSignalError(t, guest, "peer_not_found")

	// Each response is queued after any previous, unintended delivery to that socket.
	for _, conn := range []*websocket.Conn{host, guest, bystander, outsider} {
		sendSignal(t, conn, `{"type":"create"}`)
		expectSignalError(t, conn, "already_in_room")
	}
}

func TestWebSocketConcurrentCapacity(t *testing.T) {
	url, _ := startSignaling(t)
	host := dialSignaling(t, url)
	room := createSignalingRoom(t, host)

	const contenders = 10
	start := make(chan struct{})
	writes := make(chan error, contenders)
	clients := make([]*websocket.Conn, contenders)
	for i := range clients {
		clients[i] = dialSignaling(t, url)
	}
	for _, conn := range clients {
		go func() {
			<-start
			ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
			defer cancel()
			writes <- conn.Write(ctx, websocket.MessageText, []byte(joinRoomRequest(room.RoomCode)))
		}()
	}
	close(start)
	for range contenders {
		if err := <-writes; err != nil {
			t.Fatalf("write concurrent join: %v", err)
		}
	}

	admitted := make(map[int32]wireMessage)
	rejected := 0
	for _, conn := range clients {
		got := receiveSignal(t, conn)
		switch {
		case got.Type == "joined":
			if _, exists := admitted[got.PeerID]; exists || got.PeerID == room.PeerID || got.PeerID < 2 {
				t.Fatalf("invalid or duplicate admitted peer ID %d", got.PeerID)
			}
			admitted[got.PeerID] = got
		case got.Type == "error" && got.Code == "room_full":
			rejected++
		default:
			t.Fatalf("unexpected concurrent join response: %+v", got)
		}
	}
	if len(admitted) != 5 || rejected != contenders-5 {
		t.Fatalf("admitted %d and rejected %d; want 5 of each", len(admitted), rejected)
	}

	roster := []int32{room.PeerID}
	for range len(admitted) {
		event := receiveSignal(t, host)
		joined, exists := admitted[event.PeerID]
		if event.Type != "peer_joined" || !exists || slices.Contains(roster, event.PeerID) {
			t.Fatalf("unexpected membership event: %+v", event)
		}
		if joined.RoomCode != room.RoomCode || !slices.Equal(joined.Peers, roster) {
			t.Fatalf("peer %d joined room %s with roster %v; want room %s and roster %v",
				event.PeerID, joined.RoomCode, joined.Peers, room.RoomCode, roster)
		}
		roster = append(roster, event.PeerID)
		slices.Sort(roster)
	}
	sendSignal(t, host, `{"type":"create"}`)
	expectSignalError(t, host, "already_in_room")
}

func TestWebSocketDisconnectCleanup(t *testing.T) {
	url, _ := startSignaling(t)
	host := dialSignaling(t, url)
	room := createSignalingRoom(t, host)
	guest := dialSignaling(t, url)
	joined := joinSignalingRoom(t, guest, room.RoomCode, room.PeerID)
	expectPeerEvent(t, host, "peer_joined", joined.PeerID)

	if err := guest.CloseNow(); err != nil {
		t.Fatalf("drop guest connection: %v", err)
	}
	expectPeerEvent(t, host, "peer_left", joined.PeerID)
	sendSignal(t, host, negotiation("offer", joined.PeerID, `{"sdp":"v=0"}`))
	expectSignalError(t, host, "peer_not_found")
	if err := host.Close(websocket.StatusNormalClosure, "left room"); err != nil {
		t.Fatalf("close host connection: %v", err)
	}

	// The close handshake can finish before the server removes the last peer.
	deadline := time.Now().Add(testTimeout)
	for {
		probe := dialSignaling(t, url)
		sendSignal(t, probe, joinRoomRequest(room.RoomCode))
		got := receiveSignal(t, probe)
		probe.CloseNow()
		if got.Type == "error" && got.Code == "room_not_found" {
			break
		}
		if got.Type != "joined" || time.Now().After(deadline) {
			t.Fatalf("room %s remained joinable after its last peer disconnected: %+v", room.RoomCode, got)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestWebSocketInvalidMessages(t *testing.T) {
	url, _ := startSignaling(t)
	client := dialSignaling(t, url)
	sendSignal(t, client, negotiation("offer", 2, `{"sdp":"v=0"}`))
	expectSignalError(t, client, "not_in_room")
	for _, tc := range []struct {
		name string
		body string
	}{
		{"invalid JSON", `{"type":`},
		{"extra object", `{"type":"create"}{}`},
		{"unknown type", `{"type":"ping"}`},
		{"room code format", `{"type":"join","room_code":"bad code"}`},
		{"sender spoofing", `{"type":"offer","from":3,"to":2,"attempt":1,"payload":{"sdp":"v=0"}}`},
		{"missing attempt", `{"type":"answer","to":2,"payload":{"sdp":"v=0"}}`},
		{"wrong SDP type", `{"type":"offer","to":2,"attempt":1,"payload":{"sdp":9}}`},
		{"negative candidate index", `{"type":"candidate","to":2,"attempt":1,"payload":{"mid":"data","mline_index":-1,"candidate":"c"}}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			sendSignal(t, client, tc.body)
			expectSignalError(t, client, "invalid_message")
		})
	}

	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	if err := client.Write(ctx, websocket.MessageBinary, []byte(`{"type":"create"}`)); err != nil {
		t.Fatalf("write binary message: %v", err)
	}
	expectSignalError(t, client, "invalid_message")
	createSignalingRoom(t, client)

	oversized := dialSignaling(t, url)
	const payloadLimit = 64 << 10
	boundary := `{"type":"create"}`
	boundary += strings.Repeat(" ", payloadLimit-len(boundary))
	sendSignal(t, oversized, boundary)
	if got := receiveSignal(t, oversized); got.Type != "joined" {
		t.Fatalf("message at the size limit: got %+v, want joined", got)
	}
	sendSignal(t, oversized, boundary+" ")
	_, _, err := oversized.Read(ctx)
	if websocket.CloseStatus(err) != websocket.StatusMessageTooBig {
		t.Fatalf("oversized message: got %v, want close status %d", err, websocket.StatusMessageTooBig)
	}
}

func TestWebSocketShutdown(t *testing.T) {
	url, stop := startSignaling(t)
	host := dialSignaling(t, url)
	room := createSignalingRoom(t, host)
	idle := dialSignaling(t, url)
	stop()

	for _, conn := range []*websocket.Conn{host, idle} {
		ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
		_, _, err := conn.Read(ctx)
		cancel()
		if err == nil || errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("open WebSocket after shutdown of room %s: %v", room.RoomCode, err)
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, url, nil)
	if err == nil {
		conn.CloseNow()
		t.Fatal("listener accepted a WebSocket after shutdown")
	}
}

func startSignaling(t *testing.T) (string, func()) {
	t.Helper()
	return startSignalingWithConfig(t, nil, defaultMaxRoomMembers)
}

func startSignalingWithTURN(t *testing.T, turn *turnIssuer) (string, func()) {
	t.Helper()
	return startSignalingWithConfig(t, turn, defaultMaxRoomMembers)
}

func startSignalingWithConfig(t *testing.T, turn *turnIssuer, maxPeers int) (string, func()) {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	var serveErr error
	go func() {
		defer close(done)
		serveErr = serveWithConfig(ctx, listener, turn, maxPeers)
	}()
	stop := func() {
		t.Helper()
		cancel()
		select {
		case <-done:
			if serveErr != nil {
				t.Errorf("serve returned an error: %v", serveErr)
			}
		case <-time.After(testTimeout):
			t.Error("serve did not shut down after cancellation")
		}
	}
	t.Cleanup(stop)
	return "ws://" + listener.Addr().String() + "/signal", stop
}

func dialSignaling(t *testing.T, url string) *websocket.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, url, nil)
	if err != nil {
		t.Fatalf("dial signaling socket: %v", err)
	}
	t.Cleanup(func() { conn.CloseNow() })
	return conn
}

func sendSignal(t *testing.T, conn *websocket.Conn, body string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	if err := conn.Write(ctx, websocket.MessageText, []byte(body)); err != nil {
		t.Fatalf("write signaling message: %v", err)
	}
}

func receiveSignal(t *testing.T, conn *websocket.Conn) wireMessage {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), testTimeout)
	defer cancel()
	var reply wireMessage
	if err := wsjson.Read(ctx, conn, &reply); err != nil {
		t.Fatalf("read signaling message: %v", err)
	}
	return reply
}

func createSignalingRoom(t *testing.T, conn *websocket.Conn) wireMessage {
	t.Helper()
	sendSignal(t, conn, `{"type":"create"}`)
	got := receiveSignal(t, conn)
	if got.Type != "joined" || got.PeerID < 2 || got.Peers == nil || len(got.Peers) != 0 ||
		!regexp.MustCompile(`^[A-Z2-7]{8}$`).MatchString(got.RoomCode) {
		t.Fatalf("create room: got %+v, want valid code, peer ID and empty roster", got)
	}
	return got
}

func joinSignalingRoom(t *testing.T, conn *websocket.Conn, code string, roster ...int32) wireMessage {
	t.Helper()
	sendSignal(t, conn, joinRoomRequest(code))
	got := receiveSignal(t, conn)
	if got.Type != "joined" || got.RoomCode != code || got.PeerID < 2 ||
		slices.Contains(roster, got.PeerID) || !slices.Equal(got.Peers, roster) {
		t.Fatalf("join room %s: got %+v, want new peer ID and roster %v", code, got, roster)
	}
	return got
}

func expectPeerEvent(t *testing.T, conn *websocket.Conn, kind string, id int32) {
	t.Helper()
	if got := receiveSignal(t, conn); got.Type != kind || got.PeerID != id {
		t.Fatalf("membership event: got %+v, want %s for peer %d", got, kind, id)
	}
}

func expectSignalError(t *testing.T, conn *websocket.Conn, code string) {
	t.Helper()
	if got := receiveSignal(t, conn); got.Type != "error" || got.Code != code {
		t.Fatalf("signaling error: got %+v, want %s", got, code)
	}
}

func joinRoomRequest(code string) string {
	return fmt.Sprintf(`{"type":"join","room_code":%q}`, code)
}

func negotiation(kind string, to int32, payload string) string {
	return fmt.Sprintf(`{"type":%q,"to":%d,"attempt":7,"payload":%s}`, kind, to, payload)
}
