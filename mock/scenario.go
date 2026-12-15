package main

import (
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
)

// Scenario is the scripted conversation, shared with the load generator: the mock reads
// the replies from it, k6 reads the user turns and the expected markers.
type Scenario struct {
	Name      string            `json:"name"`
	Variables map[string]string `json:"variables"`
	Steps     []Step            `json:"steps"`

	vars map[string]*regexp.Regexp
}

type Step struct {
	ID     int       `json:"id"`
	User   string    `json:"user"`
	Match  string    `json:"match"`
	Reply  string    `json:"reply"`
	Expect []string  `json:"expect"`
	Tool   *ToolSpec `json:"tool,omitempty"`

	match string
}

// ToolSpec describes the tool call the mock makes in a step. Name is the tool it prefers;
// when the platform names the tool differently, the mock takes the one tool offered whose
// name contains "order", else the first. Argument is the parameter it prefers for Value.
type ToolSpec struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Argument    string `json:"argument"`
	Value       string `json:"value"`
}

func loadScenario(path string) (*Scenario, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return parseScenario(b)
}

func parseScenario(b []byte) (*Scenario, error) {
	var s Scenario
	if err := json.Unmarshal(b, &s); err != nil {
		return nil, err
	}
	if len(s.Steps) == 0 {
		return nil, fmt.Errorf("scenario %q has no steps", s.Name)
	}
	if len(s.Steps) >= maxSteps {
		return nil, fmt.Errorf("scenario %q has %d steps, at most %d supported", s.Name, len(s.Steps), maxSteps-1)
	}
	s.vars = map[string]*regexp.Regexp{}
	for name, expr := range s.Variables {
		re, err := regexp.Compile("(?i)" + expr)
		if err != nil {
			return nil, fmt.Errorf("variable %s: %w", name, err)
		}
		s.vars[name] = re
	}
	for i := range s.Steps {
		st := &s.Steps[i]
		if st.ID != i+1 {
			return nil, fmt.Errorf("step %d has id %d, ids must be 1..n in order", i+1, st.ID)
		}
		st.match = strings.ToLower(st.Match)
		if st.match == "" {
			return nil, fmt.Errorf("step %d has no match text", st.ID)
		}
	}
	return &s, nil
}

// --- the request, as far as the mock needs it ---------------------------------------

type chatRequest struct {
	Model     string    `json:"model"`
	Stream    bool      `json:"stream"`
	Messages  []message `json:"messages"`
	Tools     []toolDef `json:"tools"`
	Functions []funcDef `json:"functions"`
}

type message struct {
	Role    string          `json:"role"`
	Content json.RawMessage `json:"content"`
}

type toolDef struct {
	Type     string  `json:"type"`
	Function funcDef `json:"function"`
}

type funcDef struct {
	Name        string          `json:"name"`
	Description string          `json:"description"`
	Parameters  json.RawMessage `json:"parameters"`
}

// text returns a message's content whether it is a string or a list of content parts.
func (m message) text() string {
	if len(m.Content) == 0 || string(m.Content) == "null" {
		return ""
	}
	var s string
	if err := json.Unmarshal(m.Content, &s); err == nil {
		return s
	}
	var parts []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if err := json.Unmarshal(m.Content, &parts); err == nil {
		var b strings.Builder
		for _, p := range parts {
			b.WriteString(p.Text)
			b.WriteString("\n")
		}
		return b.String()
	}
	return string(m.Content)
}

// --- deciding the answer -------------------------------------------------------------

type decision struct {
	step     int    // 0: the last user message matched no step
	text     string // the answer, when it is not a tool call
	toolName string // set when the answer is a tool call
	toolArgs string
	legacy   bool // the request offered "functions", not "tools": answer with function_call
	toolDone bool // a tool result came back in this request
	missing  bool // the answer needed a value the conversation did not contain
	noTool   bool // the step needs a tool, but the request offered none
}

var fieldRes sync.Map // field name -> *regexp.Regexp

var placeholder = regexp.MustCompile(`\{([A-Za-z0-9_.]+)\}`)

// decide is stateless: everything comes from the request. The step is the one whose match
// text appears in the last user message (the latest occurrence wins, for platforms that
// paste history into one prompt). Variables are taken from the whole conversation, so a
// platform that drops history gets "UNKNOWN" back where the order number should be.
func (s *Scenario) decide(req *chatRequest, toolURLBase string, ov toolOverride) decision {
	lastUser := -1
	for i := len(req.Messages) - 1; i >= 0; i-- {
		if req.Messages[i].Role == "user" {
			lastUser = i
			break
		}
	}
	if lastUser < 0 {
		return decision{text: "[S0] I did not find a user message."}
	}
	userText := strings.ToLower(req.Messages[lastUser].text())
	var step *Step
	best := -1
	for i := range s.Steps {
		if at := strings.LastIndex(userText, s.Steps[i].match); at > best {
			best, step = at, &s.Steps[i]
		}
	}
	if step == nil {
		return decision{text: "[S0] I did not understand that."}
	}
	d := decision{step: step.ID}

	values := map[string]string{}
	for name, re := range s.vars {
		for _, m := range req.Messages {
			if all := re.FindAllStringSubmatch(m.text(), -1); len(all) > 0 {
				values[name] = all[len(all)-1][1]
			}
		}
	}

	// A tool result after the last user message means this is the second call of the
	// tool step: answer with the result.
	var toolText strings.Builder
	for _, m := range req.Messages[lastUser+1:] {
		t := m.text()
		if m.Role == "tool" || m.Role == "function" || strings.Contains(t, "TOOLREF-") {
			d.toolDone = true
			toolText.WriteString(t)
			toolText.WriteString("\n")
		}
	}

	render := func(tpl string) string {
		return placeholder.ReplaceAllStringFunc(tpl, func(ph string) string {
			key := ph[1 : len(ph)-1]
			if field, ok := strings.CutPrefix(key, "tool."); ok {
				if v := toolField(toolText.String(), field); v != "" {
					return v
				}
				d.missing = true
				return "UNKNOWN"
			}
			if v, ok := values[key]; ok {
				return v
			}
			d.missing = true
			return "UNKNOWN"
		})
	}

	if step.Tool != nil && !d.toolDone {
		value := render(step.Tool.Value)
		toolURL := strings.TrimRight(toolURLBase, "/") + "/tools/orders/" + value
		fns := make([]funcDef, 0, len(req.Tools)+len(req.Functions))
		for _, t := range req.Tools {
			fns = append(fns, t.Function)
		}
		if len(fns) == 0 && len(req.Functions) > 0 {
			fns = req.Functions
			d.legacy = true
		}
		fn, ok := pickTool(fns, step.Tool.Name, ov.name)
		if !ok {
			d.noTool = true
			d.text = fmt.Sprintf("[S%d] I cannot look up order %s: no tool was offered to me.", step.ID, value)
			return d
		}
		d.toolName = fn.Name
		if ov.args != "" {
			d.toolArgs = strings.NewReplacer("{value}", value, "{tool_url}", toolURL).Replace(ov.args)
		} else {
			d.toolArgs = buildArgs(fn, step.Tool.Argument, value, toolURL)
		}
		return d
	}
	d.text = render(step.Reply)
	return d
}

func pickTool(fns []funcDef, preferred, forced string) (funcDef, bool) {
	if len(fns) == 0 {
		return funcDef{}, false
	}
	if forced != "" {
		for _, f := range fns {
			if f.Name == forced {
				return f, true
			}
		}
		return funcDef{}, false
	}
	for _, f := range fns {
		if f.Name == preferred {
			return f, true
		}
	}
	for _, f := range fns {
		if strings.Contains(strings.ToLower(f.Name), "order") {
			return f, true
		}
	}
	// A generic fetch tool (a "url" parameter) can reach the order endpoint too.
	for _, f := range fns {
		var schema struct {
			Properties map[string]json.RawMessage `json:"properties"`
		}
		if json.Unmarshal(f.Parameters, &schema) == nil {
			if _, ok := schema.Properties["url"]; ok {
				return f, true
			}
		}
	}
	return fns[0], true
}

// buildArgs fills the tool's own parameter schema: the preferred argument, or any
// parameter that looks like an order id, gets the value; a URL parameter gets the tool's
// URL (for generic fetch tools). With no recognisable parameter the first one gets the value.
func buildArgs(fn funcDef, preferred, value, toolURL string) string {
	var schema struct {
		Properties map[string]struct {
			Type any `json:"type"`
		} `json:"properties"`
		Required []string `json:"required"`
	}
	_ = json.Unmarshal(fn.Parameters, &schema)
	typed := func(name string) any {
		if p, ok := schema.Properties[name]; ok {
			if t, _ := p.Type.(string); t == "integer" || t == "number" {
				if n, err := strconv.ParseInt(value, 10, 64); err == nil {
					return n
				}
			}
		}
		return value
	}
	names := make([]string, 0, len(schema.Properties))
	for n := range schema.Properties {
		names = append(names, n)
	}
	sort.Strings(names)
	args := map[string]any{}
	for _, n := range names {
		ln := strings.ToLower(n)
		switch {
		case n == preferred:
			args[n] = typed(n)
		case strings.Contains(ln, "url") || ln == "uri" || ln == "href":
			args[n] = toolURL
		case strings.Contains(ln, "order") || ln == "id" || strings.HasSuffix(ln, "_id"):
			args[n] = typed(n)
		}
	}
	if len(args) == 0 {
		switch {
		case len(schema.Required) > 0:
			args[schema.Required[0]] = typed(schema.Required[0])
		case len(names) > 0:
			args[names[0]] = typed(names[0])
		default:
			args[preferred] = value
		}
	}
	b, _ := json.Marshal(args)
	return string(b)
}

// toolField finds "field": "value" in the tool result, also when the platform passed the
// JSON on as an escaped string.
func toolField(text, field string) string {
	re, ok := fieldRes.Load(field)
	if !ok {
		re, _ = fieldRes.LoadOrStore(field,
			regexp.MustCompile(`\\*"`+regexp.QuoteMeta(field)+`\\*"\s*:\s*\\*"([^"\\]*)`))
	}
	if m := re.(*regexp.Regexp).FindStringSubmatch(text); m != nil {
		return m[1]
	}
	return ""
}
