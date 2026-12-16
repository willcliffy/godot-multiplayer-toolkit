package main

import (
	"bytes"
	"encoding/json"
	"io"
	"regexp"
	"unicode/utf8"
)

const (
	defaultMaxRoomMembers = 6
	minRoomMembers        = 2
	maxAllowedRoomMembers = 32
	maxInboundSize        = 64 << 10
	roomCodeBytes         = 5
)

var roomCodePattern = regexp.MustCompile(`^[A-Z2-7]{8}$`)

type peerID int32

// A room owns its membership, indexed by the server-assigned peer ID.
type room struct {
	code  string
	peers map[peerID]*peer
}

// A peer is one room membership. Its connection handler owns the transport
// and writes messages from outbound. Room routing only queues messages.
type peer struct {
	id       peerID
	room     *room
	cancel   func()
	outbound chan message
}

// message is the server's JSON envelope. A roster pointer lets joined include
// an empty array while omitting the field from other responses.
type message struct {
	Type     string          `json:"type"`
	RoomCode string          `json:"room_code,omitempty"`
	PeerID   peerID          `json:"peer_id,omitempty"`
	Peers    *[]peerID       `json:"peers,omitempty"`
	From     peerID          `json:"from,omitempty"`
	To       peerID          `json:"to,omitempty"`
	Attempt  int32           `json:"attempt,omitempty"`
	Payload  json.RawMessage `json:"payload,omitempty"`
	Code     string          `json:"code,omitempty"`
	TURN     *turnCredential `json:"turn,omitempty"`
}

type request struct {
	kind     string
	roomCode string
	invite   string
	to       peerID
	attempt  int32
	payload  json.RawMessage
}

func parseRequest(data []byte) (request, bool) {
	fields := decodeObject(data)
	kind, ok := readField[string](fields, "type")
	if !ok {
		return request{}, false
	}
	switch kind {
	case "create":
		invite, valid := admissionInvite(fields, 1)
		return request{kind: kind, invite: invite}, valid
	case "join":
		code, hasCode := readField[string](fields, "room_code")
		invite, valid := admissionInvite(fields, 2)
		return request{kind: kind, roomCode: code, invite: invite},
			valid && hasCode && roomCodePattern.MatchString(code)
	case "offer", "answer", "candidate":
		to, hasTo := readField[peerID](fields, "to")
		attempt, hasAttempt := readField[int32](fields, "attempt")
		payload := fields["payload"]
		return request{kind: kind, to: to, attempt: attempt, payload: payload},
			len(fields) == 4 && hasTo && to >= 2 && hasAttempt && attempt > 0 &&
				validNegotiationPayload(kind, payload)
	default:
		return request{}, false
	}
}

func admissionInvite(fields map[string]json.RawMessage, required int) (string, bool) {
	if _, present := fields["invite"]; !present {
		return "", len(fields) == required
	}
	invite, valid := readField[string](fields, "invite")
	return invite, valid && len(invite) <= 128 && len(fields) == required+1
}

func validNegotiationPayload(kind string, payload json.RawMessage) bool {
	fields := decodeObject(payload)
	if kind == "candidate" {
		_, hasMid := readField[string](fields, "mid")
		index, hasIndex := readField[int32](fields, "mline_index")
		candidate, hasCandidate := readField[string](fields, "candidate")
		return len(fields) == 3 && hasMid && hasIndex && index >= 0 &&
			hasCandidate && candidate != ""
	}
	sdp, hasSDP := readField[string](fields, "sdp")
	return len(fields) == 1 && hasSDP && sdp != ""
}

func readField[T any](fields map[string]json.RawMessage, key string) (T, bool) {
	var value T
	raw, found := fields[key]
	valid := found && !bytes.Equal(raw, []byte("null")) && json.Unmarshal(raw, &value) == nil
	return value, valid
}

// decodeObject accepts exactly one object with unique, case-sensitive keys.
func decodeObject(data []byte) map[string]json.RawMessage {
	if !utf8.Valid(data) {
		return nil
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	if token, err := decoder.Token(); err != nil || token != json.Delim('{') {
		return nil
	}
	fields := make(map[string]json.RawMessage)
	for decoder.More() {
		token, err := decoder.Token()
		if err != nil {
			return nil
		}
		key := token.(string)
		if _, exists := fields[key]; exists {
			return nil
		}
		var raw json.RawMessage
		if err := decoder.Decode(&raw); err != nil {
			return nil
		}
		fields[key] = raw
	}
	if _, err := decoder.Token(); err != nil {
		return nil
	}
	if _, err := decoder.Token(); err != io.EOF {
		return nil
	}
	return fields
}
