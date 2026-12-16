// Package interop exercises the built Swift CLI with the official MCP Go client.
// INVARIANT: Every server uses an explicit synthetic container and loopback-only HTTP.
// WHY: An independent SDK catches wire disagreements the Swift fixtures cannot.
package interop

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/jsonrpc"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Run swift build in the Ballast MCP package, then go test -count=1 in Tests/Interop.
func TestBallastMCP(t *testing.T) {
	binary := os.Getenv("BALLAST_MCP_BIN")
	if binary == "" {
		binary = "../../.build/debug/ballast-mcp"
	}
	if _, err := os.Stat(binary); err != nil {
		t.Fatal("Build ballast-mcp first or set BALLAST_MCP_BIN")
	}
	for _, version := range []string{"2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"} {
		for _, mode := range []string{"stdio", "http"} {
			t.Run(version+"/"+mode, func(t *testing.T) {
				ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
				defer cancel()
				transport, calendar := fixture(t, ctx, binary, mode)
				checkClient(t, ctx, version, transport, calendar)
			})
		}
	}
}

func fixture(t *testing.T, ctx context.Context, binary, mode string) (mcp.Transport, string) {
	t.Helper()
	root := t.TempDir()
	container := filepath.Join(root, "Documents")
	write := func(path, data string) {
		name := filepath.Join(container, path)
		if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("config/ballast-config.json", `{"scopes":{"ballastMCP":true},"sleepGoalHours":6.75}`)
	calendar := filepath.Join(container, "training/calendar.json")
	grant(t, calendar, "privateAccess", "settingsRead")
	args := []string{"--container", container, "--agent-id", "fixture"}
	if mode == "stdio" {
		return &mcp.CommandTransport{Command: exec.CommandContext(ctx, binary, args...)}, calendar
	}
	return loopback(t, ctx, binary, args, filepath.Join(root, "credential")), calendar
}

func grant(t *testing.T, calendar string, capabilities ...string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(calendar), 0700); err != nil {
		t.Fatal(err)
	}
	caps, err := json.Marshal(capabilities)
	if err != nil {
		t.Fatal(err)
	}
	data := `{
		"revision":0,"programs":[],"entries":[],"receipts":[],"submitted":{},
		"ownerID":"00000000-0000-4000-8000-000000000001",
		"agentGrants":{"fixture":{"agentID":"fixture","id":"00000000-0000-4000-8000-000000000002",
			"capabilities":` + string(caps) + `}}
	}`
	if err := os.WriteFile(calendar, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

func checkClient(t *testing.T, ctx context.Context, version string, transport mcp.Transport, calendar string) {
	t.Helper()
	client := mcp.NewClient(&mcp.Implementation{Name: "fixture", Version: "1"}, nil)
	session, err := client.Connect(ctx, transport, &mcp.ClientSessionOptions{ProtocolVersion: version})
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	init := session.InitializeResult()
	if init.ProtocolVersion != version || init.ServerInfo == nil || init.ServerInfo.Name != "ballast-mcp" {
		t.Fatal("wrong MCP version or server identity")
	}
	if version == "2026-07-28" {
		info, err := session.Discover(ctx, nil)
		if err != nil || info.CacheScope != "private" || info.TTLMs != 0 {
			t.Fatalf("discovery must be private and immediately stale, error %v", err)
		}
	}
	list, err := session.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	if version == "2026-07-28" && (list.CacheScope != "private" || list.TTLMs != 0) {
		t.Fatal("listing must be private and immediately stale")
	}
	for _, tool := range list.Tools {
		if tool.Name != "get_sync_status" {
			t.Fatalf("unexpected tool %q", tool.Name)
		}
		if tool.Annotations == nil || !tool.Annotations.ReadOnlyHint {
			t.Fatalf("unexpected write capability %q", tool.Name)
		}
	}
	if len(list.Tools) != 1 {
		t.Fatalf("expected one settings tool, got %d", len(list.Tools))
	}
	read := &mcp.CallToolParams{Name: "get_sync_status", Arguments: map[string]bool{"include_config": true}}
	result, err := session.CallTool(ctx, read)
	if err != nil || result.IsError || len(result.Content) != 1 {
		t.Fatalf("synthetic read failed, error %v", err)
	}
	text, ok := result.Content[0].(*mcp.TextContent)
	var settings struct {
		Config struct{ SleepGoalHours float64 }
	}
	if !ok || json.Unmarshal([]byte(text.Text), &settings) != nil || settings.Config.SleepGoalHours != 6.75 {
		t.Fatal("fixture setting did not round-trip")
	}

	// Upgrade the synthetic grant while the client remains connected.
	grant(t, calendar, "privateAccess", "settingsRead", "recoveryRead", "workoutsRead", "sync", "trainingRead", "trainingWrite")
	checkCoach(t, ctx, session)

	// A previously discovered tool must not remain callable after access disappears.
	if err := os.Remove(calendar); err != nil {
		t.Fatal(err)
	}
	_, err = session.CallTool(ctx, read)
	var denied *jsonrpc.Error
	if !errors.As(err, &denied) || denied.Code != -32602 {
		t.Fatalf("revoked tool must be unavailable, error %v", err)
	}
	list, err = session.ListTools(ctx, nil)
	if err != nil || len(list.Tools) != 0 {
		t.Fatalf("expected an empty list after revocation, error %v", err)
	}
}

func checkCoach(t *testing.T, ctx context.Context, session *mcp.ClientSession) {
	t.Helper()
	list, err := session.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, tool := range list.Tools {
		names = append(names, tool.Name)
	}
	slices.Sort(names)
	if !slices.Equal(names, []string{"apply_training_change", "get_sync_status", "get_workouts",
		"preview_training_change", "read_health", "read_training", "request_ballast_sync"}) {
		t.Fatalf("unexpected tools %v", names)
	}
	type fields = map[string]any
	call := func(name string, args fields) fields {
		t.Helper()
		result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: args})
		if err != nil || result.IsError {
			t.Fatalf("%s failed, error %v", name, err)
		}
		data, ok := result.StructuredContent.(fields)
		if !ok {
			t.Fatalf("%s expected structured content", name)
		}
		return data
	}
	if _, present := call("get_sync_status", fields{})["config"]; present {
		t.Fatal("settings should be opt-in")
	}
	call("read_health", fields{"view": "daily", "days": 1})
	call("get_workouts", fields{"limit": 1})
	call("request_ballast_sync", fields{"change_id": "00000000-0000-4000-8000-000000000003"})
	const change = "00000000-0000-4000-8000-000000000004"
	slot := fields{
		"id": "00000000-0000-4000-8000-000000000005", "title": "Fixture run", "activity": "running",
		"day": time.Now().UTC().AddDate(0, 0, 1).Format(time.DateOnly), "time": "08:00", "time_zone": "UTC",
		"kind": "singleGoal", "goal": fields{"goal_kind": "timeSeconds", "goal_value": 1200},
	}
	calendar := call("read_training", fields{"view": "context"})
	preview := call("preview_training_change", fields{
		"base_revision": calendar["revision"], "change_id": change, "actions": []fields{{"kind": "put", "slot": slot}},
	})
	draft, ok := preview["draft_id"].(string)
	if !ok || draft == "" {
		t.Fatal("preview did not return a draft")
	}
	receipt := call("apply_training_change", fields{"draft_id": draft})
	if receipt["status"] != "queued" || receipt["id"] != change {
		t.Fatal("draft did not queue the previewed change")
	}
	status := call("read_training", fields{"view": "status", "change_id": change})
	if len(status) != 1 || status["status"] != "queued" {
		t.Fatal("unexpected decision for queued change")
	}
}

func loopback(t *testing.T, ctx context.Context, binary string, args []string, file string) mcp.Transport {
	t.Helper()
	if err := exec.CommandContext(ctx, binary, "--agent-id", "fixture", "--issue-token", file).Run(); err != nil {
		t.Fatal(err)
	}
	token, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	server := exec.CommandContext(ctx, binary, append(args, "--http", "127.0.0.1:0", "--token-file", file)...)
	stderr, err := server.StderrPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := server.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = server.Process.Kill(); _ = server.Wait() })
	ready, err := bufio.NewReader(stderr).ReadString('\n')
	host := regexp.MustCompile(`127\.0\.0\.1:[0-9]+`).FindString(ready)
	if err != nil || host == "" {
		t.Fatal("private endpoint did not report a bound loopback port")
	}
	return &mcp.StreamableClientTransport{
		Endpoint: "http://" + host + "/mcp", DisableStandaloneSSE: true, MaxRetries: -1,
		HTTPClient: &http.Client{Transport: localBearer{host, string(token), &http.Transport{}}},
	}
}

type localBearer struct {
	host, token string
	transport   *http.Transport
}

func (b localBearer) RoundTrip(req *http.Request) (*http.Response, error) {
	if req.URL.Scheme != "http" || req.URL.Host != b.host || req.URL.Path != "/mcp" {
		return nil, errors.New("unexpected MCP destination")
	}
	req = req.Clone(req.Context())
	req.Header.Set("Authorization", "Bearer "+b.token)
	return b.transport.RoundTrip(req)
}
