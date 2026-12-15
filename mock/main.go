// workflow-mock: a scripted, OpenAI-compatible LLM plus the one tool the scenario uses,
// so that conversational platforms can be load-tested without a real model and every
// platform gets exactly the same answers.
//
// The LLM side is stateless: it reads the step from the last user message and the order
// number from the conversation history the platform sent, so a platform that loses
// history is caught (the answer then says UNKNOWN). In the tool step it answers with an
// OpenAI tool call; once the tool result comes back it answers with text built from it.
//
//	POST /v1/chat/completions    JSON, or SSE when "stream": true; "tools" and legacy "functions"
//	GET  /v1/models
//	GET  /tools/orders/{id}      the tool: order status as JSON, with a unique reference
//	POST /tools/orders           the same, id from {"order_id": "..."}
//	GET  /metrics                Prometheus text format
//	POST /admin/config?delay_ms=&jitter_ms=&chunk_ms=&tool_delay_ms=   change timing live
//	GET  /healthz
//
// Environment: MOCK_ADDR (:11434), MOCK_SCENARIO (scenario/order-support.json),
// MOCK_DELAY_MS (0, time to first token of every LLM answer), MOCK_JITTER_MS (0),
// MOCK_CHUNK_MS (0, streaming: gap between tokens), MOCK_TOOL_DELAY_MS (0),
// MOCK_PUBLIC_URL (base URL for URL-style tool arguments; default: the Host the platform
// used), MOCK_TOOL_NAME and MOCK_TOOL_ARGS (force the tool and its arguments; the
// arguments template may use {value} and {tool_url}), MOCK_LOG_MISSES (1: log requests
// whose answer lacks something, to see what a platform sent).
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"math/rand/v2"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

const maxSteps = 16

type toolOverride struct{ name, args string }

type counters [maxSteps]atomic.Int64

func (c *counters) add(step int, n int64) {
	if step < 0 || step >= maxSteps {
		step = 0
	}
	c[step].Add(n)
}

var (
	scenario *Scenario
	override toolOverride
	public   string
	// MOCK_LOG_MISSES=1: log every request whose answer lacks something (UNKNOWN, no tool,
	// no matching step), to see what a platform sent.
	logMisses bool

	delayMs     atomic.Int64
	jitterMs    atomic.Int64
	chunkMs     atomic.Int64
	toolDelayMs atomic.Int64

	inFlight    atomic.Int64
	inFlightMax atomic.Int64
	llmTotal    atomic.Int64
	streamed    atomic.Int64
	badRequests atomic.Int64
	lateMicros  atomic.Int64

	llmByStep      counters // requests per scenario step (0 = unmatched)
	bytesByStep    counters // request body bytes per step: how much history the platform sends
	messagesByStep counters // messages per request, summed per step
	missingByStep  counters // answers with UNKNOWN in them: history or tool result lost
	toolCalls      atomic.Int64
	toolResults    atomic.Int64
	toolNotOffered atomic.Int64

	toolRequests atomic.Int64
	toolBad      atomic.Int64

	started = time.Now()
)

func envInt(name string, def int64) int64 {
	if v := os.Getenv(name); v != "" {
		if n, err := strconv.ParseInt(v, 10, 64); err == nil {
			return n
		}
	}
	return def
}

func wait(base *atomic.Int64, jitter int64) time.Duration {
	d := base.Load()
	if jitter > 0 {
		d += rand.Int64N(2*jitter+1) - jitter
	}
	return time.Duration(max(d, 0)) * time.Millisecond
}

func sleepCtx(r *http.Request, d time.Duration) bool {
	if d <= 0 {
		return true
	}
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
		return true
	case <-r.Context().Done():
		return false
	}
}

func track() func() {
	n := inFlight.Add(1)
	for {
		m := inFlightMax.Load()
		if n <= m || inFlightMax.CompareAndSwap(m, n) {
			break
		}
	}
	return func() { inFlight.Add(-1) }
}

// --- LLM ---------------------------------------------------------------------------------

type toolCallOut struct {
	Index    *int   `json:"index,omitempty"`
	ID       string `json:"id,omitempty"`
	Type     string `json:"type,omitempty"`
	Function struct {
		Name      string `json:"name,omitempty"`
		Arguments string `json:"arguments"`
	} `json:"function"`
}

type msgOut struct {
	Role         string        `json:"role,omitempty"`
	Content      *string       `json:"content"`
	ToolCalls    []toolCallOut `json:"tool_calls,omitempty"`
	FunctionCall *struct {
		Name      string `json:"name"`
		Arguments string `json:"arguments"`
	} `json:"function_call,omitempty"`
}

type usage struct {
	Prompt     int `json:"prompt_tokens"`
	Completion int `json:"completion_tokens"`
	Total      int `json:"total_tokens"`
}

func chatCompletions(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	defer track()()
	begin := time.Now()
	n := llmTotal.Add(1)

	body, err := io.ReadAll(io.LimitReader(r.Body, 64<<20))
	var req chatRequest
	if err == nil {
		err = json.Unmarshal(body, &req)
	}
	if err != nil {
		badRequests.Add(1)
		http.Error(w, `{"error":{"message":"bad json"}}`, http.StatusBadRequest)
		return
	}
	base := public
	if base == "" {
		base = "http://" + r.Host
	}
	d := scenario.decide(&req, base, override)
	llmByStep.add(d.step, 1)
	bytesByStep.add(d.step, int64(len(body)))
	messagesByStep.add(d.step, int64(len(req.Messages)))
	if d.missing {
		missingByStep.add(d.step, 1)
	}
	if logMisses && (d.missing || d.noTool || d.step == 0) {
		log.Printf("step %d missing=%v no_tool=%v request: %.6000s", d.step, d.missing, d.noTool, body)
	}
	if d.toolDone {
		toolResults.Add(1)
	}
	if d.noTool {
		toolNotOffered.Add(1)
	}
	if d.toolName != "" {
		toolCalls.Add(1)
	}

	model := req.Model
	if model == "" {
		model = "mock-1"
	}
	id := fmt.Sprintf("chatcmpl-%d", n)
	callID := fmt.Sprintf("call_%d", n)
	u := usage{Prompt: len(body) / 4, Completion: len(d.text)/4 + len(d.toolArgs)/4 + 1}
	u.Total = u.Prompt + u.Completion

	delay := wait(&delayMs, jitterMs.Load())
	if !sleepCtx(r, delay) {
		return
	}
	lateMicros.Add(time.Since(begin).Microseconds() - delay.Microseconds())

	if req.Stream {
		streamed.Add(1)
		stream(w, r, id, callID, model, d, u)
		return
	}

	msg := msgOut{Role: "assistant"}
	finish := "stop"
	switch {
	case d.toolName != "" && d.legacy:
		msg.FunctionCall = &struct {
			Name      string `json:"name"`
			Arguments string `json:"arguments"`
		}{d.toolName, d.toolArgs}
		finish = "function_call"
	case d.toolName != "":
		tc := toolCallOut{ID: callID, Type: "function"}
		tc.Function.Name, tc.Function.Arguments = d.toolName, d.toolArgs
		msg.ToolCalls = []toolCallOut{tc}
		finish = "tool_calls"
	default:
		text := d.text
		msg.Content = &text
	}
	out, _ := json.Marshal(map[string]any{
		"id": id, "object": "chat.completion", "created": time.Now().Unix(), "model": model,
		"choices": []any{map[string]any{"index": 0, "message": msg, "finish_reason": finish}},
		"usage":   u,
	})
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

// SSE in OpenAI's shape. Text: role first, then one chunk per word (chunkMs apart), then
// finish_reason with usage, then [DONE]. Tool call: the call's id and name, then its
// arguments, then finish_reason "tool_calls".
func stream(w http.ResponseWriter, r *http.Request, id, callID, model string, d decision, u usage) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	created := time.Now().Unix()
	send := func(delta any, finish any, withUsage bool) {
		chunk := map[string]any{
			"id": id, "object": "chat.completion.chunk", "created": created, "model": model,
			"choices": []any{map[string]any{"index": 0, "delta": delta, "finish_reason": finish}},
		}
		if withUsage {
			chunk["usage"] = u
		}
		b, _ := json.Marshal(chunk)
		w.Write([]byte("data: "))
		w.Write(b)
		w.Write([]byte("\n\n"))
		flusher.Flush()
	}

	switch {
	case d.toolName != "" && d.legacy:
		send(map[string]any{"role": "assistant", "content": nil,
			"function_call": map[string]any{"name": d.toolName, "arguments": ""}}, nil, false)
		send(map[string]any{"function_call": map[string]any{"arguments": d.toolArgs}}, nil, false)
		send(map[string]any{}, "function_call", true)
	case d.toolName != "":
		zero := 0
		first := toolCallOut{Index: &zero, ID: callID, Type: "function"}
		first.Function.Name = d.toolName
		send(map[string]any{"role": "assistant", "content": nil, "tool_calls": []toolCallOut{first}}, nil, false)
		args := toolCallOut{Index: &zero}
		args.Function.Arguments = d.toolArgs
		send(map[string]any{"tool_calls": []toolCallOut{args}}, nil, false)
		send(map[string]any{}, "tool_calls", true)
	default:
		send(map[string]any{"role": "assistant", "content": ""}, nil, false)
		words := strings.SplitAfter(d.text, " ")
		gap := time.Duration(chunkMs.Load()) * time.Millisecond
		for i, word := range words {
			send(map[string]any{"content": word}, nil, false)
			if i < len(words)-1 && !sleepCtx(r, gap) {
				return
			}
		}
		send(map[string]any{}, "stop", true)
	}
	w.Write([]byte("data: [DONE]\n\n"))
	flusher.Flush()
}

func models(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	fmt.Fprint(w, `{"object":"list","data":[{"id":"mock-1","object":"model","owned_by":"benchmark"}]}`)
}

// --- the tool ----------------------------------------------------------------------------

var orderID = regexp.MustCompile(`^[0-9]{1,12}$`)

func orders(w http.ResponseWriter, r *http.Request) {
	defer track()()
	id := r.PathValue("id")
	if id == "" && r.Method == http.MethodPost {
		var body map[string]any
		_ = json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&body)
		for _, k := range []string{"order_id", "orderId", "order", "id"} {
			if v, ok := body[k]; ok {
				id = strings.TrimSpace(fmt.Sprint(v))
				break
			}
		}
	}
	if id == "" {
		id = r.URL.Query().Get("order_id")
	}
	if !orderID.MatchString(id) {
		toolBad.Add(1)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusNotFound)
		fmt.Fprintf(w, `{"error":"unknown order","order_id":%q}`, id)
		return
	}
	n := toolRequests.Add(1)
	if !sleepCtx(r, wait(&toolDelayMs, 0)) {
		return
	}
	w.Header().Set("Content-Type", "application/json")
	fmt.Fprintf(w, `{"order_id":%q,"status":"in transit","carrier":"ParcelCo","eta":"2026-12-18","ref":"TOOLREF-%s-%d"}`,
		id, id, n)
}

// --- operations --------------------------------------------------------------------------

func metrics(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	g := func(name, typ string, v any) { fmt.Fprintf(w, "# TYPE %s %s\n%s %v\n", name, typ, name, v) }
	g("mock_in_flight", "gauge", inFlight.Load())
	g("mock_in_flight_max", "gauge", inFlightMax.Load())
	g("mock_llm_requests_total", "counter", llmTotal.Load())
	g("mock_llm_streamed_total", "counter", streamed.Load())
	g("mock_llm_bad_requests_total", "counter", badRequests.Load())
	g("mock_llm_late_seconds_total", "counter", float64(lateMicros.Load())/1e6)
	g("mock_tool_calls_issued_total", "counter", toolCalls.Load())
	g("mock_tool_results_received_total", "counter", toolResults.Load())
	g("mock_tool_not_offered_total", "counter", toolNotOffered.Load())
	g("mock_tool_requests_total", "counter", toolRequests.Load())
	g("mock_tool_bad_requests_total", "counter", toolBad.Load())
	perStep := func(name string, c *counters) {
		fmt.Fprintf(w, "# TYPE %s counter\n", name)
		for i := 0; i <= len(scenario.Steps); i++ {
			fmt.Fprintf(w, "%s{step=\"%d\"} %d\n", name, i, c[i].Load())
		}
	}
	perStep("mock_llm_step_requests_total", &llmByStep)
	perStep("mock_llm_step_request_bytes_total", &bytesByStep)
	perStep("mock_llm_step_messages_total", &messagesByStep)
	perStep("mock_llm_step_missing_total", &missingByStep)
	g("mock_delay_ms", "gauge", delayMs.Load())
	g("mock_chunk_ms", "gauge", chunkMs.Load())
	g("mock_tool_delay_ms", "gauge", toolDelayMs.Load())
	g("mock_uptime_seconds", "gauge", time.Since(started).Seconds())
}

func admin(w http.ResponseWriter, r *http.Request) {
	set := func(key string, v *atomic.Int64) {
		if s := r.URL.Query().Get(key); s != "" {
			if n, err := strconv.ParseInt(s, 10, 64); err == nil && n >= 0 {
				v.Store(n)
			}
		}
	}
	set("delay_ms", &delayMs)
	set("jitter_ms", &jitterMs)
	set("chunk_ms", &chunkMs)
	set("tool_delay_ms", &toolDelayMs)
	if r.URL.Query().Get("reset_max") != "" {
		inFlightMax.Store(inFlight.Load())
	}
	fmt.Fprintf(w, "delay_ms=%d jitter_ms=%d chunk_ms=%d tool_delay_ms=%d\n",
		delayMs.Load(), jitterMs.Load(), chunkMs.Load(), toolDelayMs.Load())
}

func newMux() *http.ServeMux {
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/chat/completions", chatCompletions)
	mux.HandleFunc("/chat/completions", chatCompletions)
	mux.HandleFunc("GET /v1/models", models)
	mux.HandleFunc("GET /models", models)
	mux.HandleFunc("GET /tools/orders/{id}", orders)
	mux.HandleFunc("POST /tools/orders", orders)
	mux.HandleFunc("GET /metrics", metrics)
	mux.HandleFunc("POST /admin/config", admin)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprint(w, "ok") })
	return mux
}

func main() {
	path := os.Getenv("MOCK_SCENARIO")
	if path == "" {
		path = "scenario/order-support.json"
	}
	var err error
	if scenario, err = loadScenario(path); err != nil {
		log.Fatalf("scenario %s: %v", path, err)
	}
	delayMs.Store(envInt("MOCK_DELAY_MS", 0))
	jitterMs.Store(envInt("MOCK_JITTER_MS", 0))
	chunkMs.Store(envInt("MOCK_CHUNK_MS", 0))
	toolDelayMs.Store(envInt("MOCK_TOOL_DELAY_MS", 0))
	override = toolOverride{name: os.Getenv("MOCK_TOOL_NAME"), args: os.Getenv("MOCK_TOOL_ARGS")}
	public = os.Getenv("MOCK_PUBLIC_URL")
	logMisses = os.Getenv("MOCK_LOG_MISSES") == "1"
	addr := os.Getenv("MOCK_ADDR")
	if addr == "" {
		addr = ":11434"
	}
	srv := &http.Server{
		Addr:              addr,
		Handler:           newMux(),
		ReadHeaderTimeout: 30 * time.Second,
		IdleTimeout:       300 * time.Second,
	}
	log.Printf("workflow-mock on %s: scenario %q (%d steps), delay %d ms, tool delay %d ms",
		addr, scenario.Name, len(scenario.Steps), delayMs.Load(), toolDelayMs.Load())
	log.Fatal(srv.ListenAndServe())
}
