#!/usr/bin/env python3
"""
Jutrznia CarPlay — Daily Audio + Synced Text Generator.

Features:
- Parses brewiarz.pl Jutrznia for any date (default: today).
- Content-addressed LEGO cache per segment (sha256 of spoken text),
  so repeated verses/psalms/prayers are NEVER paid for twice!
- Stitches segments + natural silence pauses into output/today.mp3 via ffmpeg.
- Writes output/today.json with exact startSec / endSec for CarPlay display.
- Supports --dry-run to calculate exact character & credit usage before spending anything.
"""

from __future__ import annotations

import argparse
import calendar
import concurrent.futures
import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from parser import fetch_and_parse, list_day_variants
from tts_providers import default_config, synthesize_to_mp3


def load_dotenv(path: Path) -> None:
    if not path.exists():
        return
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))


def ffprobe_duration(audio_path: Path) -> float:
    out = subprocess.check_output(
        [
            "ffprobe",
            "-v", "error",
            "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1",
            str(audio_path),
        ],
        text=True,
    ).strip()
    return float(out)


def ensure_silence_mp3(silence_dir: Path, ms: int) -> Path:
    silence_dir.mkdir(parents=True, exist_ok=True)
    path = silence_dir / f"silence_{ms}ms.mp3"
    if not path.exists():
        sec = ms / 1000.0
        subprocess.run(
            [
                "ffmpeg", "-y",
                "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono",
                "-t", f"{sec:.3f}",
                "-ar", "44100", "-ac", "1", "-b:a", "96k",
                str(path),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    return path


def normalize_mp3(src: Path, dst: Path) -> None:
    subprocess.run(
        [
            "ffmpeg", "-y", "-i", str(src),
            "-ar", "44100", "-ac", "1", "-b:a", "96k",
            str(dst),
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def main() -> int:
    root = Path(__file__).resolve().parent
    load_dotenv(root / ".env")

    ap = argparse.ArgumentParser(description="Generate synced Jutrznia MP3 + JSON for CarPlay.")
    ap.add_argument("--date", help="Date in YYYY-MM-DD format (default: today)")
    ap.add_argument("--variant", help="Optional brewiarz.pl variant code (e.g. 0912p, 0912a)")
    ap.add_argument("--html-file", help="Optional local brewiarz.pl HTML file (offline testing)")
    ap.add_argument(
        "--provider",
        default=os.getenv("TTS_PROVIDER", "elevenlabs"),
        choices=["elevenlabs", "openai", "gemini", "macos", "dry-run"],
        help="TTS provider to use",
    )
    ap.add_argument("--model", help="Override TTS model")
    ap.add_argument("--voice", help="Override TTS voice / voice_id")
    ap.add_argument("--cache-dir", default=str(root / "cache"), help="Segment audio cache directory")
    ap.add_argument("--output-dir", default=str(root / "output"), help="Output directory for today.mp3 & today.json")
    ap.add_argument("--audio-url", default="today.mp3", help="audioUrl field written to today.json")
    ap.add_argument("--section-pause-ms", type=int, default=5000, help="Pause in ms before each new section/psalm (default: 5000)")
    ap.add_argument("--workers", type=int, default=5, help="Parallel TTS synthesis workers (default: 5)")
    ap.add_argument("--cache-only", action="store_true", help="Never call TTS API; fail if any segment is missing from cache")
    ap.add_argument("--dry-run", action="store_true", help="Only parse and print character/cost estimate")
    args = ap.parse_args()

    target_date = dt.date.fromisoformat(args.date) if args.date else dt.date.today()
    config = default_config("dry-run" if args.dry_run else args.provider)
    if args.model:
        config.model = args.model
    if args.voice:
        config.voice = args.voice

    print(f"[1/4] Fetching & parsing Jutrznia for {target_date.isoformat()}...")
    parsed = fetch_and_parse(date=target_date, html_file=args.html_file, preferred_variant=args.variant)
    print(f"      Title: {parsed.liturgical_title}")
    print(f"      Segments: {len(parsed.segments)}")
    print(f"      Total spoken chars: {parsed.total_spoken_chars:,} (unique today: {parsed.unique_spoken_chars:,})")

    cache_root = Path(args.cache_dir)
    seg_cache_dir = cache_root / "segments" / config.cache_namespace
    seg_cache_dir.mkdir(parents=True, exist_ok=True)
    output_dir = Path(args.output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    # Calculate cache hit vs miss
    missing_hashes = {}
    for seg in parsed.segments:
        cached_file = seg_cache_dir / f"{seg.sha256}.mp3"
        if not cached_file.exists():
            missing_hashes[seg.sha256] = seg.spoken_text

    missing_chars = sum(len(t) for t in missing_hashes.values())
    print(f"      Cache hits: {len(parsed.segments) - len(missing_hashes)}/{len(parsed.segments)} | New chars to synthesize: {missing_chars:,}")

    if args.dry_run or config.provider == "dry-run":
        print("\n--- DRY RUN COST ESTIMATE ---")
        print(f"  ElevenLabs Multilingual v2 (1.0 cr/char): ~{missing_chars:,} credits")
        print(f"  ElevenLabs Flash v2.5      (0.5 cr/char): ~{int(missing_chars * 0.5):,} credits")
        print(f"  OpenAI tts-1               ($15 / 1M)   : ~${missing_chars * 15 / 1_000_000:.4f}")
        print(f"  OpenAI tts-1-hd            ($30 / 1M)   : ~${missing_chars * 30 / 1_000_000:.4f}")
        # Also write preview JSON with estimated timings so iOS app can preview text immediately
        t = 0.0
        preview_segments = []
        for seg in parsed.segments:
            est_dur = max(2.0, len(seg.spoken_text) / 14.5)
            preview_segments.append({
                "id": seg.id,
                "section": seg.section,
                "subsection": seg.subsection,
                "text": seg.display_text,
                "startSec": round(t, 2),
                "endSec": round(t + est_dur, 2),
            })
            t += est_dur + (seg.pause_after_ms / 1000.0)
        preview_json = {
            "date": parsed.date,
            "title": parsed.liturgical_title,
            "sourceUrl": parsed.source_url,
            "audioUrl": args.audio_url,
            "durationSec": round(t, 2),
            "segments": preview_segments,
        }
        (output_dir / "today_preview.json").write_text(
            json.dumps(preview_json, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print(f"\nSaved text preview to: {output_dir / 'today_preview.json'}")
        return 0

    if args.cache_only and missing_hashes:
        print(f"ERROR: --cache-only enabled, but {len(missing_hashes)} segments are missing from {seg_cache_dir}!", file=sys.stderr)
        return 2

    print(f"[2/4] Synthesizing {len(missing_hashes)} missing segments via {config.provider} ({config.model} / {config.voice}, workers={args.workers})...", flush=True)
    if missing_hashes:
        def synth_job(item: tuple[str, str]) -> str:
            digest, spoken_text = item
            cached_file = seg_cache_dir / f"{digest}.mp3"
            if cached_file.exists():
                return digest
            with tempfile.NamedTemporaryFile(suffix=".mp3", delete=False) as tmp:
                tmp_raw = Path(tmp.name)
            tmp_norm = cached_file.with_suffix(".tmp.mp3")
            try:
                synthesize_to_mp3(spoken_text, str(tmp_raw), config)
                normalize_mp3(tmp_raw, tmp_norm)
                os.replace(tmp_norm, cached_file)
                return digest
            finally:
                tmp_raw.unlink(missing_ok=True)
                tmp_norm.unlink(missing_ok=True)

        total_missing = len(missing_hashes)
        done = 0
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.workers)) as ex:
            futures = [ex.submit(synth_job, kv) for kv in missing_hashes.items()]
            for fut in concurrent.futures.as_completed(futures):
                fut.result()
                done += 1
                if done % 5 == 0 or done == total_missing:
                    print(f"      Synthesized {done}/{total_missing} segments...", flush=True)

    print("[3/4] Measuring timings & stitching final MP3...")
    silence_dir = cache_root / "silence"
    concat_entries = []
    timeline_segments = []
    cursor = 0.0

    for idx, seg in enumerate(parsed.segments):
        # Insert longer contemplative pause before each new major section or psalm/canticle
        if idx > 0 and args.section_pause_ms > 0:
            prev = parsed.segments[idx - 1]
            if seg.section != prev.section or seg.subsection != prev.subsection:
                sec_sil = ensure_silence_mp3(silence_dir, args.section_pause_ms)
                sec_sil_dur = ffprobe_duration(sec_sil)
                concat_entries.append(sec_sil)
                cursor += sec_sil_dur

        seg_file = seg_cache_dir / f"{seg.sha256}.mp3"
        dur = ffprobe_duration(seg_file)
        timeline_segments.append({
            "id": seg.id,
            "section": seg.section,
            "subsection": seg.subsection,
            "text": seg.display_text,
            "startSec": round(cursor, 3),
            "endSec": round(cursor + dur, 3),
        })
        concat_entries.append(seg_file)
        cursor += dur

        # Only add short inter-stanza pause if next segment stays in the same section/subsection
        is_last = idx == len(parsed.segments) - 1
        next_is_new_section = (
            not is_last
            and (
                parsed.segments[idx + 1].section != seg.section
                or parsed.segments[idx + 1].subsection != seg.subsection
            )
        )
        if seg.pause_after_ms > 0 and not is_last and not next_is_new_section:
            sil_file = ensure_silence_mp3(silence_dir, seg.pause_after_ms)
            sil_dur = ffprobe_duration(sil_file)
            concat_entries.append(sil_file)
            cursor += sil_dur

    final_mp3 = output_dir / "today.mp3"
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8") as lst:
        for p in concat_entries:
            escaped = str(p.resolve()).replace("'", "'\\''")
            lst.write(f"file '{escaped}'\n")
        concat_list_path = Path(lst.name)

    try:
        subprocess.run(
            [
                "ffmpeg", "-y", "-f", "concat", "-safe", "0",
                "-i", str(concat_list_path),
                "-c:a", "libmp3lame", "-ar", "44100", "-ac", "1", "-b:a", "96k",
                str(final_mp3),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    finally:
        concat_list_path.unlink(missing_ok=True)

    actual_total = ffprobe_duration(final_mp3)

    # Collect upcoming days in the current month (and next month if within 2 days of month end)
    # that have >1 liturgical variant, politely with a small delay so brewiarz.pl is never hammered.
    upcoming_options = []
    if not args.html_file:
        repo_root = root.parent
        choices_dir = repo_root / "choices"
        last_day = calendar.monthrange(target_date.year, target_date.month)[1]
        scan_end = dt.date(target_date.year, target_date.month, last_day)
        d = target_date + dt.timedelta(days=1)
        while d <= scan_end:
            variants = list_day_variants(d)
            if len(variants) > 1:
                chosen_code = None
                choice_file = choices_dir / f"{d.isoformat()}.txt"
                if choice_file.exists():
                    val = choice_file.read_text(encoding="utf-8").strip()
                    if val:
                        chosen_code = val
                upcoming_options.append({
                    "date": d.isoformat(),
                    "chosenCode": chosen_code,
                    "variants": variants,
                })
            time.sleep(0.25)
            d += dt.timedelta(days=1)

    tomorrow_iso = (target_date + dt.timedelta(days=1)).isoformat()
    tomorrow_opt = next((o for o in upcoming_options if o["date"] == tomorrow_iso), None)

    manifest = {
        "date": parsed.date,
        "title": parsed.liturgical_title,
        "sourceUrl": parsed.source_url,
        "audioUrl": args.audio_url,
        "durationSec": round(actual_total, 2),
        "segments": timeline_segments,
        "tomorrowOptions": tomorrow_opt,
        "upcomingOptions": upcoming_options,
    }
    final_json = output_dir / "today.json"
    final_json.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")

    print(f"[4/4] Done!")
    print(f"      Audio : {final_mp3} ({actual_total / 60:.1f} min, {final_mp3.stat().st_size / 1_048_576:.2f} MB)")
    print(f"      JSON  : {final_json}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
