package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const turnLifetime = 4 * time.Hour

type turnCredential struct {
	URL      string `json:"url"`
	Username string `json:"username"`
	Password string `json:"password"`
}

type turnIssuer struct {
	url           string
	secret        []byte
	invite        string
	requireInvite bool
	instance      string
	nextAdmission time.Time
}

func loadTURN(url, credentialsDir string, requireInvite bool) (*turnIssuer, error) {
	if url == "" {
		return nil, nil
	}
	if credentialsDir == "" {
		return nil, fmt.Errorf("TURN requires a systemd credentials directory (CREDENTIALS_DIRECTORY)")
	}
	readCredential := func(names ...string) (string, error) {
		var raw []byte
		var err error
		for _, name := range names {
			raw, err = os.ReadFile(filepath.Join(credentialsDir, name))
			if err == nil {
				break
			}
		}
		if err != nil {
			return "", err
		}
		value := strings.TrimSpace(string(raw))
		decoded, err := hex.DecodeString(value)
		if err != nil || len(decoded) < 24 || len(value) > 128 {
			return "", fmt.Errorf("invalid %s credential", names[0])
		}
		return value, nil
	}
	secret, err := readCredential("turn-secret")
	if err != nil {
		return nil, err
	}
	invite := ""
	if requireInvite {
		invite, err = readCredential("invite-token", "playtest-invite")
		if err != nil {
			return nil, err
		}
	}
	var instance [16]byte
	if _, err := rand.Read(instance[:]); err != nil {
		return nil, err
	}
	return &turnIssuer{
		url:           url,
		secret:        []byte(secret),
		invite:        invite,
		requireInvite: requireInvite,
		instance:      hex.EncodeToString(instance[:]),
	}, nil
}

func (t *turnIssuer) accepts(invite string) bool {
	return subtle.ConstantTimeCompare([]byte(invite), []byte(t.invite)) == 1
}

// Admission runs under the signaling server's membership lock.
// Allow a burst of 12 authenticated attempts and replenish one every 5 seconds.
func (t *turnIssuer) allowAdmission(now time.Time) bool {
	const interval = 5 * time.Second
	if t.nextAdmission.After(now.Add(11 * interval)) {
		return false
	}
	if t.nextAdmission.Before(now) {
		t.nextAdmission = now
	}
	t.nextAdmission = t.nextAdmission.Add(interval)
	return true
}

func (t *turnIssuer) issue(now time.Time, id peerID) *turnCredential {
	username := fmt.Sprintf("%d:%s-%d", now.Add(turnLifetime).Unix(), t.instance, id)
	// coturn's TURN REST API uses Base64-encoded HMAC-SHA1.
	mac := hmac.New(sha1.New, t.secret)
	mac.Write([]byte(username))
	return &turnCredential{
		URL:      t.url,
		Username: username,
		Password: base64.StdEncoding.EncodeToString(mac.Sum(nil)),
	}
}
