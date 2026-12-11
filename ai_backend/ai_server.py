"""AI Commander: turns typed or spoken requests into app navigation commands.

Run on Windows (so /ai/listen can use the PC microphone) from the repo root:

    set GROQ_API_KEY=...            (PowerShell: $env:GROQ_API_KEY="...")
    uvicorn ai_backend.ai_server:app --host 127.0.0.1 --port 5050

Without GROQ_API_KEY, typed requests still work through a keyword matcher, and
voice input is unavailable. The commander only chooses a screen and its
filters (see app_schema.json). It cannot start processes or move the robot.

Environment:
  GROQ_API_KEY        Groq key (optional)
  GROQ_CHAT_MODEL     default openai/gpt-oss-20b
  LISTEN_SECONDS      recording length when sounddevice is used (default 6)
  GROQ_WHISPER_MODEL  default whisper-large-v3-turbo
"""
from __future__ import annotations

import datetime as dt
import json
import os
import re
from pathlib import Path
from typing import Any, Optional

import httpx
from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field

SCHEMA_PATH = Path(__file__).with_name('app_schema.json')
SCHEMA: dict = json.loads(SCHEMA_PATH.read_text())
GROQ_URL = 'https://api.groq.com/openai/v1'
CHAT_MODEL = os.environ.get('GROQ_CHAT_MODEL', 'openai/gpt-oss-20b')
WHISPER_MODEL = os.environ.get('GROQ_WHISPER_MODEL', 'whisper-large-v3-turbo')
MAX_AUDIO_BYTES = 20 * 1024 * 1024
LISTEN_SECONDS = float(os.environ.get('LISTEN_SECONDS', '6'))
DATE_PATTERN = re.compile(r'\d{4}-\d{2}-\d{2}')

app = FastAPI(title='AI Commander', version='1.0.0')
app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r'^https?://(localhost|127\.0\.0\.1)(:\d+)?$',
    allow_methods=['GET', 'POST'],
    allow_headers=['*'],
)


class Query(BaseModel):
    query: str = Field(min_length=1, max_length=500)
    today: Optional[dt.date] = Field(
        None, description="Caller's local date, used for words like 'today' or 'yesterday'")


class Command(BaseModel):
    success: bool
    query: str
    screen: Optional[str]
    fields: dict[str, Any] = {}
    reply: str
    source: str


def api_key() -> Optional[str]:
    key = os.environ.get('GROQ_API_KEY', '').strip()
    return key or None


# -- validation ---------------------------------------------------------------
def clean_fields(screen: str, fields: Any) -> dict:
    """Keep only fields the schema allows for this screen, with valid values."""
    allowed = SCHEMA['screens'][screen].get('fields', {})
    if not isinstance(fields, dict):
        return {}
    result = {}
    for name, value in fields.items():
        spec = allowed.get(name)
        if spec is None or value is None:
            continue
        kind = spec['type']
        if kind == 'enum' and value in spec['values']:
            result[name] = value
        elif kind == 'date' and isinstance(value, str) and DATE_PATTERN.fullmatch(value):
            try:
                dt.date.fromisoformat(value)
                result[name] = value
            except ValueError:
                pass
        elif kind == 'text' and isinstance(value, str) and value.strip():
            result[name] = value.strip()[:spec.get('max_length', 80)]
    return result


def validated(query: str, screen: Any, fields: Any, reply: Any, source: str) -> Command:
    if screen not in SCHEMA['screens']:
        return Command(success=False, query=query, screen=None, fields={},
                       reply=str(reply or "I couldn't match that to a screen."), source=source)
    title = SCHEMA['screens'][screen]['description'].split(':')[0]
    return Command(success=True, query=query, screen=screen,
                   fields=clean_fields(screen, fields),
                   reply=str(reply or f'Opening {title}.')[:300], source=source)


# -- offline keyword matcher -------------------------------------------------------
RULES = (
    ('records', ('record', 'history', 'table', 'database', 'past activit')),
    ('analytics', ('analytic', 'dashboard', 'statistic', 'stats', 'chart', 'report', 'summary')),
    ('map', ('map', 'path', 'where is the robot', 'robot position', 'navigation view')),
    ('camera', ('camera', 'video', 'feed', 'preview', 'yolo', 'bounding')),
    ('activity_log', ('log', 'alert', 'notification')),
    ('status', ('status', 'health', 'process state', 'system')),
    ('launcher', ('launch', 'start', 'stop', 'gazebo', 'rviz', 'simulation', 'amcl')),
    ('activity', ('activity', 'detect', 'walking', 'running', 'standing', 'timer')),
)


def rule_fields(screen: str, text: str, today: dt.date) -> dict:
    fields: dict = {}
    if screen == 'camera':
        if 'yolo' in text or 'pose' in text or 'bounding' in text:
            fields['source'] = 'yolo'
        elif 'robot' in text:
            fields['source'] = 'robot'
        elif 'external' in text or 'fixed' in text:
            fields['source'] = 'external'
    if screen in ('records', 'analytics'):
        if 'yesterday' in text:
            fields['date'] = (today - dt.timedelta(days=1)).isoformat()
        elif 'today' in text:
            fields['date'] = today.isoformat()
        found = DATE_PATTERN.search(text)
        if found:
            fields['date'] = found.group(0)
    if screen == 'records':
        for name in ('standing', 'walking', 'running'):
            if name in text:
                fields['activity_type'] = name
        if 'robot' in text:
            fields['camera_source'] = 'robot'
        elif 'external' in text:
            fields['camera_source'] = 'external'
    return fields


def rule_agent(query: str, today: dt.date) -> Command:
    text = query.lower()
    for screen, words in RULES:
        if any(word in text for word in words):
            return validated(query, screen, rule_fields(screen, text, today), None, 'rules')
    return validated(query, None, {}, "I couldn't match that to a screen. Try 'show the map' "
                     "or 'open running records from today'.", 'rules')


# -- Groq ------------------------------------------------------------------------
def system_prompt(today: dt.date) -> str:
    return (
        'You control navigation in a surveillance robot dashboard. Choose the one screen '
        'that best answers the request and fill only the fields it supports. You can only '
        'open screens; you cannot start processes, stop processes or move the robot. If '
        'asked to, choose the closest screen and say in the reply what the user must do.\n'
        f"Today's date is {today.isoformat()}. Dates must be YYYY-MM-DD.\n"
        'Reply with JSON only: {"screen": <name or null>, "fields": {...}, '
        '"reply": <one short sentence for the user>}.\n'
        'Screens:\n' + json.dumps(SCHEMA['screens'], indent=1)
    )


def groq_agent(query: str, today: dt.date, key: str, client: httpx.Client) -> Command:
    body = {
        'model': CHAT_MODEL,
        'temperature': 0,
        # Reasoning models (gpt-oss) spend tokens thinking before the JSON answer.
        'max_tokens': 1000,
        'response_format': {'type': 'json_object'},
        'messages': [
            {'role': 'system', 'content': system_prompt(today)},
            {'role': 'user', 'content': query},
        ],
    }
    if 'gpt-oss' in CHAT_MODEL:
        body['reasoning_effort'] = 'low'
    response = client.post(f'{GROQ_URL}/chat/completions',
                           headers={'Authorization': f'Bearer {key}'}, json=body, timeout=15)
    response.raise_for_status()
    content = response.json()['choices'][0]['message']['content']
    data = json.loads(content)
    if not isinstance(data, dict):
        raise ValueError('Model did not return a JSON object')
    return validated(query, data.get('screen'), data.get('fields'), data.get('reply'), 'groq')


def run_agent(query: str, today: Optional[dt.date] = None,
              client: Optional[httpx.Client] = None) -> Command:
    today = today or dt.date.today()
    key = api_key()
    if key:
        own = client is None
        client = client or httpx.Client()
        try:
            return groq_agent(query, today, key, client)
        except (httpx.HTTPError, ValueError, KeyError, IndexError, TypeError):
            # Fall back so a network or model problem never blocks navigation.
            command = rule_agent(query, today)
            command.source = 'rules (Groq unavailable)'
            return command
        finally:
            if own:
                client.close()
    return rule_agent(query, today)


def transcribe(audio: bytes, filename: str, key: str) -> str:
    with httpx.Client() as client:
        response = client.post(
            f'{GROQ_URL}/audio/transcriptions',
            headers={'Authorization': f'Bearer {key}'},
            data={'model': WHISPER_MODEL, 'response_format': 'json', 'language': 'en'},
            files={'file': (filename, audio)},
            timeout=30,
        )
        response.raise_for_status()
        return str(response.json().get('text', '')).strip()


def require_key() -> str:
    key = api_key()
    if key is None:
        raise HTTPException(503, 'Voice input needs GROQ_API_KEY on the AI server.')
    return key


def command_from_speech(audio: bytes, filename: str, today: Optional[dt.date]) -> Command:
    key = require_key()
    try:
        text = transcribe(audio, filename, key)
    except httpx.HTTPError as error:
        raise HTTPException(502, f'Transcription failed: {error}') from error
    if not text:
        raise HTTPException(422, 'No speech was recognised.')
    return run_agent(text[:500], today)


# -- endpoints -----------------------------------------------------------------
@app.get('/ai/health')
def health():
    return {'status': 'ok', 'groq': api_key() is not None, 'microphone': microphone_backend(),
            'chat_model': CHAT_MODEL, 'whisper_model': WHISPER_MODEL}


@app.get('/ai/schema')
def schema():
    return SCHEMA


@app.post('/ai', response_model=Command)
def ai_command(data: Query):
    return run_agent(data.query.strip(), data.today)


@app.post('/ai/transcribe', response_model=Command)
async def ai_transcribe(audio: UploadFile = File(...), today: Optional[dt.date] = None):
    """For clients that record audio themselves (any format Whisper accepts)."""
    content = await audio.read(MAX_AUDIO_BYTES + 1)
    if len(content) > MAX_AUDIO_BYTES:
        raise HTTPException(413, 'Audio is larger than 20 MB.')
    return command_from_speech(content, audio.filename or 'audio.wav', today)


def microphone_backend() -> Optional[str]:
    """Which microphone library is installed: SpeechRecognition or sounddevice."""
    for name in ('speech_recognition', 'sounddevice'):
        try:
            __import__(name)
            return name
        except (ImportError, OSError):
            continue
    return None


def record_with_speech_recognition() -> bytes:
    import speech_recognition as sr
    recognizer = sr.Recognizer()
    try:
        with sr.Microphone() as source:
            recognizer.adjust_for_ambient_noise(source, duration=0.4)
            audio = recognizer.listen(source, timeout=5, phrase_time_limit=10)
    except sr.WaitTimeoutError as error:
        raise HTTPException(408, 'No speech heard within 5 seconds.') from error
    except (OSError, AttributeError) as error:
        raise HTTPException(503, f'Microphone unavailable: {error}') from error
    return audio.get_wav_data()


def record_with_sounddevice(seconds: float = LISTEN_SECONDS, rate: int = 16000) -> bytes:
    """Fixed-length recording; works on Python versions without PyAudio wheels."""
    import io
    import wave
    import sounddevice as sd
    try:
        audio = sd.rec(int(seconds * rate), samplerate=rate, channels=1, dtype='int16')
        sd.wait()
    except Exception as error:  # PortAudioError when no input device is available
        raise HTTPException(503, f'Microphone unavailable: {error}') from error
    buffer = io.BytesIO()
    with wave.open(buffer, 'wb') as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(rate)
        output.writeframes(audio.tobytes())
    return buffer.getvalue()


@app.get('/ai/listen', response_model=Command)
def ai_listen(today: Optional[dt.date] = None):
    """Record from this computer's default microphone, then transcribe and act."""
    require_key()
    backend = microphone_backend()
    if backend == 'speech_recognition':
        audio = record_with_speech_recognition()
    elif backend == 'sounddevice':
        audio = record_with_sounddevice()
    else:
        raise HTTPException(501, 'Microphone support needs: pip install sounddevice numpy '
                                 '(or SpeechRecognition pyaudio)')
    return command_from_speech(audio, 'audio.wav', today)
