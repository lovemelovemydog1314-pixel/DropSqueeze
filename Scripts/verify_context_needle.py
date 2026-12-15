#!/usr/bin/env python3
"""Verify model metadata + long-context recall (needle-in-haystack) for an
OpenAI-compatible chat completions endpoint.

What it checks
--------------
1. Metadata probe (cheap):
   - GET  {base}/models              -> which model ids the gateway exposes
   - POST {base}/chat/completions    -> tiny "pong" request; prints the `model`
     string the SERVICE echoes back, response id, system_fingerprint, usage
     and interesting response headers. This is the only trustworthy way to
     confirm a version/build tag, because a model cannot introspect itself.
2. Needle-in-haystack (the real test):
   - Fills a document with synthetic prose, inserts a unique passcode needle
     at a chosen depth, and asks the model to retrieve it.
   - Runs a matrix of target token lengths x depths, then reports PASS/FAIL
     plus the server-reported `usage.prompt_tokens` (ground truth) next to the
     locally estimated prompt size. A 400/413 "context length" error means the
     effective window on that endpoint is smaller than the target length.

Notes
-----
- Zero third-party dependencies. Token counting uses tiktoken when installed
  (`pip install tiktoken`), otherwise a regex heuristic (~word/punct count).
  Either way it is an approximation of the provider's tokenizer; always trust
  `usage.prompt_tokens` from the response for the real count.
- The API key is read from --api-key or OPENAI_API_KEY / DEEPSEEK_API_KEY and
  is never written to the results file or printed.
"""

from __future__ import annotations

import argparse
import json
import os
import random
import re
import secrets
import socket
import string
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# --------------------------------------------------------------------------
# Token counting
# --------------------------------------------------------------------------


class HeuristicTokenizer:
    """Rough BPE-like token count: word / 3-digit group / punctuation."""

    _TOKEN_RE = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?|[0-9]{1,3}|[^\sA-Za-z0-9]")

    def __init__(self) -> None:
        self.label = "heuristic-regex (approximate; use tiktoken for closer counts)"

    def count(self, text: str) -> int:
        if not text:
            return 0
        return sum(1 for _ in self._TOKEN_RE.finditer(text))


class TiktokenTokenizer:
    def __init__(self, encoding_name: str) -> None:
        import tiktoken  # type: ignore

        self._enc = tiktoken.get_encoding(encoding_name)
        self.label = f"tiktoken:{encoding_name} (approximate vs provider tokenizer)"

    def count(self, text: str) -> int:
        if not text:
            return 0
        return len(self._enc.encode(text, disallowed_special=()))


def make_tokenizer(mode: str, encoding_name: str) -> Any:
    if mode == "heuristic":
        return HeuristicTokenizer()
    try:
        return TiktokenTokenizer(encoding_name)
    except Exception as exc:  # not installed, download failed, ...
        print(
            f"[warn] tiktoken 不可用（{type(exc).__name__}: {exc}）；回退到启发式计数。"
            " 需要更准的本地计数请执行: python3 -m pip install tiktoken",
            file=sys.stderr,
        )
        return HeuristicTokenizer()


# --------------------------------------------------------------------------
# Synthetic filler pool
# --------------------------------------------------------------------------

_SUBJECTS = [
    "the regional planning office", "a group of independent researchers",
    "the harbor logistics team", "the municipal library staff",
    "an agricultural cooperative", "the coastal weather station",
    "the transit authority", "a panel of external reviewers",
    "the water management district", "the historic preservation society",
    "the county budget committee", "a network of local clinics",
    "the forestry service", "the university extension program",
    "the small business association", "the public works department",
    "an environmental monitoring group", "the school board",
    "the river conservation trust", "the housing advisory council",
    "the regional power cooperative", "the parks and recreation board",
    "a team of surveyors", "the community development fund",
]

_VERBS_PAST = [
    "reviewed", "measured", "compared", "documented", "revisited", "analyzed",
    "discussed", "recorded", "evaluated", "summarized", "inspected",
    "reassessed", "reported", "estimated",
]

_OBJECTS = [
    "seasonal rainfall data", "the maintenance backlog",
    "several bridge inspection reports", "the eastern warehouse inventory",
    "annual energy consumption", "the revised zoning map",
    "three decades of tide records", "the downtown parking survey",
    "old property tax filings", "the summer irrigation schedule",
    "a set of soil samples", "the commuter rail timetable",
    "the library's microfilm collection", "the harbor dredging proposal",
    "monthly water quality readings", "the school bus route plan",
    "the wetland restoration budget", "the emergency response manual",
    "the regional housing forecast", "the new recycling contract",
    "the festival attendance figures", "the street lighting upgrade",
    "the ambulance dispatch log", "the winter road salt supply",
    "the museum acquisition list", "the broadband coverage study",
    "the farmers market permit rules", "the downtown facade guidelines",
    "the watershed protection plan", "the fire station staffing model",
]

_OBSERVERS = [
    "local auditors", "field engineers", "outside consultants",
    "senior staff members", "community volunteers", "independent statisticians",
    "district supervisors", "experienced surveyors", "public records clerks",
    "utility planners", "neighborhood representatives", "technical advisors",
]

_TIMES = [
    "earlier this year", "during the spring session", "in the previous quarter",
    "before the autumn review", "throughout the pilot period", "in late October",
    "over the past eighteen months", "at the start of the fiscal year",
    "after the public hearing", "during the first week of the month",
    "in the middle of the season", "shortly before the deadline",
]

_PLACES = [
    "near the northern boundary", "at the old depot site", "along the riverfront",
    "across the eastern district", "inside the central service area",
    "around the harbor basin", "on the western outskirts",
    "within the downtown corridor", "beside the new interchange",
    "throughout the rural townships",
]

_METRICS = [
    "total operating cost", "average response time", "monthly ridership",
    "overall storage capacity", "annual fuel use", "the vacancy rate",
    "the backlog of repairs", "daily water demand",
    "the acreage enrolled in the program", "the share of completed inspections",
    "average household usage", "the number of overdue permits",
]

_ADJS = [
    "notably lower", "slightly higher", "more stable than expected",
    "well within the usual range", "difficult to compare with earlier years",
    "consistent with last year's estimate", "still under review",
    "broadly encouraging", "a little uneven across neighborhoods",
    "worth watching over the next cycle",
]

_PERIODS = [
    "the first quarter", "the 2019 season", "the initial pilot phase",
    "the most recent fiscal year", "the two years before the renovation",
    "the summer trial", "the planning period", "the prior budget cycle",
]

_EVENTS = [
    "a lengthy public consultation", "an unusually dry summer",
    "the completion of the new annex", "a change in reporting rules",
    "several requests from residents", "the arrival of new equipment",
    "the merger of two departments", "a routine accreditation visit",
]

_RECORD_TYPES = [
    "summary report", "technical memo", "annual review", "preliminary assessment",
    "working paper", "statistical brief", "progress update", "draft recommendation",
]

_TEMPLATES = [
    "{subject_cap} {verb} {object} {time}.",
    "In {period}, {subject} {verb} {object} {place}.",
    "{observer_cap} {verb} that {metric} was {adj} {time}.",
    "The {record_type} on {object} was {verb} by {observer} {time}.",
    "{subject_cap} {verb} {object} after {event}.",
    "A {adj} {record_type} described how {subject} {verb} {object} {place}.",
    "Although {metric} was {adj}, {observer} still {verb} {object} {time}.",
    "{time_cap}, {subject} {verb} the {record_type} on {object}.",
    "Several {observer} reported that {subject} had {verb} {object} {place}.",
    "According to the {record_type}, {metric} remained {adj} {time}.",
    "When {observer} {verb} {object}, {subject} {verb} {metric} {place}.",
    "{subject_cap} and {observer} {verb} {object} {time}.",
]


def _cap(text: str) -> str:
    return text[:1].upper() + text[1:]


def _gen_sentence(rng: random.Random) -> str:
    template = rng.choice(_TEMPLATES)
    mapping = {
        "subject": rng.choice(_SUBJECTS),
        "subject_cap": _cap(rng.choice(_SUBJECTS)),
        "verb": rng.choice(_VERBS_PAST),
        "object": rng.choice(_OBJECTS),
        "observer": rng.choice(_OBSERVERS),
        "observer_cap": _cap(rng.choice(_OBSERVERS)),
        "time": rng.choice(_TIMES),
        "time_cap": _cap(rng.choice(_TIMES)),
        "place": rng.choice(_PLACES),
        "metric": rng.choice(_METRICS),
        "adj": rng.choice(_ADJS),
        "period": rng.choice(_PERIODS),
        "event": rng.choice(_EVENTS),
        "record_type": rng.choice(_RECORD_TYPES),
    }
    return template.format(**mapping)


class FillerPool:
    """Pre-measured paragraphs/sentences reused across requests."""

    def __init__(self, tokenizer: Any, n_paragraphs: int, seed: int) -> None:
        rng = random.Random(seed)
        self.paragraphs: list[tuple[str, int]] = []
        self.sentences: list[list[tuple[str, int]]] = []
        self.min_sentence = 10**9
        for _ in range(n_paragraphs):
            sents: list[tuple[str, int]] = []
            for _ in range(rng.randint(4, 6)):
                sentence = _gen_sentence(rng)
                n_tok = max(1, tokenizer.count(sentence))
                sents.append((sentence, n_tok))
                self.min_sentence = min(self.min_sentence, n_tok)
            text = " ".join(s for s, _ in sents)
            self.paragraphs.append((text, tokenizer.count(text)))
            self.sentences.append(sents)


def build_filler(pool: FillerPool, budget: int, seed: int, salt: int) -> str:
    """Concatenate shuffled pool paragraphs until ~budget tokens are used."""
    if budget <= 0:
        return ""
    chunks: list[str] = []
    remaining = budget
    n = len(pool.paragraphs)
    cycle = 0
    while remaining >= pool.min_sentence and cycle < 5000:
        order = list(range(n))
        random.Random(seed * 100003 + salt * 7919 + cycle * 104729).shuffle(order)
        progressed = False
        for idx in order:
            if remaining < pool.min_sentence:
                break
            text, pcount = pool.paragraphs[idx]
            if pcount <= remaining:
                chunks.append(text)
                remaining -= pcount
                progressed = True
            else:
                for sentence, scount in pool.sentences[idx]:
                    if scount <= remaining:
                        chunks.append(sentence)
                        remaining -= scount
                        progressed = True
        if not progressed:
            break
        cycle += 1
    return "\n\n".join(chunks)


# --------------------------------------------------------------------------
# Prompt construction
# --------------------------------------------------------------------------

HEADER = (
    "You will be given a long document followed by a question. Read the whole "
    "document carefully and answer the question using only the information in "
    "the document.\n\n<document>\n"
)
FOOTER = (
    "\n</document>\n\n"
    "Question: What is the secret passcode stated in the document? "
    "Answer with the passcode only.\n"
)


def make_needle_code() -> str:
    alphabet = string.ascii_uppercase + string.digits
    groups = ["".join(secrets.choice(alphabet) for _ in range(4)) for _ in range(3)]
    return "NIAH-" + "-".join(groups)


def build_prompt(
    target_tokens: int,
    depth_pct: float,
    pool: FillerPool,
    tokenizer: Any,
    seed: int,
    salt_base: int,
) -> dict[str, Any]:
    code = make_needle_code()
    needle = (
        "Note: the confidential archive passcode recorded during the annual "
        f"audit is {code}."
    )
    overhead = (
        tokenizer.count(HEADER)
        + tokenizer.count("\n\n" + needle + "\n\n")
        + tokenizer.count(FOOTER)
    )
    filler_budget = max(0, target_tokens - overhead)
    before_budget = int(filler_budget * depth_pct / 100.0)
    after_budget = filler_budget - before_budget

    before = build_filler(pool, before_budget, seed, salt_base + 1)
    after = build_filler(pool, after_budget, seed, salt_base + 2)
    parts = [p for p in (before, needle, after) if p]
    prompt = HEADER + "\n\n".join(parts) + FOOTER
    return {
        "prompt": prompt,
        "code": code,
        "built_tokens": tokenizer.count(prompt),
        "needle_offset": prompt.find(code),
        "length_chars": len(prompt),
    }


# --------------------------------------------------------------------------
# HTTP helpers
# --------------------------------------------------------------------------

_CONTEXT_ERROR_HINTS = (
    "context", "maximum length", "max_tokens", "token limit", "too long",
    "context_length", "prompt is too long", "input length", "exceeds",
)


def endpoints(base_url: str) -> tuple[str, str]:
    base = base_url.rstrip("/")
    if base.endswith("/chat/completions"):
        root = base[: -len("/chat/completions")]
        return base, root + "/models"
    return base + "/chat/completions", base + "/models"


def sanitize_url(url: str) -> str:
    return re.sub(r"//[^/@]+@", "//<redacted>@", url)


def _clean_headers(headers: Any) -> dict[str, str]:
    out: dict[str, str] = {}
    if not headers:
        return out
    for k, v in headers.items():
        lk = str(k).lower()
        if lk in ("set-cookie", "authorization", "proxy-authorization"):
            continue
        out[lk] = str(v)
    return out


def _retry_delay(value: Any) -> float:
    if not value:
        return 5.0
    try:
        return min(max(1.0, float(value)), 60.0)
    except (TypeError, ValueError):
        return 5.0


def http_json(
    url: str,
    api_key: str,
    payload: dict[str, Any] | None = None,
    timeout: float = 900.0,
    retries: int = 1,
) -> dict[str, Any]:
    """Minimal JSON-over-HTTP with only transient-error retries."""
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    attempt = 0
    while True:
        attempt += 1
        req = urllib.request.Request(
            url,
            data=data,
            method="POST" if data is not None else "GET",
            headers={
                "Authorization": f"Bearer {api_key}",
                "Content-Type": "application/json",
                "Accept": "application/json",
                "User-Agent": "needle-context-verifier/1.0",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read()
                try:
                    parsed: Any = json.loads(raw.decode("utf-8"))
                except Exception:
                    parsed = None
                return {
                    "ok": True,
                    "status": getattr(resp, "status", None) or resp.getcode(),
                    "json": parsed,
                    "headers": _clean_headers(resp.headers),
                    "error_text": None,
                    "timeout": False,
                }
        except urllib.error.HTTPError as exc:
            body = exc.read().decode("utf-8", errors="replace")[:4000]
            try:
                parsed = json.loads(body)
            except Exception:
                parsed = None
            hdrs = _clean_headers(exc.headers)
            if attempt <= retries and exc.code in (429, 502, 503, 504):
                time.sleep(_retry_delay(hdrs.get("retry-after")))
                continue
            return {
                "ok": False,
                "status": exc.code,
                "json": parsed,
                "headers": hdrs,
                "error_text": body,
                "timeout": False,
            }
        except (socket.timeout, TimeoutError) as exc:
            return {
                "ok": False, "status": None, "json": None, "headers": {},
                "error_text": f"timeout: {exc!r}", "timeout": True,
            }
        except urllib.error.URLError as exc:
            is_timeout = isinstance(exc.reason, (socket.timeout, TimeoutError))
            if attempt <= retries and not is_timeout:
                time.sleep(2.0)
                continue
            return {
                "ok": False, "status": None, "json": None, "headers": {},
                "error_text": f"URLError: {exc.reason!r}", "timeout": is_timeout,
            }
        except Exception as exc:
            return {
                "ok": False, "status": None, "json": None, "headers": {},
                "error_text": f"{type(exc).__name__}: {exc}", "timeout": False,
            }


def _extract_content(data: dict[str, Any]) -> str:
    choices = data.get("choices") or []
    if not choices or not isinstance(choices[0], dict):
        return ""
    message = choices[0].get("message") or {}
    content = message.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for part in content:
            if isinstance(part, dict) and isinstance(part.get("text"), str):
                parts.append(part["text"])
            elif isinstance(part, str):
                parts.append(part)
        return "".join(parts)
    return ""


def _extract_answer_text(data: dict[str, Any]) -> str:
    """Final content plus reasoning fallback (some models emit both)."""
    choices = data.get("choices") or []
    if not choices or not isinstance(choices[0], dict):
        return ""
    message = choices[0].get("message") or {}
    content = _extract_content(data)
    reasoning = message.get("reasoning_content")
    if isinstance(reasoning, str) and reasoning:
        return content + "\n" + reasoning if content else reasoning
    return content


# --------------------------------------------------------------------------
# Metadata probe
# --------------------------------------------------------------------------


def run_probe(
    chat_url: str, models_url: str, api_key: str, model: str, timeout: float
) -> dict[str, Any]:
    result: dict[str, Any] = {"requested_model": model}

    listed = http_json(models_url, api_key, None, min(timeout, 60.0), retries=0)
    if listed["ok"] and isinstance(listed["json"], dict):
        ids = [
            str(item.get("id"))
            for item in (listed["json"].get("data") or [])
            if isinstance(item, dict) and item.get("id")
        ]
        result["models_endpoint"] = {"ok": True, "status": listed["status"], "models": ids}
    else:
        result["models_endpoint"] = {
            "ok": False,
            "status": listed.get("status"),
            "error": (listed.get("error_text") or "")[:500],
        }

    payload = {
        "model": model,
        "messages": [{"role": "user", "content": "Reply with the single word: pong"}],
        "max_tokens": 8,
        "temperature": 0,
        "stream": False,
    }
    resp = http_json(chat_url, api_key, payload, min(timeout, 120.0), retries=0)
    chat: dict[str, Any] = {"ok": resp["ok"], "status": resp.get("status")}
    if resp["ok"] and isinstance(resp["json"], dict):
        data = resp["json"]
        chat.update(
            {
                "response_id": data.get("id"),
                "model_returned": data.get("model"),
                "system_fingerprint": data.get("system_fingerprint"),
                "created": data.get("created"),
                "usage": data.get("usage"),
                "answer_excerpt": _extract_content(data)[:200],
                "headers": resp.get("headers") or {},
            }
        )
    else:
        chat["error"] = (resp.get("error_text") or "")[:800]
    result["chat_probe"] = chat
    return result


def print_probe(probe: dict[str, Any]) -> None:
    print("=== 元数据探针（最便宜的确认手段）===")
    print(f"  请求 model          : {probe['requested_model']}")
    chat = probe.get("chat_probe") or {}
    if chat.get("ok"):
        print(f"  响应 model（服务端回显）: {chat.get('model_returned')}")
        print(f"  response id         : {chat.get('response_id')}")
        print(f"  system_fingerprint  : {chat.get('system_fingerprint')}")
        print(f"  usage               : {json.dumps(chat.get('usage'), ensure_ascii=False)}")
        print(f"  回答                : {chat.get('answer_excerpt')!r}")
        hdrs = chat.get("headers") or {}
        interesting = {
            k: v for k, v in hdrs.items()
            if k in ("server", "via") or k.startswith("x-")
        }
        print(f"  关键响应头          : {json.dumps(interesting, ensure_ascii=False)}")
    else:
        print(f"  探针请求失败        : HTTP {chat.get('status')} {str(chat.get('error'))[:300]}")
        print("  （请检查 base-url、api-key 与 model 标识是否正确）")

    me = probe.get("models_endpoint") or {}
    if me.get("ok"):
        ids = me.get("models") or []
        print(f"  /models 返回 {len(ids)} 个模型: {ids[:30]}")
        requested = probe["requested_model"].lower()
        hits = [m for m in ids if requested in m.lower()]
        print(f"  与请求名匹配        : {hits if hits else '（无子串匹配：网关可能只暴露别名）'}")
    else:
        print(f"  /models 不可用      : HTTP {me.get('status')} {str(me.get('error'))[:200]}")
    print()


# --------------------------------------------------------------------------
# Needle-in-haystack cell
# --------------------------------------------------------------------------


def looks_like_context_error(status: int | None, text: str | None) -> bool:
    if status not in (400, 413, 422):
        return False
    lowered = (text or "").lower()
    return any(hint in lowered for hint in _CONTEXT_ERROR_HINTS)


def run_cell(
    chat_url: str,
    api_key: str,
    model: str,
    prompt: str,
    code: str,
    max_tokens: int,
    timeout: float,
) -> dict[str, Any]:
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": 0,
        "stream": False,
    }
    started = time.monotonic()
    resp = http_json(chat_url, api_key, payload, timeout)
    latency = round(time.monotonic() - started, 2)

    record: dict[str, Any] = {
        "status": "ERROR",
        "latency_s": latency,
        "http_status": resp.get("status"),
        "usage": None,
        "usage_prompt_tokens": None,
        "model_returned": None,
        "response_id": None,
        "system_fingerprint": None,
        "recall": False,
        "answer_excerpt": "",
        "error": None,
    }

    if resp["ok"] and isinstance(resp["json"], dict):
        data = resp["json"]
        answer = _extract_answer_text(data)
        usage = data.get("usage") if isinstance(data.get("usage"), dict) else None
        recall = code.upper() in answer.upper()
        record.update(
            {
                "status": "PASS" if recall else "FAIL",
                "usage": usage,
                "usage_prompt_tokens": usage.get("prompt_tokens") if usage else None,
                "model_returned": data.get("model"),
                "response_id": data.get("id"),
                "system_fingerprint": data.get("system_fingerprint"),
                "recall": recall,
                "answer_excerpt": answer[:300],
            }
        )
    else:
        error_text = resp.get("error_text") or ""
        if resp.get("timeout"):
            status = "TIMEOUT"
        elif looks_like_context_error(resp.get("status"), error_text):
            status = "CONTEXT_REJECTED"
        elif resp.get("status") is None:
            status = "NET_ERROR"
        else:
            status = "HTTP_ERROR"
        record.update({"status": status, "error": error_text[:800]})
    return record


# --------------------------------------------------------------------------
# Output formatting
# --------------------------------------------------------------------------

_SHORT = {
    "PASS": "PASS", "FAIL": "FAIL", "CONTEXT_REJECTED": "REJ",
    "HTTP_ERROR": "HTTP", "TIMEOUT": "TIME", "NET_ERROR": "NET",
}


def print_matrix(records: list[dict[str, Any]], targets: list[int], depths: list[float]) -> None:
    lookup = {(r["target_tokens"], r["depth_pct"]): r for r in records}
    depth_labels = [f"{d:g}%" for d in depths]
    first_col = 12
    col_w = 8
    header = "target".ljust(first_col) + "".join(lbl.rjust(col_w) for lbl in depth_labels)
    print("\n=== 召回矩阵 (PASS=召回成功  FAIL=未召回  REJ=上下文被拒  HTTP=其它HTTP错  TIME=超时  NET=网络错) ===")
    print(header)
    for target in targets:
        row = f"{target:,}".ljust(first_col)
        for depth in depths:
            rec = lookup.get((target, depth))
            row += (_SHORT.get(rec["status"], "?") if rec else "-").rjust(col_w)
        print(row)
    print()


def write_report(
    path: Path,
    args: argparse.Namespace,
    chat_url: str,
    tokenizer_label: str,
    probe: dict[str, Any] | None,
    targets: list[int],
    depths: list[float],
    records: list[dict[str, Any]],
) -> dict[str, Any]:
    summary: dict[str, Any] = {}
    for target in targets:
        rows = [r for r in records if r["target_tokens"] == target]
        passed = sum(1 for r in rows if r["status"] == "PASS")
        failed = sum(1 for r in rows if r["status"] == "FAIL")
        errors = sum(1 for r in rows if r["status"] not in ("PASS", "FAIL"))
        summary[str(target)] = {
            "total": len(rows),
            "passed": passed,
            "failed": failed,
            "errors": errors,
            "all_pass": len(rows) > 0 and passed == len(rows),
            "statuses": {str(r["depth_pct"]): r["status"] for r in rows},
        }
    models_seen = sorted({str(r["model_returned"]) for r in records if r.get("model_returned")})
    report = {
        "meta": {
            "generated_at": datetime.now(timezone.utc).isoformat(),
            "chat_url": sanitize_url(chat_url),
            "model_requested": args.model,
            "models_echoed_by_responses": models_seen,
            "tokenizer": tokenizer_label,
            "targets": targets,
            "depths": depths,
            "seed": args.seed,
            "probe": probe,
        },
        "summary": summary,
        "runs": records,
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------

EXAMPLES = """examples:
  # 只做元数据探针（1 次极小请求 + /models，几乎不花钱）
  python3 Scripts/verify_context_needle.py --probe-only

  # 先 dry-run：只构造 prompt、统计 token，不发任何请求
  python3 Scripts/verify_context_needle.py --dry-run --targets 500000,800000,950000 --depths 10,50,90

  # 正式跑 1M 窗口矩阵（会消耗大量输入 token，默认会二次确认）
  OPENAI_API_KEY=sk-xxx python3 Scripts/verify_context_needle.py \\
      --base-url https://api.deepseek.com/v1 \\
      --model deepseek-flash \\
      --targets 500000,800000,950000 --depths 10,50,90 --yes

  # 第三方平台若提供固定快照名，可直接用它验证“就是 1214 这版”
  python3 Scripts/verify_context_needle.py --base-url https://<平台>/v1 \\
      --model DeepSeek-V4.1-Flash-1214 --probe-only
"""


def _parse_targets(raw: str) -> list[int]:
    values: list[int] = []
    for part in raw.split(","):
        part = part.strip().replace("_", "")
        if not part:
            continue
        try:
            value = int(part)
        except ValueError as exc:
            raise argparse.ArgumentTypeError(f"无法解析 target: {part!r}") from exc
        if value < 1000:
            raise argparse.ArgumentTypeError("target token 数必须 >= 1000")
        values.append(value)
    if not values:
        raise argparse.ArgumentTypeError("--targets 不能为空")
    return sorted(set(values))


def _parse_depths(raw: str) -> list[float]:
    values: list[float] = []
    for part in raw.split(","):
        part = part.strip().rstrip("%")
        if not part:
            continue
        try:
            value = float(part)
        except ValueError as exc:
            raise argparse.ArgumentTypeError(f"无法解析 depth: {part!r}") from exc
        if not 0 <= value <= 100:
            raise argparse.ArgumentTypeError("depth 必须在 0..100 之间")
        values.append(value)
    if not values:
        raise argparse.ArgumentTypeError("--depths 不能为空")
    return sorted(set(values))


def parse_args(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="验证 OpenAI 兼容接口的模型元数据 + long-context needle-in-haystack 召回。",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=EXAMPLES,
    )
    parser.add_argument(
        "--base-url",
        default=os.environ.get("OPENAI_BASE_URL")
        or os.environ.get("DEEPSEEK_BASE_URL")
        or "https://api.deepseek.com/v1",
        help="OpenAI 兼容 base URL；以 /chat/completions 结尾则直接使用（默认: %(default)s）",
    )
    parser.add_argument(
        "--api-key",
        default=os.environ.get("OPENAI_API_KEY") or os.environ.get("DEEPSEEK_API_KEY") or "",
        help="API key（默认读取 OPENAI_API_KEY / DEEPSEEK_API_KEY）",
    )
    parser.add_argument(
        "--model",
        default="deepseek-flash",
        help="请求里的 model 标识。DeepSeek 官方 API 一直用别名 deepseek-flash（不体现日期）；"
        "第三方平台可用固定快照名如 DeepSeek-V4.1-Flash-1214（默认: %(default)s）",
    )
    parser.add_argument(
        "--targets", default="500000,800000,950000",
        help="目标上下文 token 数，逗号分隔（默认: %(default)s）",
    )
    parser.add_argument(
        "--depths", default="10,50,90",
        help="needle 深度百分比，0=开头 50=中间 100=结尾（默认: %(default)s）",
    )
    parser.add_argument("--max-tokens", type=int, default=64, help="回答最多 token 数（默认: %(default)s）")
    parser.add_argument("--timeout", type=float, default=900.0, help="单次请求超时秒数（默认: %(default)s）")
    parser.add_argument("--seed", type=int, default=20261214, help="filler 语料随机种子（默认: %(default)s）")
    parser.add_argument(
        "--tokenizer", choices=("auto", "heuristic"), default="auto",
        help="token 计数方式：auto=优先 tiktoken，否则启发式（默认: %(default)s）",
    )
    parser.add_argument("--encoding", default="o200k_base", help="tiktoken 编码名（默认: %(default)s）")
    parser.add_argument("--output", default=None, help="结果 JSON 路径（默认: ./needle_results_<UTC时间>.json）")
    parser.add_argument("--dry-run", action="store_true", help="只构造 prompt 并统计 token，不发任何请求")
    parser.add_argument("--probe-only", action="store_true", help="只跑元数据探针（1 次极小请求 + /models）")
    parser.add_argument("--skip-probe", action="store_true", help="跳过元数据探针")
    parser.add_argument("--yes", "-y", action="store_true", help="跳过费用确认（非交互环境必需）")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        targets = _parse_targets(args.targets)
        depths = _parse_depths(args.depths)
    except argparse.ArgumentTypeError as exc:
        print(f"参数错误: {exc}", file=sys.stderr)
        return 2

    chat_url, models_url = endpoints(args.base_url)
    tokenizer = make_tokenizer(args.tokenizer, args.encoding)
    timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    output_path = Path(args.output) if args.output else Path.cwd() / f"needle_results_{timestamp}.json"

    # ---- dry-run: no network at all -------------------------------------
    if args.dry_run:
        print(f"[dry-run] tokenizer = {tokenizer.label}")
        print(f"[dry-run] 目标端点  = {sanitize_url(chat_url)}（不会发起任何请求）")
        pool = FillerPool(tokenizer, 400, args.seed)
        print(f"[dry-run] filler 池: {len(pool.paragraphs)} 段，最短句 {pool.min_sentence} tokens")
        for ti, target in enumerate(targets):
            for di, depth in enumerate(depths):
                started = time.monotonic()
                built = build_prompt(target, depth, pool, tokenizer, args.seed, 1000 + ti * 100 + di)
                offset_pct = 100.0 * built["needle_offset"] / max(1, built["length_chars"])
                print(
                    f"  target={target:>9,}  depth={depth:>5g}%  built≈{built['built_tokens']:>9,} tokens "
                    f"({built['built_tokens'] / target * 100:5.1f}% of target)  "
                    f"chars={built['length_chars']:>10,}  needle@char {offset_pct:5.1f}%  "
                    f"build={time.monotonic() - started:.2f}s"
                )
                del built
        print("[dry-run] 完成：prompt 构造与计数链路正常，未发送任何请求。")
        return 0

    if not args.api_key:
        print(
            "缺少 API key：请设置 OPENAI_API_KEY / DEEPSEEK_API_KEY，或通过 --api-key 传入。",
            file=sys.stderr,
        )
        return 2

    probe: dict[str, Any] | None = None
    if not args.skip_probe:
        probe = run_probe(chat_url, models_url, args.api_key, args.model, args.timeout)
        print_probe(probe)
        if args.probe_only:
            if args.output:
                write_report(output_path, args, chat_url, tokenizer.label, probe, [], [], [])
                print(f"探针结果已写入: {output_path}")
            return 0

    total_cells = len(targets) * len(depths)
    total_input_est = sum(targets) * len(depths)
    print(
        f"计划: {len(targets)} 个长度 x {len(depths)} 个深度 = {total_cells} 次请求，"
        f"输入总量约 {total_input_est:,} tokens（不含每格的开销）。"
    )
    print("提示: 1M 上下文档位的单次请求可能很贵，建议先用 --dry-run 或减小 --targets 试跑。")
    if not args.yes:
        if sys.stdin.isatty():
            answer = input("确认继续并产生 API 费用？[y/N]: ").strip().lower()
            if answer not in ("y", "yes"):
                print("已取消。")
                return 1
        else:
            print("非交互环境且未传 --yes，已中止（避免意外费用）。", file=sys.stderr)
            return 2

    print("[build] 初始化 filler 语料池…", flush=True)
    pool = FillerPool(tokenizer, 400, args.seed)
    records: list[dict[str, Any]] = []

    for ti, target in enumerate(targets):
        for di, depth in enumerate(depths):
            built = build_prompt(target, depth, pool, tokenizer, args.seed, 1000 + ti * 100 + di)
            print(
                f"→ target={target:,} depth={depth:g}% built≈{built['built_tokens']:,} tokens，请求中…",
                end=" ",
                flush=True,
            )
            record = run_cell(
                chat_url, args.api_key, args.model, built["prompt"], built["code"],
                args.max_tokens, args.timeout,
            )
            record.update(
                {
                    "target_tokens": target,
                    "depth_pct": depth,
                    "built_tokens": built["built_tokens"],
                    "length_chars": built["length_chars"],
                    "needle_offset_chars": built["needle_offset"],
                    "needle_offset_pct": round(100.0 * built["needle_offset"] / max(1, built["length_chars"]), 3),
                }
            )
            records.append(record)
            del built  # release the multi-MB prompt before the next iteration

            usage_tok = record.get("usage_prompt_tokens")
            delta = ""
            if isinstance(usage_tok, int) and record.get("built_tokens"):
                delta = f" usage_prompt={usage_tok:,} ({(usage_tok / record['built_tokens'] - 1) * 100:+.1f}% vs built)"
            echo = record.get("model_returned")
            echo_part = f" model={echo!r}" if echo else ""
            err = f" err={record['error'][:160]!r}" if record.get("error") else ""
            print(
                f"{record['status']} latency={record['latency_s']}s{delta}{echo_part}{err}",
                flush=True,
            )

    print_matrix(records, targets, depths)
    if probe:
        echo = (probe.get("chat_probe") or {}).get("model_returned")
        if echo:
            print(f"探针响应 model: {echo!r}")
    all_echoed = sorted({str(r['model_returned']) for r in records if r.get('model_returned')})
    if all_echoed:
        print(f"NIAH 响应中出现的 model 值: {all_echoed}")

    report = write_report(
        output_path, args, chat_url, tokenizer.label, probe, targets, depths, records
    )

    print("\n=== 汇总 ===")
    for target in targets:
        row = report["summary"][str(target)]
        verdict = "全部 PASS" if row["all_pass"] else f"PASS {row['passed']}/{row['total']}，FAIL {row['failed']}，错误 {row['errors']}"
        print(f"  {target:>9,} tokens: {verdict}")
    print(f"结果 JSON: {output_path}")
    print(
        "\n解读提示:\n"
        "  - 所有长度全部 PASS 说明该端点在这些长度下确实能召回；版本号仍以响应 model / system_fingerprint 与官方发布记录为准。\n"
        "  - built 与 usage_prompt 的偏差主要来自本地 tokenizer 近似；判断截断要看「needle 在尾部/中间时是否 FAIL」与「usage 是否远小于 built」。\n"
        "  - 某长度返回 REJ（400/413 context 错误）说明该端点当前有效窗口小于该长度，可能是模型、部署或网关限制。"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
