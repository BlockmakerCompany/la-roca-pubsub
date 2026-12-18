// ============================================================================
// Module: tests/load/loadgen.go
// Project: La Roca Micro-PubSub
// Responsibility: Reproducible load generator for the BENCHMARK suite.
//
//	Modes:
//	  pub     POST /pub/<topic>          (optional X-Concrete-Block)
//	  mpub    POST /mpub/<topic>         (N newline-delimited lines per request)
//	  batch   GET  /batch/<topic>/<seq>/<n>
//	  sub     GET  /sub/<topic>/<seq>
//	  meta    GET  /meta
//	  state   GET  /state/<block>
//	  preload Publish -count messages before a consumer benchmark
//	  slab    Write 64-byte blocks straight into concrete.data (external writer)
//
//	Every request uses a fresh TCP connection, matching the engine's current
//	one-request-per-connection reactor. Latencies are collected in a compact
//	log-linear histogram (per worker, merged at the end) and reported as
//	p50/p90/p99/p99.9/max. Warm-up requests are excluded from every metric.
//
//	This program is a short-lived test client: it never listens on a port.
// ============================================================================

package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"math/bits"
	"net"
	"os"
	"runtime"
	"runtime/debug"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

// ---------------------------------------------------------------------------
// Modes
// ---------------------------------------------------------------------------
const (
	modePub     = "pub"
	modeMPub    = "mpub"
	modeBatch   = "batch"
	modeSub     = "sub"
	modeMeta    = "meta"
	modeState   = "state"
	modePreload = "preload"
	modeSlab    = "slab"
)

// ---------------------------------------------------------------------------
// Error classes (fixed-size array: no allocation on the hot path)
// ---------------------------------------------------------------------------
const (
	errNone = iota
	errDial
	errWrite
	errRead
	errStatus
	errShortBody
	errTimeout
	errCount
)

var errNames = [errCount]string{
	errNone:      "none",
	errDial:      "dial",
	errWrite:     "write",
	errRead:      "read",
	errStatus:    "http_status",
	errShortBody: "short_body",
	errTimeout:   "read_timeout",
}

// ---------------------------------------------------------------------------
// Configuration
// ---------------------------------------------------------------------------
type config struct {
	mode      string
	addr      string
	topic     string
	conns     int
	duration  time.Duration
	warmup    time.Duration
	payload   int
	batch     int
	blockMin  int
	blockMax  int
	seqBase   uint64
	seqSpan   uint64
	slab      string
	rate      int
	count     int
	maxMsgs   int
	linger0   bool
	readTO    time.Duration
	jsonOut   string
	label     string
	quietFlag bool
}

func (c *config) validate() error {
	switch c.mode {
	case modePub, modeMPub, modeBatch, modeSub, modeMeta, modeState, modePreload, modeSlab:
	default:
		return fmt.Errorf("unknown mode %q", c.mode)
	}
	if c.mode != modeSlab && c.mode != modePreload && c.conns < 1 {
		return fmt.Errorf("-conns must be >= 1")
	}
	if c.duration <= 0 && c.mode != modePreload {
		return fmt.Errorf("-duration must be > 0")
	}
	if c.warmup < 0 {
		return fmt.Errorf("-warmup must be >= 0")
	}
	if c.payload < 1 {
		return fmt.Errorf("-payload must be >= 1")
	}
	if c.mode == modeMPub && c.batch < 1 {
		return fmt.Errorf("-batch must be >= 1 for mpub")
	}
	if c.blockMax > 0 && c.blockMin < 1 {
		return fmt.Errorf("-block-min must be >= 1")
	}
	if c.blockMax > 0 && c.blockMax < c.blockMin {
		return fmt.Errorf("-block-max must be >= -block-min")
	}
	if c.mode == modeSlab && c.slab == "" {
		return fmt.Errorf("-slab is required for slab mode")
	}
	return nil
}

// ---------------------------------------------------------------------------
// Latency histogram: 1 us resolution up to 1 ms, then 4 sub-buckets per
// power of two (<= 25% relative error inside a log bucket).
// ---------------------------------------------------------------------------
const (
	histFine    = 1024
	histBuckets = 2048
)

type histogram struct {
	buckets [histBuckets]uint64
	count   uint64
	maxNS   uint64
	sumNS   uint64
}

func (h *histogram) add(ns uint64) {
	if ns == 0 {
		ns = 1
	}
	if ns > h.maxNS {
		h.maxNS = ns
	}
	h.sumNS += ns
	h.count++
	us := ns / 1000
	if us == 0 {
		us = 1
	}
	if us < histFine {
		h.buckets[us]++
		return
	}
	l := bits.Len64(us) - 1 // >= 10
	sub := (us >> (l - 2)) & 3
	h.buckets[histFine+(l-10)*4+int(sub)]++
}

func bucketUpperUS(idx int) float64 {
	if idx < histFine {
		return float64(idx)
	}
	i := idx - histFine
	l := 10 + i/4
	sub := uint64(i % 4)
	upper := (uint64(1) << l) + ((sub + 1) << (l - 2)) - 1
	return float64(upper)
}

func (h *histogram) percentile(p float64) float64 {
	if h.count == 0 {
		return 0
	}
	target := uint64(float64(h.count)*p + 0.5)
	if target == 0 {
		target = 1
	}
	var acc uint64
	for i, c := range h.buckets {
		acc += c
		if acc >= target {
			return bucketUpperUS(i)
		}
	}
	return float64(h.maxNS) / 1000
}

func (h *histogram) merge(o *histogram) {
	for i := range o.buckets {
		h.buckets[i] += o.buckets[i]
	}
	h.count += o.count
	h.sumNS += o.sumNS
	if o.maxNS > h.maxNS {
		h.maxNS = o.maxNS
	}
}

// ---------------------------------------------------------------------------
// Per-worker statistics
// ---------------------------------------------------------------------------
type stats struct {
	ok        uint64
	errors    uint64
	errKinds  [errCount]uint64
	lastCode  int
	reqBytes  uint64
	respBytes uint64
	histogram histogram
}

func (s *stats) merge(o *stats) {
	s.ok += o.ok
	s.errors += o.errors
	for i := range o.errKinds {
		s.errKinds[i] += o.errKinds[i]
	}
	if o.lastCode != 0 {
		s.lastCode = o.lastCode
	}
	s.reqBytes += o.reqBytes
	s.respBytes += o.respBytes
	s.histogram.merge(&o.histogram)
}

// ---------------------------------------------------------------------------
// Worker
// ---------------------------------------------------------------------------
var (
	seqCounter   atomic.Uint64
	blockCounter atomic.Uint64
	msgsDone     atomic.Uint64
)

type worker struct {
	id    int
	cfg   *config
	req   []byte
	resp  []byte
	body  []byte
	stats stats
}

func newWorker(id int, cfg *config) *worker {
	w := &worker{
		id:   id,
		cfg:  cfg,
		req:  make([]byte, 0, 512),
		resp: make([]byte, 256*1024),
	}
	switch cfg.mode {
	case modePub:
		w.body = make([]byte, cfg.payload)
		for i := range w.body {
			w.body[i] = byte('a' + i%26)
		}
	case modeMPub:
		line := make([]byte, cfg.payload)
		for i := range line {
			line[i] = byte('a' + i%26)
		}
		w.body = make([]byte, 0, cfg.batch*(cfg.payload+1))
		for i := 0; i < cfg.batch; i++ {
			if i > 0 {
				w.body = append(w.body, '\n')
			}
			w.body = append(w.body, line...)
		}
	}
	return w
}

func (w *worker) nextSeq() uint64 {
	if w.cfg.seqSpan == 0 {
		return w.cfg.seqBase
	}
	return w.cfg.seqBase + seqCounter.Add(1)%w.cfg.seqSpan
}

func (w *worker) nextBlock() int {
	if w.cfg.blockMax <= 0 {
		return 0
	}
	span := uint64(w.cfg.blockMax - w.cfg.blockMin + 1)
	return w.cfg.blockMin + int(blockCounter.Add(1)%span)
}

func (w *worker) build() []byte {
	b := w.req[:0]
	switch w.cfg.mode {
	case modePub, modeMPub:
		if w.cfg.mode == modePub {
			b = append(b, "POST /pub/"...)
		} else {
			b = append(b, "POST /mpub/"...)
		}
		b = append(b, w.cfg.topic...)
		b = append(b, " HTTP/1.1\r\nHost: laroca\r\nContent-Length: "...)
		b = strconv.AppendInt(b, int64(len(w.body)), 10)
		b = append(b, "\r\n"...)
		if w.cfg.blockMax > 0 {
			b = append(b, "X-Concrete-Block: "...)
			b = strconv.AppendInt(b, int64(w.nextBlock()), 10)
			b = append(b, "\r\n"...)
		}
		b = append(b, "\r\n"...)
		b = append(b, w.body...)
	case modeBatch:
		b = append(b, "GET /batch/"...)
		b = append(b, w.cfg.topic...)
		b = append(b, '/')
		b = strconv.AppendUint(b, w.nextSeq(), 10)
		b = append(b, '/')
		b = strconv.AppendInt(b, int64(w.cfg.batch), 10)
		b = append(b, " HTTP/1.1\r\nHost: laroca\r\n\r\n"...)
	case modeSub:
		b = append(b, "GET /sub/"...)
		b = append(b, w.cfg.topic...)
		b = append(b, '/')
		b = strconv.AppendUint(b, w.nextSeq(), 10)
		b = append(b, " HTTP/1.1\r\nHost: laroca\r\n\r\n"...)
	case modeMeta:
		b = append(b, "GET /meta HTTP/1.1\r\nHost: laroca\r\n\r\n"...)
	case modeState:
		b = append(b, "GET /state/"...)
		b = strconv.AppendInt(b, int64(w.nextBlock()), 10)
		b = append(b, " HTTP/1.1\r\nHost: laroca\r\n\r\n"...)
	}
	w.req = b
	return b
}

func (w *worker) run(stop *atomic.Int64, collecting *atomic.Bool) {
	for {
		if deadline := stop.Load(); deadline != 0 && time.Now().UnixNano() >= deadline {
			return
		}
		start := time.Now()
		kind, reqB, respB, status := w.doRequest()
		elapsed := uint64(time.Since(start).Nanoseconds())
		if !collecting.Load() {
			continue
		}
		w.stats.reqBytes += uint64(reqB)
		w.stats.respBytes += uint64(respB)
		if kind == errNone {
			w.stats.ok++
			w.stats.histogram.add(elapsed)
			if w.cfg.maxMsgs > 0 {
				msgs := uint64(1)
				if w.cfg.mode == modeMPub {
					msgs = uint64(w.cfg.batch)
				}
				if msgsDone.Add(msgs) >= uint64(w.cfg.maxMsgs) {
					stop.Store(time.Now().UnixNano())
				}
			}
			continue
		}
		w.stats.errors++
		w.stats.errKinds[kind]++
		if status != 0 {
			w.stats.lastCode = status
		}
	}
}

func (w *worker) doRequest() (kind int, reqBytes, respBytes, status int) {
	req := w.build()
	conn, err := net.DialTimeout("tcp", w.cfg.addr, 2*time.Second)
	if err != nil {
		return errDial, len(req), 0, 0
	}
	defer conn.Close()
	if w.cfg.linger0 {
		// Reset instead of FIN so one-request connections never accumulate in
		// TIME_WAIT and exhaust the client's ephemeral port range.
		if tcp, ok := conn.(*net.TCPConn); ok {
			_ = tcp.SetLinger(0)
		}
	}
	_ = conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
	if _, err := conn.Write(req); err != nil {
		return errWrite, len(req), 0, 0
	}
	// Bound the read: under extreme connection churn the Go netpoller can
	// occasionally miss a wake-up and leave a worker parked forever. The
	// deadline turns that into a counted stall instead of a wedged benchmark.
	_ = conn.SetReadDeadline(time.Now().Add(w.cfg.readTO))
	bodyLen, code, err := readResponse(conn, w.resp)
	if err != nil {
		if ne, ok := err.(net.Error); ok && ne.Timeout() {
			return errTimeout, len(req), bodyLen, code
		}
		return errRead, len(req), bodyLen, code
	}
	if code != 200 {
		return errStatus, len(req), bodyLen, code
	}
	if w.cfg.mode == modeState && bodyLen != 64 {
		return errShortBody, len(req), bodyLen, code
	}
	return errNone, len(req), bodyLen, code
}

// readResponse parses one HTTP/1.1 response and returns (body length, status).
func readResponse(conn net.Conn, buf []byte) (bodyLen, status int, err error) {
	total := 0
	headerEnd := -1
	contentLength := -1
	status = -1
	for {
		if total >= len(buf) {
			return 0, status, fmt.Errorf("response overflow (%d bytes)", total)
		}
		n, rerr := conn.Read(buf[total:])
		total += n
		if headerEnd < 0 {
			if idx := bytes.Index(buf[:total], []byte("\r\n\r\n")); idx >= 0 {
				headerEnd = idx + 4
				status = parseStatus(buf[:idx])
				contentLength = parseContentLength(buf[:idx])
			}
		}
		if headerEnd >= 0 && contentLength >= 0 && total >= headerEnd+contentLength {
			return contentLength, status, nil
		}
		if rerr != nil {
			if rerr == io.EOF {
				if headerEnd >= 0 && contentLength < 0 {
					return total - headerEnd, status, nil
				}
				return 0, status, io.ErrUnexpectedEOF
			}
			return 0, status, rerr
		}
	}
}

func parseStatus(head []byte) int {
	line, _, _ := bytes.Cut(head, []byte("\r\n"))
	fields := bytes.Fields(line)
	if len(fields) < 2 {
		return -1
	}
	code, err := strconv.Atoi(string(fields[1]))
	if err != nil {
		return -1
	}
	return code
}

func parseContentLength(head []byte) int {
	for _, line := range bytes.Split(head, []byte("\r\n")) {
		colon := bytes.IndexByte(line, ':')
		if colon < 0 {
			continue
		}
		name := bytes.TrimSpace(line[:colon])
		if bytes.EqualFold(name, []byte("content-length")) {
			n, err := strconv.Atoi(string(bytes.TrimSpace(line[colon+1:])))
			if err != nil {
				return -1
			}
			return n
		}
	}
	return -1
}

// ---------------------------------------------------------------------------
// HTTP load run
// ---------------------------------------------------------------------------
func runHTTP(cfg *config) int {
	workers := make([]*worker, cfg.conns)
	for i := range workers {
		workers[i] = newWorker(i, cfg)
	}

	var stop atomic.Int64
	var collecting atomic.Bool
	var wg sync.WaitGroup
	for _, w := range workers {
		wg.Add(1)
		go func(w *worker) {
			defer wg.Done()
			w.run(&stop, &collecting)
		}(w)
	}

	if cfg.warmup > 0 {
		time.Sleep(cfg.warmup)
	}
	collecting.Store(true)
	start := time.Now()
	time.Sleep(cfg.duration)
	collecting.Store(false)
	stop.Store(time.Now().UnixNano())
	wg.Wait()
	elapsed := time.Since(start).Seconds()

	var agg stats
	for _, w := range workers {
		agg.merge(&w.stats)
	}

	report := buildReport(cfg, &agg, elapsed)
	printReport(cfg, &agg, report)
	if cfg.jsonOut != "" {
		if err := writeJSON(cfg.jsonOut, report); err != nil {
			fmt.Fprintf(os.Stderr, "loadgen: cannot write %s: %v\n", cfg.jsonOut, err)
			return 1
		}
	}
	if agg.errors > 0 {
		return 1
	}
	return 0
}

// ---------------------------------------------------------------------------
// Preload: fill a topic before a consumer benchmark
// ---------------------------------------------------------------------------
func runPreload(cfg *config) int {
	topic := cfg.topic
	line := make([]byte, cfg.payload)
	for i := range line {
		line[i] = byte('a' + i%26)
	}
	body := make([]byte, 0, cfg.batch*(cfg.payload+1))
	for i := 0; i < cfg.batch; i++ {
		if i > 0 {
			body = append(body, '\n')
		}
		body = append(body, line...)
	}
	req := make([]byte, 0, 512+len(body))
	req = append(req, "POST /mpub/"...)
	req = append(req, topic...)
	req = append(req, " HTTP/1.1\r\nHost: laroca\r\nContent-Length: "...)
	req = strconv.AppendInt(req, int64(len(body)), 10)
	req = append(req, "\r\n\r\n"...)
	req = append(req, body...)

	resp := make([]byte, 256*1024)
	published := 0
	for published < cfg.count {
		conn, err := net.DialTimeout("tcp", cfg.addr, 2*time.Second)
		if err != nil {
			fmt.Fprintf(os.Stderr, "preload: dial: %v\n", err)
			return 1
		}
		_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
		if _, err := conn.Write(req); err != nil {
			conn.Close()
			fmt.Fprintf(os.Stderr, "preload: write: %v\n", err)
			return 1
		}
		_, status, err := readResponse(conn, resp)
		conn.Close()
		if err != nil || status != 200 {
			fmt.Fprintf(os.Stderr, "preload: status=%d err=%v\n", status, err)
			return 1
		}
		published += cfg.batch
	}
	fmt.Printf("preload: published %d messages to %q (%d per request)\n",
		published, topic, cfg.batch)
	return 0
}

// ---------------------------------------------------------------------------
// Slab writer: plays the external Concrete writer (SHM block updates)
// ---------------------------------------------------------------------------
type slabReport struct {
	Label      string  `json:"label"`
	Mode       string  `json:"mode"`
	Timestamp  string  `json:"timestamp"`
	Slab       string  `json:"slab"`
	BlockMin   int     `json:"block_min"`
	BlockMax   int     `json:"block_max"`
	TargetRate int     `json:"target_rate"`
	Writes     uint64  `json:"writes"`
	DurationS  float64 `json:"duration_s"`
	WritesPerS float64 `json:"writes_per_s"`
}

func runSlab(cfg *config) int {
	f, err := os.OpenFile(cfg.slab, os.O_RDWR, 0)
	if err != nil {
		fmt.Fprintf(os.Stderr, "slab: %v\n", err)
		return 1
	}
	defer f.Close()

	payload := make([]byte, 64)
	start := time.Now()
	deadline := start.Add(cfg.duration)
	interval := time.Duration(0)
	if cfg.rate > 0 {
		interval = time.Second / time.Duration(cfg.rate)
	}
	next := start
	var writes uint64
	span := cfg.blockMax - cfg.blockMin + 1
	for time.Now().Before(deadline) {
		block := cfg.blockMin + int(writes%uint64(span))
		binary.LittleEndian.PutUint64(payload[0:8], writes+1)
		if _, err := f.WriteAt(payload, int64(block)*64); err != nil {
			fmt.Fprintf(os.Stderr, "slab: write block %d: %v\n", block, err)
			return 1
		}
		writes++
		if interval > 0 {
			next = next.Add(interval)
			if wait := time.Until(next); wait > 0 {
				time.Sleep(wait)
			}
		}
	}
	elapsed := time.Since(start).Seconds()
	report := slabReport{
		Label:      cfg.label,
		Mode:       "slab",
		Timestamp:  time.Now().UTC().Format(time.RFC3339),
		Slab:       cfg.slab,
		BlockMin:   cfg.blockMin,
		BlockMax:   cfg.blockMax,
		TargetRate: cfg.rate,
		Writes:     writes,
		DurationS:  round3(elapsed),
		WritesPerS: round3(float64(writes) / elapsed),
	}
	fmt.Printf("slab: %d writes in %.2fs (%.0f writes/s) blocks %d..%d\n",
		writes, elapsed, float64(writes)/elapsed, cfg.blockMin, cfg.blockMax)
	if cfg.jsonOut != "" {
		if err := writeJSON(cfg.jsonOut, report); err != nil {
			fmt.Fprintf(os.Stderr, "slab: cannot write %s: %v\n", cfg.jsonOut, err)
			return 1
		}
	}
	return 0
}

// ---------------------------------------------------------------------------
// Reporting
// ---------------------------------------------------------------------------
type latencyReport struct {
	P50  float64 `json:"p50"`
	P90  float64 `json:"p90"`
	P99  float64 `json:"p99"`
	P999 float64 `json:"p999"`
	Max  float64 `json:"max"`
	Mean float64 `json:"mean"`
}

type loadReport struct {
	Label        string            `json:"label"`
	Mode         string            `json:"mode"`
	Timestamp    string            `json:"timestamp"`
	GoVersion    string            `json:"go_version"`
	Addr         string            `json:"addr"`
	Topic        string            `json:"topic,omitempty"`
	Conns        int               `json:"conns"`
	DurationS    float64           `json:"duration_s"`
	WarmupS      float64           `json:"warmup_s"`
	PayloadBytes int               `json:"payload_bytes,omitempty"`
	Batch        int               `json:"batch,omitempty"`
	RequestsOK   uint64            `json:"requests_ok"`
	MessagesOK   uint64            `json:"messages_ok"`
	Errors       uint64            `json:"errors"`
	ErrorKinds   map[string]uint64 `json:"error_kinds,omitempty"`
	LastStatus   int               `json:"last_status,omitempty"`
	RPS          float64           `json:"requests_per_s"`
	MsgsPerS     float64           `json:"messages_per_s,omitempty"`
	ReqBytes     uint64            `json:"request_bytes"`
	RespBytes    uint64            `json:"response_bytes"`
	RespBytesPS  float64           `json:"response_bytes_per_s"`
	LatencyUS    latencyReport     `json:"latency_us"`
}

func buildReport(cfg *config, agg *stats, elapsed float64) loadReport {
	r := loadReport{
		Label:        cfg.label,
		Mode:         cfg.mode,
		Timestamp:    time.Now().UTC().Format(time.RFC3339),
		GoVersion:    runtime.Version(),
		Addr:         cfg.addr,
		Topic:        cfg.topic,
		Conns:        cfg.conns,
		DurationS:    round3(elapsed),
		WarmupS:      cfg.warmup.Seconds(),
		PayloadBytes: cfg.payload,
		RequestsOK:   agg.ok,
		MessagesOK:   messagesOK(cfg, agg.ok),
		Errors:       agg.errors,
		LastStatus:   agg.lastCode,
		RPS:          round3(float64(agg.ok) / elapsed),
		ReqBytes:     agg.reqBytes,
		RespBytes:    agg.respBytes,
		RespBytesPS:  round3(float64(agg.respBytes) / elapsed),
		LatencyUS: latencyReport{
			P50:  round3(agg.histogram.percentile(0.50)),
			P90:  round3(agg.histogram.percentile(0.90)),
			P99:  round3(agg.histogram.percentile(0.99)),
			P999: round3(agg.histogram.percentile(0.999)),
			Max:  round3(float64(agg.histogram.maxNS) / 1000),
			Mean: meanUS(&agg.histogram),
		},
	}
	if cfg.mode == modeMPub || cfg.mode == modeBatch || cfg.mode == modePub {
		r.MsgsPerS = round3(float64(r.MessagesOK) / elapsed)
	}
	if agg.errors > 0 {
		r.ErrorKinds = make(map[string]uint64)
		for i := 1; i < errCount; i++ {
			if agg.errKinds[i] > 0 {
				r.ErrorKinds[errNames[i]] = agg.errKinds[i]
			}
		}
	}
	return r
}

func printReport(cfg *config, agg *stats, r loadReport) {
	fmt.Printf("=== loadgen: %s ===\n", cfg.label)
	fmt.Printf("target     %s  mode=%s  conns=%d\n", cfg.addr, cfg.mode, cfg.conns)
	fmt.Printf("phase      %.1fs measured (%.1fs warmup)\n", r.DurationS, r.WarmupS)
	fmt.Printf("requests   %s ok / %d errors\n", commas(r.RequestsOK), r.Errors)
	if r.ErrorKinds != nil {
		for name, n := range r.ErrorKinds {
			fmt.Printf("  error    %-12s %d (last status %d)\n", name, n, r.LastStatus)
		}
	}
	fmt.Printf("throughput %s req/s", commasF(r.RPS))
	if r.MsgsPerS > 0 {
		fmt.Printf("  (%s msgs/s)", commasF(r.MsgsPerS))
	}
	fmt.Printf("\n")
	fmt.Printf("latency    p50=%.1fus p90=%.1fus p99=%.1fus p99.9=%.1fus max=%.1fus mean=%.1fus\n",
		r.LatencyUS.P50, r.LatencyUS.P90, r.LatencyUS.P99, r.LatencyUS.P999,
		r.LatencyUS.Max, r.LatencyUS.Mean)
	fmt.Printf("response   %s bytes/s\n", commasF(r.RespBytesPS))
}

func writeJSON(path string, v any) error {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	return os.WriteFile(path, data, 0o644)
}

func round3(v float64) float64 { return float64(int64(v*1000+0.5)) / 1000 }

func meanUS(h *histogram) float64 {
	if h.count == 0 {
		return 0
	}
	return round3(float64(h.sumNS) / float64(h.count) / 1000)
}

func messagesOK(cfg *config, ok uint64) uint64 {
	switch cfg.mode {
	case modeMPub, modeBatch:
		return ok * uint64(cfg.batch)
	default:
		return ok
	}
}

func commas(v uint64) string { return commasString(strconv.FormatUint(v, 10)) }

func commasF(v float64) string {
	return commasString(strconv.FormatInt(int64(v+0.5), 10))
}

func commasString(s string) string {
	neg := ""
	if len(s) > 0 && s[0] == '-' {
		neg, s = "-", s[1:]
	}
	var out []byte
	for i, c := range []byte(s) {
		if i > 0 && (len(s)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, c)
	}
	return neg + string(out)
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------
func main() {
	cfg := &config{}
	flag.StringVar(&cfg.mode, "mode", modePub, "pub|mpub|batch|sub|meta|state|preload|slab")
	flag.StringVar(&cfg.addr, "addr", "127.0.0.1:8080", "engine host:port")
	flag.StringVar(&cfg.topic, "topic", "bench", "topic name")
	flag.IntVar(&cfg.conns, "conns", 100, "concurrent TCP connections")
	flag.DurationVar(&cfg.duration, "duration", 10*time.Second, "measured duration")
	flag.DurationVar(&cfg.warmup, "warmup", 2*time.Second, "warm-up duration (excluded)")
	flag.IntVar(&cfg.payload, "payload", 64, "payload bytes per message")
	flag.IntVar(&cfg.batch, "batch", 64, "messages per mpub/batch request")
	flag.IntVar(&cfg.blockMin, "block-min", 0, "first Concrete block (0 = no X-Concrete-Block)")
	flag.IntVar(&cfg.blockMax, "block-max", 0, "last Concrete block")
	flag.Uint64Var(&cfg.seqBase, "seq-base", 0, "first sequence for sub/batch")
	flag.Uint64Var(&cfg.seqSpan, "seq-span", 0, "sequence window for sub/batch (0 = fixed)")
	flag.StringVar(&cfg.slab, "slab", "", "concrete.data path for slab mode")
	flag.IntVar(&cfg.rate, "rate", 2000, "target writes/s for slab mode (0 = unlimited)")
	flag.IntVar(&cfg.count, "count", 100000, "messages to publish in preload mode")
	flag.IntVar(&cfg.maxMsgs, "max-msgs", 0, "stop after this many successful messages (0 = run by duration)")
	flag.BoolVar(&cfg.linger0, "linger0", true, "close connections with SO_LINGER 0 (avoids client TIME_WAIT)")
	flag.DurationVar(&cfg.readTO, "read-timeout", 500*time.Millisecond, "per-request response deadline (counts a stall on timeout)")
	flag.StringVar(&cfg.jsonOut, "json", "", "write a JSON report to this path")
	flag.StringVar(&cfg.label, "label", "run", "scenario label")
	flag.Parse()

	if err := cfg.validate(); err != nil {
		fmt.Fprintf(os.Stderr, "loadgen: %v\n", err)
		flag.Usage()
		os.Exit(2)
	}

	// The load generator is a measuring instrument: reduce its own GC pauses.
	debug.SetGCPercent(400)

	var code int
	switch cfg.mode {
	case modeSlab:
		code = runSlab(cfg)
	case modePreload:
		code = runPreload(cfg)
	default:
		code = runHTTP(cfg)
	}
	os.Exit(code)
}
