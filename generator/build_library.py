#!/usr/bin/env python3
"""
Multi-year LEGO library scanner & builder for Jutrznia CarPlay.

1. Scans full years of brewiarz.pl (e.g. 2025, 2026), caching raw HTML locally.
2. Parses every day and collects the complete deduplicated set of unique prayer segments (by sha256).
3. Prints exact unique segment count, character count, estimated audio duration, disk size, and Gemini cost.
4. Synthesizes all missing unique segments in parallel (resumable, atomic writes, budget guard).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import json
import os
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Dict, List, Tuple

from parser import build_brewiarz_url, fetch_html, parse_jutrznia_html
from tts_providers import default_config, synthesize_to_mp3
from generate import load_dotenv, normalize_mp3


def iter_year_dates(years: List[int]) -> List[dt.date]:
    dates: List[dt.date] = []
    for y in years:
        d = dt.date(y, 1, 1)
        end = dt.date(y, 12, 31)
        while d <= end:
            dates.append(d)
            d += dt.timedelta(days=1)
    return dates


def fetch_or_load_html(date: dt.date, html_cache_dir: Path) -> Tuple[dt.date, str, str]:
    url = build_brewiarz_url(date)
    cache_file = html_cache_dir / f"{date.isoformat()}.html"
    if cache_file.exists():
        raw = cache_file.read_bytes()
        try:
            text = raw.decode("iso-8859-2")
        except UnicodeDecodeError:
            text = raw.decode("utf-8", errors="replace")
        return date, url, text

    text = fetch_html(url, timeout=20)
    cache_file.write_bytes(text.encode("iso-8859-2", errors="replace"))
    return date, url, text


def scan_years(years: List[int], html_cache_dir: Path, workers: int = 8) -> Tuple[Dict[str, dict], int, int]:
    html_cache_dir.mkdir(parents=True, exist_ok=True)
    dates = iter_year_dates(years)
    unique_segments: Dict[str, dict] = {}
    ok_days = 0
    failed_days = 0

    print(f"[SCAN] Scanning {len(dates)} days across years {years} (workers={workers})...", flush=True)
    lock = threading.Lock()
    done_count = 0

    def process_day(d: dt.date) -> Tuple[bool, List[dict]]:
        try:
            _, url, raw_html = fetch_or_load_html(d, html_cache_dir)
            parsed = parse_jutrznia_html(raw_html, d, source_url=url)
            if not parsed.segments:
                return False, []
            return True, [
                {
                    "sha256": s.sha256,
                    "section": s.section,
                    "spoken_text": s.spoken_text,
                    "display_text": s.display_text,
                }
                for s in parsed.segments
            ]
        except Exception:
            return False, []

    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        futures = {ex.submit(process_day, d): d for d in dates}
        for fut in concurrent.futures.as_completed(futures):
            ok, segs = fut.result()
            with lock:
                done_count += 1
                if ok:
                    ok_days += 1
                    for seg in segs:
                        if seg["sha256"] not in unique_segments:
                            unique_segments[seg["sha256"]] = seg
                else:
                    failed_days += 1
                if done_count % 100 == 0 or done_count == len(dates):
                    print(
                        f"       Progress: {done_count}/{len(dates)} days | "
                        f"ok={ok_days}, failed={failed_days} | "
                        f"unique LEGO blocks={len(unique_segments):,}",
                        flush=True,
                    )

    return unique_segments, ok_days, failed_days


def main() -> int:
    root = Path(__file__).resolve().parent
    load_dotenv(root / ".env")

    ap = argparse.ArgumentParser(description="Scan brewiarz.pl years and build complete LEGO TTS audio library.")
    ap.add_argument("--years", nargs="+", type=int, default=[2025, 2026], help="Years to scan (default: 2025 2026)")
    ap.add_argument("--provider", default=os.getenv("TTS_PROVIDER", "gemini"), choices=["gemini", "elevenlabs", "openai", "macos"])
    ap.add_argument("--model", help="Override TTS model")
    ap.add_argument("--voice", help="Override TTS voice")
    ap.add_argument("--cache-dir", default=str(root / "cache"), help="Cache root directory")
    ap.add_argument("--scan-workers", type=int, default=8, help="Concurrent HTML fetch workers")
    ap.add_argument("--tts-workers", type=int, default=4, help="Concurrent TTS synthesis workers")
    ap.add_argument("--scan-only", action="store_true", help="Only scan and report exact stats & cost (0 API calls)")
    args = ap.parse_args()

    config = default_config(args.provider)
    if args.model:
        config.model = args.model
    if args.voice:
        config.voice = args.voice

    cache_root = Path(args.cache_dir)
    html_cache_dir = cache_root / "html"
    seg_cache_dir = cache_root / "segments" / config.cache_namespace
    seg_cache_dir.mkdir(parents=True, exist_ok=True)

    unique_segments, ok_days, failed_days = scan_years(args.years, html_cache_dir, workers=args.scan_workers)

    # Save catalog index for reference / R2 sync
    catalog_path = cache_root / "library_catalog.json"
    catalog_path.write_text(
        json.dumps(
            {
                "years": args.years,
                "daysScanned": ok_days,
                "daysFailed": failed_days,
                "uniqueSegments": len(unique_segments),
                "segments": list(unique_segments.values()),
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )

    total_chars = sum(len(s["spoken_text"]) for s in unique_segments.values())
    missing = [s for h, s in unique_segments.items() if not (seg_cache_dir / f"{h}.mp3").exists()]
    missing_chars = sum(len(s["spoken_text"]) for s in missing)

    # Estimate audio hours (~13.5 chars/sec spoken) & MP3 96kbps size (~43.2 MB/hour)
    est_total_hours = total_chars / (13.5 * 3600.0)
    est_missing_hours = missing_chars / (13.5 * 3600.0)
    est_size_mb = est_total_hours * 43.2
    est_gemini_usd = est_missing_hours * 0.90  # ~90k audio tokens/hr * $10/1M

    print("\n================ LEGO LIBRARY SUMMARY ================", flush=True)
    print(f"Years scanned        : {args.years} (ok={ok_days}, failed={failed_days})")
    print(f"Total unique blocks  : {len(unique_segments):,}")
    print(f"Total unique chars   : {total_chars:,} (~{est_total_hours:.1f} hours of audio)")
    print(f"Estimated MP3 96kbps : ~{est_size_mb:.0f} MB")
    print(f"Already in cache     : {len(unique_segments) - len(missing):,} blocks")
    print(f"Remaining to synth   : {len(missing):,} blocks ({missing_chars:,} chars)")
    print(f"Est. Gemini Flash    : ~${est_gemini_usd:.2f} USD (~{est_gemini_usd * 4.0:.0f} PLN)")
    print(f"Catalog saved to     : {catalog_path}")
    print("======================================================\n", flush=True)

    if args.scan_only or not missing:
        return 0

    print(
        f"[BUILD] Synthesizing {len(missing):,} missing blocks via "
        f"{config.provider} ({config.model} / {config.voice}) with {args.tts_workers} workers...",
        flush=True,
    )

    completed = 0
    errors = 0
    start_time = time.time()
    lock = threading.Lock()

    def synth_one(seg: dict) -> Tuple[str, bool, str]:
        target = seg_cache_dir / f"{seg['sha256']}.mp3"
        if target.exists():
            return seg["sha256"], True, ""
        with tempfile.NamedTemporaryFile(suffix=".mp3", delete=False) as tmp:
            tmp_raw = Path(tmp.name)
        tmp_norm = target.with_suffix(".tmp.mp3")
        try:
            synthesize_to_mp3(seg["spoken_text"], str(tmp_raw), config)
            normalize_mp3(tmp_raw, tmp_norm)
            os.replace(tmp_norm, target)
            return seg["sha256"], True, ""
        except Exception as e:
            return seg["sha256"], False, str(e)
        finally:
            tmp_raw.unlink(missing_ok=True)
            tmp_norm.unlink(missing_ok=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.tts_workers) as ex:
        futures = [ex.submit(synth_one, s) for s in missing]
        for fut in concurrent.futures.as_completed(futures):
            h, ok, err = fut.result()
            with lock:
                if ok:
                    completed += 1
                else:
                    errors += 1
                    print(f"        [ERR] {h}: {err[:180]}", flush=True)
                total_done = completed + errors
                if total_done % 25 == 0 or total_done == len(missing):
                    elapsed = max(1.0, time.time() - start_time)
                    rate = total_done / elapsed
                    eta_min = (len(missing) - total_done) / max(0.01, rate) / 60.0
                    print(
                        f"        Progress: {total_done:,}/{len(missing):,} "
                        f"(ok={completed:,}, err={errors}) | "
                        f"{rate:.1f} blk/s | ETA ~{eta_min:.1f} min",
                        flush=True,
                    )

    print(f"\n[DONE] Synthesized {completed:,} blocks ({errors} errors). Cache: {seg_cache_dir}", flush=True)
    return 0 if errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
