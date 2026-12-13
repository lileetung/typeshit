#!/usr/bin/env python3
"""Persistent newline-JSON bridge between the Swift app and Qwen3-ASR on MLX.

Polishing goes to the local Strata server from the app itself.
"""

from __future__ import annotations

import json
import sys
import traceback
import wave
from typing import Any

import numpy as np
from mlx_qwen3_asr import Session

SAMPLE_RATE = 16_000


sessions: dict[str, Session] = {}


def emit(payload: dict[str, Any]) -> None:
    print(json.dumps(payload, ensure_ascii=False), flush=True)


def get_session(model: str) -> Session:
    session = sessions.get(model)
    if session is None:
        print(f"Loading {model}", file=sys.stderr, flush=True)
        session = Session(model=model)
        sessions[model] = session
    return session


def load_audio(path: str) -> Any:
    """Read the app's 16 kHz mono 16-bit recordings without ffmpeg.

    Anything else is passed through as a path, which mlx_qwen3_asr decodes
    with ffmpeg when it is installed.
    """
    try:
        with wave.open(path, "rb") as recording:
            if (
                recording.getframerate() == SAMPLE_RATE
                and recording.getnchannels() == 1
                and recording.getsampwidth() == 2
            ):
                return np.frombuffer(recording.readframes(recording.getnframes()), dtype="<i2")
    except (wave.Error, EOFError):
        pass
    return path


def handle(message: dict[str, Any]) -> None:
    request_id = message.get("id")
    message_type = message.get("type")

    if message_type == "ping":
        emit({"id": request_id, "type": "ready"})
        return

    if message_type != "transcribe":
        raise ValueError(f"Unsupported message type: {message_type}")

    model = str(message["model"])
    kwargs: dict[str, Any] = {"verbose": False}
    if message.get("language"):
        kwargs["language"] = message["language"]
    if message.get("context"):
        kwargs["context"] = message["context"]

    result = get_session(model).transcribe(load_audio(str(message["audio"])), **kwargs)
    emit(
        {
            "id": request_id,
            "type": "transcript",
            "text": result.text,
            "language": result.language,
        }
    )


def main() -> None:
    emit({"type": "ready"})
    for raw_line in sys.stdin:
        try:
            line = raw_line.strip()
            if not line:
                continue
            message = json.loads(line)
            handle(message)
        except Exception as error:  # Keep the worker alive after a bad request.
            traceback.print_exc(file=sys.stderr)
            emit(
                {
                    "id": message.get("id") if "message" in locals() else None,
                    "type": "error",
                    "error": str(error),
                }
            )


if __name__ == "__main__":
    main()
