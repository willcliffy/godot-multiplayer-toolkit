package main

import (
	"crypto/rand"
	"encoding/base32"
	"math"
	"slices"
	"time"
)

var roomCodeEncoding = base32.StdEncoding.WithPadding(base32.NoPadding)

// handleRequest serializes admission, notifications, and routing so queued
// events always reflect the order of membership changes.
func (s *signalingServer) handleRequest(p *peer, req request) {
	s.mu.Lock()
	defer s.mu.Unlock()

	var code string
	switch req.kind {
	case "create", "join":
		code = s.admit(p, req)
	default:
		code = s.forward(p, req)
	}
	if code != "" {
		p.send(message{Type: "error", Code: code})
	}
}

func (s *signalingServer) admit(p *peer, req request) string {
	if p.room != nil {
		return "already_in_room"
	}
	if s.lastID == math.MaxInt32 {
		return "internal_error"
	}
	now := time.Now()
	if s.turn != nil {
		if s.turn.requireInvite && !s.turn.accepts(req.invite) {
			return "invite_required"
		}
		if !s.turn.allowAdmission(now) {
			return "rate_limited"
		}
	}
	r := s.rooms[req.roomCode]
	if req.kind == "create" {
		r = s.createRoom()
		if r == nil {
			return "internal_error"
		}
	}
	if r == nil {
		return "room_not_found"
	}
	if len(r.peers) >= s.maxPeers {
		return "room_full"
	}

	s.lastID++
	p.id = s.lastID
	p.room = r
	roster := make([]peerID, 0, len(r.peers))
	for id, existing := range r.peers {
		roster = append(roster, id)
		existing.send(message{Type: "peer_joined", PeerID: p.id})
	}
	slices.Sort(roster)
	r.peers[p.id] = p
	joined := message{Type: "joined", RoomCode: r.code, PeerID: p.id, Peers: &roster}
	if s.turn != nil {
		joined.TURN = s.turn.issue(now, p.id)
	}
	p.send(joined)
	return ""
}

func (s *signalingServer) createRoom() *room {
	for {
		var random [roomCodeBytes]byte
		if _, err := rand.Read(random[:]); err != nil {
			return nil
		}
		code := roomCodeEncoding.EncodeToString(random[:])
		if _, exists := s.rooms[code]; !exists {
			r := &room{code: code, peers: make(map[peerID]*peer)}
			s.rooms[code] = r
			return r
		}
	}
}

func (s *signalingServer) forward(p *peer, req request) string {
	if p.room == nil {
		return "not_in_room"
	}
	target := p.room.peers[req.to]
	if target == nil || target == p {
		return "peer_not_found"
	}
	if !target.send(message{
		Type: req.kind, From: p.id, To: req.to, Attempt: req.attempt, Payload: req.payload,
	}) {
		return "peer_not_found"
	}
	return ""
}

func (s *signalingServer) remove(p *peer) {
	s.mu.Lock()
	defer s.mu.Unlock()

	r := p.room
	if r == nil {
		return
	}
	delete(r.peers, p.id)
	if len(r.peers) == 0 {
		delete(s.rooms, r.code)
		return
	}
	for _, remaining := range r.peers {
		remaining.send(message{Type: "peer_left", PeerID: p.id})
	}
}

func (p *peer) send(out message) bool {
	select {
	case p.outbound <- out:
		return true
	default:
		// Disconnect slow consumers so one peer cannot stall room operations.
		p.cancel()
		return false
	}
}
