#!/usr/bin/env python3
"""
Pluggable Text-to-Speech providers for Jutrznia generator.
Zero external pip dependencies (uses Python 3 stdlib + ffmpeg for macOS say).
"""

from __future__ import annotations

import base64
import json
import os
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from dataclasses import dataclass


@dataclass
class TTSConfig:
    provider: str  # elevenlabs | openai | gemini | macos | dry-run
    model: str
    voice: str
    speed: float = 0.95

    @property
    def cache_namespace(self) -> str:
        safe_voice = "".join(c if c.isalnum() or c in "-_" else "_" for c in self.voice)
        safe_model = "".join(c if c.isalnum() or c in "-_" else "_" for c in self.model)
        return f"{self.provider}_{safe_model}_{safe_voice}"


def default_config(provider: str) -> TTSConfig:
    p = provider.lower().strip()
    if p == "elevenlabs":
        return TTSConfig(
            provider="elevenlabs",
            model=os.getenv("ELEVENLABS_MODEL", "eleven_multilingual_v2"),
            # Default: "Adam" or user's chosen Polish voice ID from ElevenLabs
            voice=os.getenv("ELEVENLABS_VOICE_ID", "pNInz6obpgDQGcFmaJgB"),
            speed=float(os.getenv("TTS_SPEED", "0.95")),
        )
    if p == "openai":
        return TTSConfig(
            provider="openai",
            model=os.getenv("OPENAI_TTS_MODEL", "gpt-4o-mini-tts"),
            voice=os.getenv("OPENAI_TTS_VOICE", "onyx"),
            speed=float(os.getenv("TTS_SPEED", "0.92")),
        )
    if p == "gemini":
        return TTSConfig(
            provider="gemini",
            model=os.getenv("GEMINI_TTS_MODEL", "gemini-2.5-flash-preview-tts"),
            voice=os.getenv("GEMINI_TTS_VOICE", "Charon"),
            speed=1.0,
        )
    if p == "macos":
        return TTSConfig(
            provider="macos",
            model="say",
            voice=os.getenv("MACOS_VOICE", "Zosia"),
            speed=float(os.getenv("TTS_SPEED", "165")),  # words per minute
        )
    return TTSConfig(provider="dry-run", model="none", voice="none")


def synthesize_to_mp3(text: str, output_mp3: str, config: TTSConfig) -> None:
    if config.provider == "elevenlabs":
        _synth_elevenlabs(text, output_mp3, config)
    elif config.provider == "openai":
        _synth_openai(text, output_mp3, config)
    elif config.provider == "gemini":
        _synth_gemini(text, output_mp3, config)
    elif config.provider == "macos":
        _synth_macos_say(text, output_mp3, config)
    else:
        raise ValueError(f"Unsupported TTS provider: {config.provider}")


def _synth_elevenlabs(text: str, output_mp3: str, config: TTSConfig) -> None:
    api_key = os.getenv("ELEVENLABS_API_KEY", "").strip()
    if not api_key:
        raise RuntimeError("Missing ELEVENLABS_API_KEY environment variable.")

    url = f"https://api.elevenlabs.io/v1/text-to-speech/{config.voice}?output_format=mp3_44100_128"
    payload = {
        "text": text,
        "model_id": config.model,
        "language_code": "pl",
        "voice_settings": {
            "stability": 0.60,
            "similarity_boost": 0.78,
            "style": 0.15,
            "use_speaker_boost": True,
            "speed": config.speed,
        },
    }
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        headers={
            "xi-api-key": api_key,
            "Content-Type": "application/json",
            "Accept": "audio/mpeg",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            audio = resp.read()
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"ElevenLabs API error {e.code}: {body}") from e

    with open(output_mp3, "wb") as f:
        f.write(audio)


def _synth_openai(text: str, output_mp3: str, config: TTSConfig) -> None:
    api_key = os.getenv("OPENAI_API_KEY", "").strip()
    if not api_key:
        raise RuntimeError("Missing OPENAI_API_KEY environment variable.")

    url = "https://api.openai.com/v1/audio/speech"
    payload = {
        "model": config.model,
        "voice": config.voice,
        "input": text,
        "response_format": "mp3",
        "speed": config.speed,
    }
    if config.model == "gpt-4o-mini-tts":
        payload["instructions"] = (
            "Czytaj spokojnym, ciepłym, modlitewnym i dostojnym głosem lektora "
            "w języku polskim, z naturalnymi pauzami na przecinkach i końcach wersów."
        )
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            audio = resp.read()
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"OpenAI TTS error {e.code}: {body}") from e

    with open(output_mp3, "wb") as f:
        f.write(audio)


def _synth_gemini(text: str, output_mp3: str, config: TTSConfig) -> None:
    api_key = os.getenv("GEMINI_API_KEY", "").strip()
    if not api_key:
        raise RuntimeError("Missing GEMINI_API_KEY environment variable.")

    url = (
        f"https://generativelanguage.googleapis.com/v1beta/models/"
        f"{config.model}:generateContent?key={api_key}"
    )
    pcm_bytes = None
    for attempt in range(6):
        prompt_prefix = (
            "Read this Polish Catholic morning prayer (Jutrznia) in a calm, warm, "
            "unhurried, and reverent liturgical lector voice, with clear native Polish "
            "pronunciation and gentle pauses:\n\n"
            if attempt < 3
            else "Przeczytaj spokojnym, naturalnym polskim głosem:\n\n"
        )
        payload = {
            "contents": [{"parts": [{"text": prompt_prefix + text}]}],
            "generationConfig": {
                "responseModalities": ["AUDIO"],
                "speechConfig": {
                    "voiceConfig": {
                        "prebuiltVoiceConfig": {"voiceName": config.voice}
                    }
                },
            },
        }
        data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            url,
            data=data,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=90) as resp:
                result = json.loads(resp.read().decode("utf-8"))
            candidates = result.get("candidates") or []
            parts = candidates[0].get("content", {}).get("parts", []) if candidates else []
            inline = next((p.get("inlineData") for p in parts if isinstance(p, dict) and p.get("inlineData")), None)
            if inline and inline.get("data"):
                pcm_bytes = base64.b64decode(inline["data"])
                break
            reason = candidates[0].get("finishReason", "EMPTY") if candidates else "NO_CANDIDATES"
            if attempt < 5:
                wait_sec = 5 * (attempt + 1)
                print(f"        [Gemini empty audio: {reason}] retrying in {wait_sec}s...", flush=True)
                time.sleep(wait_sec)
                continue
            raise RuntimeError(f"Gemini TTS returned no audio after retries ({reason}): {str(result)[:300]}")
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", errors="replace")
            if e.code in (429, 500, 503) and attempt < 5:
                wait_sec = min(60, 12 * (attempt + 1))
                print(f"        [Gemini {e.code}] rate-limited/busy, waiting {wait_sec}s before retry...", flush=True)
                time.sleep(wait_sec)
                continue
            raise RuntimeError(f"Gemini TTS error {e.code}: {body}") from e
        except (urllib.error.URLError, ConnectionResetError, TimeoutError, OSError) as e:
            if attempt < 5:
                wait_sec = 5 * (attempt + 1)
                print(f"        [Gemini network error: {e}] waiting {wait_sec}s before retry...", flush=True)
                time.sleep(wait_sec)
                continue
            raise

    assert pcm_bytes is not None

    with tempfile.NamedTemporaryFile(suffix=".pcm", delete=False) as tmp:
        tmp.write(pcm_bytes)
        tmp_path = tmp.name

    try:
        subprocess.run(
            [
                "ffmpeg", "-y", "-f", "s16le", "-ar", "24000", "-ac", "1",
                "-i", tmp_path, "-b:a", "96k", output_mp3,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    finally:
        os.unlink(tmp_path)


def _synth_macos_say(text: str, output_mp3: str, config: TTSConfig) -> None:
    with tempfile.NamedTemporaryFile(suffix=".aiff", delete=False) as tmp:
        tmp_aiff = tmp.name

    try:
        subprocess.run(
            ["say", "-v", config.voice, "-r", str(int(config.speed)), "-o", tmp_aiff, text],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-i", tmp_aiff, "-ar", "44100", "-ac", "1", "-b:a", "96k", output_mp3],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    finally:
        if os.path.exists(tmp_aiff):
            os.unlink(tmp_aiff)
