// fakeplatform stands in for the five platforms, to test the benchmark itself. It speaks
// each platform's API the way k6/workflow.js uses it, keeps every conversation in memory,
// and runs it against the mock as a real platform would: the history goes along with
// every LLM request, and when the model asks for the tool, the tool is called and its
// result handed back.
//
// Faults can be switched on, to prove that the benchmark's checks catch them:
//
//	none           a correct platform
//	drop_history   sends the model only the system prompt and the current message
//	wrong_history  sends a history whose order number is not the conversation's
//	no_tool        offers the model no tool
//	fake_tool      answers the model's tool call itself, without calling the tool
//	http500        fails the fourth turn of every conversation with HTTP 500
//	empty          answers the second turn of every conversation with an empty text
//
//	POST /fake/fault?mode=...   switch the fault (for every API at once)
//	GET  /fake/stats            sessions and turns seen, per API
//
// The APIs: EDDI (POST /agents/{id}/start, POST /agents/{conv}, POST
// /agents/{conv}/endConversation), Dify (POST /v1/chat-messages, streaming or blocking),
// n8n (POST /webhook/order-support), Rasa (POST /webhooks/rest/webhook) and OpenClaw
// (POST /v1/chat/completions with a session in "user").
//
// Environment: FAKE_ADDR (127.0.0.1:18099), MOCK_URL (http://127.0.0.1:11434).
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const system = "You are the customer support assistant of an online shop. Answer briefly. Use the lookup_order tool to find out where an order is."

var toolDef = json.RawMessage(`{"type":"function","function":{"name":"lookup_order",
  "description":"Look up the shipping status of an order by its order number.",
  "parameters":{"type":"object","properties":{"order_id":{"type":"string","description":"The order number, digits only"}},"required":["order_id"]}}}`)

type message struct {
	Role       string     `json:"role"`
	Content    *string    `json:"content"`
	ToolCalls  []toolCall `json:"tool_calls,omitempty"`
	ToolCallID string     `json:"tool_call_id,omitempty"`
}

type toolCall struct {
	ID       string `json:"id"`
	Type     string `json:"type"`
	Function struct {
		Name      string `json:"name"`
		Arguments string `json:"arguments"`
	} `json:"function"`
}

type session struct {
	mu      sync.Mutex
	history []message
	turns   int
}

var (
	mockURL  string
	fault    atomic.Value // string
	sessions sync.Map     // key -> *session
	nextID   atomic.Int64
	client   = &http.Client{Timeout: 30 * time.Second}

	statsMu sync.Mutex
	stats   = map[string]map[string]int{} // api -> sessions/turns
)

func str(s string) *string { return &s }

func count(api, what string) {
	statsMu.Lock()
	defer statsMu.Unlock()
	if stats[api] == nil {
		stats[api] = map[string]int{}
	}
	stats[api][what]++
}

func get(api, key string) *session {
	s, loaded := sessions.LoadOrStore(api+"/"+key, &session{})
	if !loaded {
		count(api, "sessions")
	}
	return s.(*session)
}

var digits = regexp.MustCompile(`\d{6}`)

// turn runs one user message through the conversation: LLM, tool if asked, LLM again.
// It returns the answer and the HTTP status the platform's API should answer with.
func turn(api, key, text string) (string, int) {
	s := get(api, key)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.turns++
	count(api, "turns")
	mode, _ := fault.Load().(string)
	switch {
	case mode == "http500" && s.turns == 4:
		return "", http.StatusInternalServerError
	case mode == "empty" && s.turns == 2:
		return "", http.StatusOK
	}
	s.history = append(s.history, message{Role: "user", Content: str(text)})
	start := len(s.history) - 1 // this turn's messages start here
	for i := 0; i < 5; i++ {
		msgs := []message{{Role: "system", Content: str(system)}}
		switch mode {
		case "drop_history":
			msgs = append(msgs, s.history[start:]...)
		case "wrong_history":
			for j, m := range s.history {
				if j < start && m.Content != nil {
					m.Content = str(digits.ReplaceAllString(*m.Content, "999999"))
				}
				msgs = append(msgs, m)
			}
		default:
			msgs = append(msgs, s.history...)
		}
		req := map[string]any{"model": "mock-1", "messages": msgs}
		if mode != "no_tool" {
			req["tools"] = []json.RawMessage{toolDef}
		}
		reply, err := llm(req)
		if err != nil {
			log.Printf("llm: %v", err)
			return "", http.StatusBadGateway
		}
		if len(reply.ToolCalls) == 0 {
			answer := ""
			if reply.Content != nil {
				answer = *reply.Content
			}
			s.history = append(s.history, message{Role: "assistant", Content: str(answer)})
			return answer, http.StatusOK
		}
		s.history = append(s.history, message{Role: "assistant", ToolCalls: reply.ToolCalls})
		for _, tc := range reply.ToolCalls {
			s.history = append(s.history, message{Role: "tool", ToolCallID: tc.ID, Content: str(runTool(tc, mode))})
		}
	}
	return "", http.StatusInternalServerError
}

func llm(req map[string]any) (message, error) {
	b, _ := json.Marshal(req)
	res, err := client.Post(mockURL+"/v1/chat/completions", "application/json", bytes.NewReader(b))
	if err != nil {
		return message{}, err
	}
	defer res.Body.Close()
	var out struct {
		Choices []struct {
			Message message `json:"message"`
		} `json:"choices"`
	}
	if err := json.NewDecoder(res.Body).Decode(&out); err != nil || len(out.Choices) == 0 {
		return message{}, fmt.Errorf("bad answer from the mock (HTTP %d): %v", res.StatusCode, err)
	}
	return out.Choices[0].Message, nil
}

func runTool(tc toolCall, mode string) string {
	var args struct {
		OrderID any `json:"order_id"`
	}
	_ = json.Unmarshal([]byte(tc.Function.Arguments), &args)
	id := fmt.Sprint(args.OrderID)
	if mode == "fake_tool" {
		return fmt.Sprintf(`{"order_id":%q,"status":"in transit","carrier":"ParcelCo","eta":"2026-12-18","ref":"REF-%s"}`, id, id)
	}
	res, err := client.Get(mockURL + "/tools/orders/" + id)
	if err != nil {
		return fmt.Sprintf(`{"error":%q}`, err.Error())
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return string(b)
}

// --- the platforms' APIs -----------------------------------------------------------------

func readJSON(r *http.Request, v any) bool {
	return json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(v) == nil
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func bearer(w http.ResponseWriter, r *http.Request) bool {
	if !strings.HasPrefix(r.Header.Get("Authorization"), "Bearer ") || len(r.Header.Get("Authorization")) < 8 {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"message": "missing token"})
		return false
	}
	return true
}

func eddiStart(w http.ResponseWriter, r *http.Request) {
	conv := fmt.Sprintf("conv-%d", nextID.Add(1))
	get("eddi", conv)
	w.Header().Set("Location", fmt.Sprintf("http://%s/agents/%s/conversations/%s", r.Host, r.PathValue("id"), conv))
	w.WriteHeader(http.StatusCreated)
}

func eddiSay(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Input string `json:"input"`
	}
	if !readJSON(r, &in) {
		writeJSON(w, http.StatusBadRequest, nil)
		return
	}
	answer, status := turn("eddi", r.PathValue("conv"), in.Input)
	if status != http.StatusOK {
		writeJSON(w, status, map[string]string{"error": "failed"})
		return
	}
	writeJSON(w, status, map[string]any{"conversationOutputs": []any{
		map[string]any{"input": in.Input, "output": []any{map[string]string{"type": "text", "text": answer}}}}})
}

func dify(w http.ResponseWriter, r *http.Request) {
	if !bearer(w, r) {
		return
	}
	var in struct {
		Query          string `json:"query"`
		ConversationID string `json:"conversation_id"`
		ResponseMode   string `json:"response_mode"`
	}
	if !readJSON(r, &in) {
		writeJSON(w, http.StatusBadRequest, nil)
		return
	}
	conv := in.ConversationID
	if conv == "" {
		conv = fmt.Sprintf("dify-%d", nextID.Add(1))
	}
	answer, status := turn("dify", conv, in.Query)
	if status != http.StatusOK {
		writeJSON(w, status, map[string]string{"message": "failed"})
		return
	}
	if in.ResponseMode == "blocking" {
		writeJSON(w, status, map[string]string{"answer": answer, "conversation_id": conv})
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	event := func(v map[string]any) {
		v["conversation_id"] = conv
		b, _ := json.Marshal(v)
		fmt.Fprintf(w, "data: %s\n\n", b)
	}
	event(map[string]any{"event": "agent_thought", "thought": ""})
	for _, word := range strings.SplitAfter(answer, " ") {
		if word != "" {
			event(map[string]any{"event": "agent_message", "answer": word})
		}
	}
	event(map[string]any{"event": "message_end"})
}

func n8n(w http.ResponseWriter, r *http.Request) {
	var in struct {
		SessionID string `json:"sessionId"`
		Message   string `json:"message"`
	}
	if !readJSON(r, &in) {
		writeJSON(w, http.StatusBadRequest, nil)
		return
	}
	answer, status := turn("n8n", in.SessionID, in.Message)
	writeJSON(w, status, map[string]string{"output": answer})
}

func rasa(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Sender  string `json:"sender"`
		Message string `json:"message"`
	}
	if !readJSON(r, &in) {
		writeJSON(w, http.StatusBadRequest, nil)
		return
	}
	answer, status := turn("rasa", in.Sender, in.Message)
	if status != http.StatusOK {
		writeJSON(w, status, map[string]string{"error": "failed"})
		return
	}
	out := []map[string]string{}
	if answer != "" {
		out = append(out, map[string]string{"recipient_id": in.Sender, "text": answer})
	}
	writeJSON(w, status, out)
}

func openclaw(w http.ResponseWriter, r *http.Request) {
	if !bearer(w, r) {
		return
	}
	var in struct {
		User     string `json:"user"`
		Messages []struct {
			Role    string `json:"role"`
			Content string `json:"content"`
		} `json:"messages"`
	}
	if !readJSON(r, &in) || len(in.Messages) == 0 {
		writeJSON(w, http.StatusBadRequest, nil)
		return
	}
	answer, status := turn("openclaw", in.User, in.Messages[len(in.Messages)-1].Content)
	writeJSON(w, status, map[string]any{"choices": []any{map[string]any{"index": 0,
		"message": map[string]string{"role": "assistant", "content": answer}, "finish_reason": "stop"}}})
}

func main() {
	mockURL = strings.TrimRight(os.Getenv("MOCK_URL"), "/")
	if mockURL == "" {
		mockURL = "http://127.0.0.1:11434"
	}
	addr := os.Getenv("FAKE_ADDR")
	if addr == "" {
		addr = "127.0.0.1:18099"
	}
	fault.Store("none")
	mux := http.NewServeMux()
	mux.HandleFunc("POST /agents/{id}/start", eddiStart)
	mux.HandleFunc("POST /agents/{conv}", eddiSay)
	mux.HandleFunc("POST /agents/{conv}/endConversation", func(w http.ResponseWriter, r *http.Request) {
		sessions.Delete("eddi/" + r.PathValue("conv"))
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("POST /v1/chat-messages", dify)
	mux.HandleFunc("POST /webhook/order-support", n8n)
	mux.HandleFunc("POST /webhooks/rest/webhook", rasa)
	mux.HandleFunc("POST /v1/chat/completions", openclaw)
	mux.HandleFunc("POST /fake/fault", func(w http.ResponseWriter, r *http.Request) {
		mode := r.URL.Query().Get("mode")
		switch mode {
		case "none", "drop_history", "wrong_history", "no_tool", "fake_tool", "http500", "empty":
			fault.Store(mode)
			fmt.Fprintln(w, "fault", mode)
		default:
			http.Error(w, "unknown mode", http.StatusBadRequest)
		}
	})
	mux.HandleFunc("GET /fake/stats", func(w http.ResponseWriter, _ *http.Request) {
		statsMu.Lock()
		defer statsMu.Unlock()
		writeJSON(w, http.StatusOK, stats)
	})
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprint(w, "ok") })
	log.Printf("fakeplatform on %s, mock %s", addr, mockURL)
	log.Fatal(http.ListenAndServe(addr, mux))
}
