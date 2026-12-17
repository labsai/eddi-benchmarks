package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

const orderTool = `{"type":"function","function":{"name":"lookup_order","description":"x",
  "parameters":{"type":"object","properties":{"order_id":{"type":"string"}},"required":["order_id"]}}}`

func setup(t *testing.T) *httptest.Server {
	t.Helper()
	s, err := loadScenario("../scenario/order-support.json")
	if err != nil {
		t.Fatal(err)
	}
	scenario = s
	override = toolOverride{}
	public = ""
	srv := httptest.NewServer(newMux())
	t.Cleanup(srv.Close)
	return srv
}

type msg = map[string]any

func post(t *testing.T, srv *httptest.Server, messages []msg, tools string, stream bool) map[string]any {
	t.Helper()
	body := map[string]any{"model": "mock-1", "messages": messages, "stream": stream}
	if tools != "" {
		var ts []any
		if err := json.Unmarshal([]byte("["+tools+"]"), &ts); err != nil {
			t.Fatal(err)
		}
		body["tools"] = ts
	}
	b, _ := json.Marshal(body)
	res, err := http.Post(srv.URL+"/v1/chat/completions", "application/json", strings.NewReader(string(b)))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if stream {
		return collect(t, res.Body)
	}
	var out struct {
		Choices []struct {
			Message      map[string]any `json:"message"`
			FinishReason string         `json:"finish_reason"`
		} `json:"choices"`
	}
	if err := json.NewDecoder(res.Body).Decode(&out); err != nil {
		t.Fatal(err)
	}
	m := out.Choices[0].Message
	m["finish_reason"] = out.Choices[0].FinishReason
	return m
}

// collect folds an SSE stream back into one message, the way a client would.
func collect(t *testing.T, r io.Reader) map[string]any {
	t.Helper()
	var content, name, args, id, finish string
	sc := bufio.NewScanner(r)
	for sc.Scan() {
		line, ok := strings.CutPrefix(sc.Text(), "data: ")
		if !ok || line == "[DONE]" {
			continue
		}
		var c struct {
			Choices []struct {
				Delta struct {
					Content   *string `json:"content"`
					ToolCalls []struct {
						ID       string `json:"id"`
						Function struct{ Name, Arguments string }
					} `json:"tool_calls"`
				} `json:"delta"`
				FinishReason *string `json:"finish_reason"`
			} `json:"choices"`
		}
		if err := json.Unmarshal([]byte(line), &c); err != nil {
			t.Fatalf("bad chunk %q: %v", line, err)
		}
		d := c.Choices[0].Delta
		if d.Content != nil {
			content += *d.Content
		}
		for _, tc := range d.ToolCalls {
			id += tc.ID
			name += tc.Function.Name
			args += tc.Function.Arguments
		}
		if f := c.Choices[0].FinishReason; f != nil {
			finish = *f
		}
	}
	m := map[string]any{"content": content, "finish_reason": finish}
	if name != "" {
		m["tool_calls"] = []any{map[string]any{"id": id, "function": map[string]any{"name": name, "arguments": args}}}
	}
	return m
}

// run plays the whole scenario like a platform with memory and native tool calling.
func run(t *testing.T, srv *httptest.Server, stream bool) {
	history := []msg{{"role": "system", "content": "You are a support agent."}}
	for _, st := range scenario.Steps {
		history = append(history, msg{"role": "user", "content": strings.ReplaceAll(st.User, "{order}", "483920")})
		m := post(t, srv, history, orderTool, stream)
		if st.Tool != nil {
			if m["finish_reason"] != "tool_calls" {
				t.Fatalf("step %d: want tool call, got %v", st.ID, m)
			}
			tc := m["tool_calls"].([]any)[0].(map[string]any)
			fn := tc["function"].(map[string]any)
			if fn["name"] != "lookup_order" || fn["arguments"] != `{"order_id":"483920"}` {
				t.Fatalf("step %d: tool call %v", st.ID, fn)
			}
			res, err := http.Get(srv.URL + "/tools/orders/483920")
			if err != nil {
				t.Fatal(err)
			}
			result, _ := io.ReadAll(res.Body)
			res.Body.Close()
			history = append(history,
				msg{"role": "assistant", "content": nil, "tool_calls": []any{tc}},
				msg{"role": "tool", "tool_call_id": tc["id"], "content": string(result)})
			m = post(t, srv, history, orderTool, stream)
		}
		text, _ := m["content"].(string)
		for _, e := range st.Expect {
			if want := strings.ReplaceAll(e, "{order}", "483920"); !strings.Contains(text, want) {
				t.Fatalf("step %d: %q lacks %q", st.ID, text, want)
			}
		}
		if strings.Contains(text, "UNKNOWN") {
			t.Fatalf("step %d: %q", st.ID, text)
		}
		history = append(history, msg{"role": "assistant", "content": text})
	}
}

func TestScenarioJSON(t *testing.T)   { run(t, setup(t), false) }
func TestScenarioStream(t *testing.T) { run(t, setup(t), true) }

func TestLostHistoryShows(t *testing.T) {
	srv := setup(t)
	m := post(t, srv, []msg{{"role": "user", "content": "That is later than promised. What can you offer me?"}}, "", false)
	if text := m["content"].(string); !strings.HasPrefix(text, "[S4]") || !strings.Contains(text, "UNKNOWN") {
		t.Fatalf("got %q", text)
	}
}

func TestNoToolOffered(t *testing.T) {
	srv := setup(t)
	m := post(t, srv, []msg{
		{"role": "user", "content": "The order number is 111222."},
		{"role": "user", "content": "Can you check where the order is right now?"},
	}, "", false)
	if text := m["content"].(string); !strings.Contains(text, "no tool was offered") {
		t.Fatalf("got %q", text)
	}
}

func TestURLTool(t *testing.T) {
	srv := setup(t)
	other := `{"type":"function","function":{"name":"session_status","parameters":{"type":"object","properties":{}}}}`
	fetch := `{"type":"function","function":{"name":"web_fetch","parameters":{"type":"object",
	  "properties":{"url":{"type":"string"},"maxChars":{"type":"number"}},"required":["url"]}}}`
	m := post(t, srv, []msg{
		{"role": "user", "content": "The order number is 111222."},
		{"role": "user", "content": "Can you check where the order is right now?"},
	}, other+","+fetch, false)
	fn := m["tool_calls"].([]any)[0].(map[string]any)["function"].(map[string]any)
	if fn["name"] != "web_fetch" || fn["arguments"] != `{"url":"`+srv.URL+`/tools/orders/111222"}` {
		t.Fatalf("got %v", fn)
	}
}

func TestIntegerArgAndOtherName(t *testing.T) {
	srv := setup(t)
	tool := `{"type":"function","function":{"name":"getOrderStatus","parameters":{"type":"object",
	  "properties":{"orderNumber":{"type":"integer"}}}}}`
	m := post(t, srv, []msg{{"role": "user", "content": "The order number is 111222. Can you check where the order is right now?"}}, tool, false)
	fn := m["tool_calls"].([]any)[0].(map[string]any)["function"].(map[string]any)
	if fn["name"] != "getOrderStatus" || fn["arguments"] != `{"orderNumber":111222}` {
		t.Fatalf("got %v", fn)
	}
}

func TestToolEndpoint(t *testing.T) {
	srv := setup(t)
	res, _ := http.Post(srv.URL+"/tools/orders", "application/json", strings.NewReader(`{"order_id":777}`))
	b, _ := io.ReadAll(res.Body)
	if res.StatusCode != 200 || !strings.Contains(string(b), `"ref":"TOOLREF-777-`) {
		t.Fatalf("%d %s", res.StatusCode, b)
	}
	res, _ = http.Get(srv.URL + "/tools/orders/abc")
	if res.StatusCode != 404 {
		t.Fatalf("want 404, got %d", res.StatusCode)
	}
}

func TestEscapedToolResult(t *testing.T) {
	if v := toolField(`{\"status\": \"in transit\", \"ref\":\"TOOLREF-1-2\"}`, "ref"); v != "TOOLREF-1-2" {
		t.Fatalf("got %q", v)
	}
}

// postRaw sends any request body and returns the raw response body.
func postRaw(t *testing.T, srv *httptest.Server, body string) string {
	t.Helper()
	res, err := http.Post(srv.URL+"/v1/chat/completions", "application/json", strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return string(b)
}

// metricValues reads /metrics into name{labels} -> value.
func metricValues(t *testing.T, srv *httptest.Server) map[string]float64 {
	t.Helper()
	res, err := http.Get(srv.URL + "/metrics")
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	out := map[string]float64{}
	sc := bufio.NewScanner(res.Body)
	for sc.Scan() {
		var name string
		var v float64
		if line := sc.Text(); line != "" && !strings.HasPrefix(line, "#") {
			if _, err := fmt.Sscanf(line, "%s %g", &name, &v); err == nil {
				out[name] = v
			}
		}
	}
	return out
}

const legacyFn = `{"name":"lookup_order","parameters":{"type":"object","properties":{"order_id":{"type":"string"}}}}`

func TestLegacyFunctions(t *testing.T) {
	srv := setup(t)
	msgs := `[{"role":"user","content":"The order number is 111222."},{"role":"user","content":"Can you check where the order is right now?"}]`
	var out struct {
		Choices []struct {
			Message struct {
				FunctionCall struct{ Name, Arguments string } `json:"function_call"`
			} `json:"message"`
			FinishReason string `json:"finish_reason"`
		} `json:"choices"`
	}
	body := postRaw(t, srv, `{"messages":`+msgs+`,"functions":[`+legacyFn+`]}`)
	if err := json.Unmarshal([]byte(body), &out); err != nil {
		t.Fatal(err)
	}
	c := out.Choices[0]
	if c.FinishReason != "function_call" || c.Message.FunctionCall.Name != "lookup_order" || c.Message.FunctionCall.Arguments != `{"order_id":"111222"}` {
		t.Fatalf("JSON: got %s", body)
	}
	stream := postRaw(t, srv, `{"stream":true,"messages":`+msgs+`,"functions":[`+legacyFn+`]}`)
	for _, want := range []string{`"function_call":{"arguments":"","name":"lookup_order"}`, `{\"order_id\":\"111222\"}`, `"finish_reason":"function_call"`, "data: [DONE]"} {
		if !strings.Contains(stream, want) {
			t.Fatalf("stream lacks %s:\n%s", want, stream)
		}
	}
}

func TestContentParts(t *testing.T) {
	srv := setup(t)
	body := postRaw(t, srv, `{"messages":[{"role":"user","content":[{"type":"text","text":"The order number is 333444."}]}]}`)
	if !strings.Contains(body, "[S2] Thank you. I have noted order 333444.") {
		t.Fatalf("got %s", body)
	}
}

// Some platforms paste the history into one prompt: the latest step mentioned wins, and the
// order number still comes from the earlier text.
func TestHistoryInOnePrompt(t *testing.T) {
	srv := setup(t)
	prompt := "User: Hello, I need help with one of my orders.\nUser: The order number is 555666.\nUser: That is later than promised. What can you offer me?"
	b, _ := json.Marshal(map[string]any{"messages": []msg{{"role": "user", "content": prompt}}})
	body := postRaw(t, srv, string(b))
	if !strings.Contains(body, "[S4] I am sorry about the delay of order 555666.") {
		t.Fatalf("got %s", body)
	}
}

func TestUnmatchedStep(t *testing.T) {
	srv := setup(t)
	before := metricValues(t, srv)
	body := postRaw(t, srv, `{"messages":[{"role":"user","content":"What is the weather like?"}]}`)
	if !strings.Contains(body, "[S0]") {
		t.Fatalf("got %s", body)
	}
	if d := metricValues(t, srv)[`mock_llm_step_requests_total{step="0"}`] - before[`mock_llm_step_requests_total{step="0"}`]; d != 1 {
		t.Fatalf("unmatched counter moved by %v", d)
	}
}

func TestToolOverride(t *testing.T) {
	srv := setup(t)
	override = toolOverride{name: "web_fetch", args: `{"url":"{tool_url}","note":"{value}"}`}
	t.Cleanup(func() { override = toolOverride{} })
	fetch := `{"type":"function","function":{"name":"web_fetch","parameters":{"type":"object","properties":{"url":{"type":"string"}}}}}`
	m := post(t, srv, []msg{{"role": "user", "content": "The order number is 777888. Can you check where the order is right now?"}}, orderTool+","+fetch, false)
	fn := m["tool_calls"].([]any)[0].(map[string]any)["function"].(map[string]any)
	if fn["name"] != "web_fetch" || fn["arguments"] != `{"url":"`+srv.URL+`/tools/orders/777888","note":"777888"}` {
		t.Fatalf("got %v", fn)
	}
}

// The counters the report is built on: one whole conversation must count exactly 6 LLM
// requests (2 in step 3), 1 tool call issued, 1 tool result received, 1 tool request and
// nothing missing.
func TestMetricsForOneConversation(t *testing.T) {
	srv := setup(t)
	before := metricValues(t, srv)
	run(t, srv, false)
	after := metricValues(t, srv)
	want := map[string]float64{
		"mock_llm_requests_total": 6, "mock_tool_calls_issued_total": 1, "mock_tool_results_received_total": 1,
		"mock_tool_requests_total": 1, "mock_tool_not_offered_total": 0, "mock_llm_bad_requests_total": 0,
		`mock_llm_step_requests_total{step="0"}`: 0, `mock_llm_step_requests_total{step="1"}`: 1,
		`mock_llm_step_requests_total{step="3"}`: 2, `mock_llm_step_requests_total{step="5"}`: 1,
		`mock_llm_step_missing_total{step="4"}`: 0,
	}
	for k, v := range want {
		if d := after[k] - before[k]; d != v {
			t.Errorf("%s moved by %v, want %v", k, d, v)
		}
	}
	if after[`mock_llm_step_messages_total{step="5"}`]-before[`mock_llm_step_messages_total{step="5"}`] != 12 {
		t.Errorf("step 5 should have carried 12 messages (system, 4 turns, tool call and result, turn 5)")
	}
}

func TestAdminDelayAndReset(t *testing.T) {
	srv := setup(t)
	admin := func(q string) {
		res, err := http.Post(srv.URL+"/admin/config?"+q, "text/plain", nil)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
	}
	admin("delay_ms=60")
	t.Cleanup(func() { admin("delay_ms=0") })
	begin := time.Now()
	postRaw(t, srv, `{"messages":[{"role":"user","content":"Hello, I need help with one of my orders."}]}`)
	if d := time.Since(begin); d < 60*time.Millisecond {
		t.Fatalf("answered after %v, want at least 60 ms", d)
	}
	admin("delay_ms=0&reset_max=1")
	if m := metricValues(t, srv); m["mock_in_flight_max"] != m["mock_in_flight"] || m["mock_delay_ms"] != 0 {
		t.Fatalf("after reset: in_flight_max %v, in_flight %v, delay %v", m["mock_in_flight_max"], m["mock_in_flight"], m["mock_delay_ms"])
	}
}
