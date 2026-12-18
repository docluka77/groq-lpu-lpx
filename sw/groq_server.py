#!/usr/bin/env python3
"""
Groq LPU / LPX Commercial OpenAI-Compatible HTTP & SSE Streaming Inference Server.

Zero external web framework dependencies (built on Python stdlib `ThreadingHTTPServer`),
exposing production inference & hardware operations endpoints:
  - GET  /health                   : POST/MBIST silicon health & loaded model/gbin metadata
  - GET  /v1/models                : OpenAI-compatible model catalog
  - GET  /v1/telemetry             : Live CSR hardware telemetry (Vdd, Temp, ECC, Droop, tok/s)
  - POST /v1/completions           : OpenAI Text Completions (supports SSE `stream: true` & JSON)
  - POST /v1/chat/completions      : OpenAI Chat Completions (supports SSE `stream: true` & JSON)
  - POST /v1/admin/soft_reset      : Hardware CSR glitch-free soft-reset & RW1C fault recovery

Includes `--self-test` end-to-end HTTP integration harness verifying every endpoint live.
"""
from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import threading
import time
import urllib.request
import uuid
from typing import Dict, List, Optional

REPO = Path(__file__).resolve().parents[1]
if str(REPO) not in sys.path:
    sys.path.insert(0, str(REPO))

from sw.groq_driver import GroqLpuDeviceDriver
from sw.groq_universal_engine import UniversalGroqInferenceEngine


class GroqServerState:
    def __init__(
        self,
        engine: UniversalGroqInferenceEngine,
        gbin_path: Optional[Path] = None,
    ) -> None:
        self.engine = engine
        self.driver = engine.driver
        self.lock = threading.Lock()
        self.requests_served = 0
        self.tokens_generated = 0
        self.gbin_load_report: Optional[Dict[str, object]] = None
        if gbin_path is not None and gbin_path.is_file():
            self.gbin_load_report = self.driver.load_gbin(gbin_path)


def _format_chat_prompt(messages: List[Dict[str, str]]) -> str:
    parts = []
    for m in messages:
        content = str(m.get("content", "")).strip()
        if content:
            parts.append(content)
    return "\n".join(parts)


def make_handler(state: GroqServerState):
    class GroqHttpHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt: str, *args) -> None:  # noqa: A002
            pass  # Keep stdout clean for structured server logs / self-test

        def _send_json(self, status: int, payload: Dict[str, object]) -> None:
            body = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _read_json(self) -> Dict[str, object]:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length > 0 else b"{}"
            return json.loads(raw.decode("utf-8"))

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/health":
                tel = state.driver.telemetry()
                self._send_json(
                    200,
                    dict(
                        status="ok" if tel.post_passed and tel.mbist_passed else "degraded",
                        model=state.engine.cfg.name,
                        chip_id=tel.chip_id,
                        version=tel.version,
                        gbin_crc32=tel.loaded_gbin_crc32,
                    ),
                )
            elif self.path == "/v1/models":
                self._send_json(
                    200,
                    dict(
                        object="list",
                        data=[
                            dict(
                                id=state.engine.cfg.name,
                                object="model",
                                owned_by="groq-lpu-lpx",
                                params=state.engine.cfg.total_params,
                                context_window=state.engine.cfg.seq_len,
                            )
                        ],
                    ),
                )
            elif self.path == "/v1/telemetry":
                tel = state.driver.telemetry()
                hw_tok_s = round((tel.fmax_mhz * 1e6) / max(1, state.engine.cycles_per_token_1u), 1)
                self._send_json(
                    200,
                    dict(
                        hardware=tel.__dict__,
                        serving=dict(
                            requests_served=state.requests_served,
                            tokens_generated=state.tokens_generated,
                            estimated_1u_tok_per_sec=hw_tok_s,
                            gbin_load=state.gbin_load_report,
                        ),
                    ),
                )
            else:
                self._send_json(404, dict(error="not_found", path=self.path))

        def do_POST(self) -> None:  # noqa: N802
            if self.path == "/v1/admin/soft_reset":
                with state.lock:
                    res = state.driver.soft_reset_and_recover()
                self._send_json(200, res)
                return

            if self.path not in ("/v1/completions", "/v1/chat/completions"):
                self._send_json(404, dict(error="not_found", path=self.path))
                return

            req = self._read_json()
            is_chat = self.path == "/v1/chat/completions"
            if is_chat:
                prompt = _format_chat_prompt(list(req.get("messages", [])))
            else:
                prompt = str(req.get("prompt", ""))
            max_tokens = min(256, max(1, int(req.get("max_tokens", 32))))
            temperature = float(req.get("temperature", 0.0))
            top_k = int(req.get("top_k", 20))
            top_p = float(req.get("top_p", 0.9))
            seed = int(req.get("seed", 42))
            stream = bool(req.get("stream", False))
            req_id = f"{'chatcmpl' if is_chat else 'cmpl'}-{uuid.uuid4().hex[:12]}"
            created = int(time.time())
            model_id = state.engine.cfg.name

            if stream:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Connection", "close")
                self.end_headers()
                n_gen = 0
                with state.lock:
                    for ev in state.engine.stream_generate(
                        prompt,
                        max_new_tokens=max_tokens,
                        temperature=temperature,
                        top_k=top_k,
                        top_p=top_p,
                        seed=seed,
                    ):
                        n_gen += 1
                        if is_chat:
                            chunk = dict(
                                id=req_id,
                                object="chat.completion.chunk",
                                created=created,
                                model=model_id,
                                choices=[
                                    dict(
                                        index=0,
                                        delta=dict(content=ev["token_text"]),
                                        finish_reason="stop" if ev["is_eos"] else None,
                                    )
                                ],
                            )
                        else:
                            chunk = dict(
                                id=req_id,
                                object="text_completion",
                                created=created,
                                model=model_id,
                                choices=[
                                    dict(
                                        index=0,
                                        text=ev["token_text"],
                                        finish_reason="stop" if ev["is_eos"] else None,
                                    )
                                ],
                            )
                        self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode("utf-8"))
                        self.wfile.flush()
                    state.requests_served += 1
                    state.tokens_generated += n_gen
                self.wfile.write(b"data: [DONE]\n\n")
                self.wfile.flush()
                return

            with state.lock:
                toks = list(
                    state.engine.stream_generate(
                        prompt,
                        max_new_tokens=max_tokens,
                        temperature=temperature,
                        top_k=top_k,
                        top_p=top_p,
                        seed=seed,
                    )
                )
                state.requests_served += 1
                state.tokens_generated += len(toks)

            out_text = "".join(str(t["token_text"]) for t in toks)
            hw_cycles = sum(int(t["hw_cycles"]) for t in toks)
            hw_ms = round(hw_cycles / (state.driver.fmax_mhz * 1e3), 4)
            usage = dict(
                prompt_tokens=len(state.engine.tok.encode(prompt)) + 1,
                completion_tokens=len(toks),
                total_tokens=len(state.engine.tok.encode(prompt)) + 1 + len(toks),
                hw_cycles=hw_cycles,
                hw_latency_ms_at_fmax=hw_ms,
            )
            if is_chat:
                resp = dict(
                    id=req_id,
                    object="chat.completion",
                    created=created,
                    model=model_id,
                    choices=[
                        dict(
                            index=0,
                            message=dict(role="assistant", content=out_text),
                            finish_reason="stop",
                        )
                    ],
                    usage=usage,
                )
            else:
                resp = dict(
                    id=req_id,
                    object="text_completion",
                    created=created,
                    model=model_id,
                    choices=[dict(index=0, text=out_text, finish_reason="stop")],
                    usage=usage,
                )
            self._send_json(200, resp)

    return GroqHttpHandler


def run_self_test(state: GroqServerState) -> Dict[str, object]:
    """Spin up live HTTP server on ephemeral localhost port and verify all OpenAI/admin endpoints."""
    srv = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(state))
    port = srv.server_address[1]
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    base = f"http://127.0.0.1:{port}"
    try:
        def get_json(path: str) -> Dict[str, object]:
            with urllib.request.urlopen(base + path, timeout=15) as r:
                assert r.status == 200
                return json.loads(r.read().decode("utf-8"))

        def post_json(path: str, body: Dict[str, object]) -> Dict[str, object]:
            req = urllib.request.Request(
                base + path,
                data=json.dumps(body).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=30) as r:
                assert r.status == 200
                return json.loads(r.read().decode("utf-8"))

        health = get_json("/health")
        assert health["status"] == "ok" and health["chip_id"] == "0x47525133"

        models = get_json("/v1/models")
        assert len(models["data"]) == 1

        comp = post_json(
            "/v1/completions",
            dict(prompt="Once upon a time, there was a little girl named Lily.", max_tokens=20, temperature=0.0),
        )
        assert len(comp["choices"][0]["text"]) > 0 and comp["usage"]["completion_tokens"] == 20

        chat = post_json(
            "/v1/chat/completions",
            dict(
                messages=[{"role": "user", "content": "One day a boy called Tom went to the park."}],
                max_tokens=16,
                temperature=0.6,
                top_k=16,
                top_p=0.9,
                seed=7,
            ),
        )
        assert len(chat["choices"][0]["message"]["content"]) > 0

        # SSE streaming check
        sse_req = urllib.request.Request(
            base + "/v1/chat/completions",
            data=json.dumps(
                dict(
                    messages=[{"role": "user", "content": "Alice saw a bright red bird."}],
                    max_tokens=12,
                    temperature=0.0,
                    stream=True,
                )
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        sse_chunks = []
        saw_done = False
        with urllib.request.urlopen(sse_req, timeout=30) as r:
            assert r.status == 200
            for raw_line in r:
                line = raw_line.decode("utf-8").strip()
                if line == "data: [DONE]":
                    saw_done = True
                    break
                if line.startswith("data: "):
                    sse_chunks.append(json.loads(line[6:]))
        assert saw_done and len(sse_chunks) == 12

        reset_res = post_json("/v1/admin/soft_reset", {})
        assert reset_res["status"] == "RECOVERED"

        tel = get_json("/v1/telemetry")
        assert tel["serving"]["requests_served"] == 3
        assert tel["serving"]["tokens_generated"] == 48
        return dict(
            self_test="PASS",
            health=health,
            completion_preview=comp["choices"][0]["text"][:80],
            chat_preview=chat["choices"][0]["message"]["content"][:80],
            sse_chunks=len(sse_chunks),
            soft_reset=reset_res,
            telemetry=tel,
        )
    finally:
        srv.shutdown()
        srv.server_close()


def main() -> None:
    ap = argparse.ArgumentParser(description="Groq LPU OpenAI-Compatible Inference Server")
    ap.add_argument("--checkpoint", type=Path, default=None)
    ap.add_argument("--tokenizer", type=Path, default=None)
    ap.add_argument("--gbin", type=Path, default=None)
    ap.add_argument("--fmax-mhz", type=float, default=332.0)
    ap.add_argument("--host", type=str, default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8080)
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--out", type=Path, default=None)
    args = ap.parse_args()

    ckpt = args.checkpoint if args.checkpoint is not None else (Path(os.environ["STORIES_MODEL"]) / "stories260K.bin")
    driver = GroqLpuDeviceDriver(fmax_mhz=args.fmax_mhz)
    driver.post_and_init()
    engine = UniversalGroqInferenceEngine(ckpt, tokenizer_path=args.tokenizer, driver=driver)
    state = GroqServerState(engine, gbin_path=args.gbin)

    if args.self_test:
        res = run_self_test(state)
        if args.out is not None:
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(json.dumps(res, indent=2) + "\n", encoding="utf-8")
        print(json.dumps(res, indent=2))
        return

    srv = ThreadingHTTPServer((args.host, args.port), make_handler(state))
    print(f"Groq LPU OpenAI API Server listening on http://{args.host}:{args.port} (model={engine.cfg.name})", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
