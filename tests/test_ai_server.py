import datetime as dt
import json

import httpx
import pytest

pytest.importorskip('fastapi')
from fastapi.testclient import TestClient  # noqa: E402

from ai_backend import ai_server  # noqa: E402

TODAY = dt.date(2026, 11, 23)


@pytest.fixture(autouse=True)
def no_key(monkeypatch):
    monkeypatch.delenv('GROQ_API_KEY', raising=False)


@pytest.mark.parametrize('query, screen, fields', [
    ('show me the running records from yesterday', 'records',
     {'activity_type': 'running', 'date': '2026-11-22'}),
    ('open the robot camera', 'camera', {'source': 'robot'}),
    ('show the yolo pose view', 'camera', {'source': 'yolo'}),
    ('where is the robot on the map', 'map', {}),
    ('analytics for 2026-11-01', 'analytics', {'date': '2026-11-01'}),
    ('any new alerts?', 'activity_log', {}),
    ('start gazebo', 'launcher', {}),
    ('system status', 'status', {}),
])
def test_rule_agent(query, screen, fields):
    command = ai_server.run_agent(query, TODAY)
    assert command.success and command.screen == screen and command.fields == fields
    assert command.source == 'rules'


def test_rule_agent_no_match():
    command = ai_server.run_agent('tell me a joke', TODAY)
    assert not command.success and command.screen is None


def groq_client(content, status=200):
    def handler(request):
        assert request.headers['Authorization'] == 'Bearer test-key'
        body = json.loads(request.content)
        assert body['response_format'] == {'type': 'json_object'}
        return httpx.Response(status, json={'choices': [{'message': {'content': content}}]})
    return httpx.Client(transport=httpx.MockTransport(handler))


def test_groq_result_is_validated(monkeypatch):
    monkeypatch.setenv('GROQ_API_KEY', 'test-key')
    content = json.dumps({'screen': 'records', 'reply': 'Here you go.',
                          'fields': {'activity_type': 'running', 'date': '2026-13-45',
                                     'camera_source': 'drone', 'track': '  abc  ',
                                     'unknown': 1}})
    command = ai_server.run_agent('running records', TODAY, groq_client(content))
    assert command.source == 'groq'
    assert command.fields == {'activity_type': 'running', 'track': 'abc'}
    assert command.reply == 'Here you go.'


def test_groq_unknown_screen_is_refused(monkeypatch):
    monkeypatch.setenv('GROQ_API_KEY', 'test-key')
    content = json.dumps({'screen': 'move_robot', 'fields': {}, 'reply': 'Moving.'})
    command = ai_server.run_agent('drive forward', TODAY, groq_client(content))
    assert not command.success and command.screen is None


def test_groq_failure_falls_back_to_rules(monkeypatch):
    monkeypatch.setenv('GROQ_API_KEY', 'test-key')
    command = ai_server.run_agent('show the map', TODAY, groq_client('{}', status=500))
    assert command.screen == 'map' and command.source.startswith('rules')
    command = ai_server.run_agent('show the map', TODAY, groq_client('not json'))
    assert command.screen == 'map'


def test_endpoints():
    client = TestClient(ai_server.app)
    body = client.post('/ai', json={'query': 'open records', 'today': '2026-11-23'}).json()
    assert body['screen'] == 'records' and body['success']
    assert client.post('/ai', json={'query': ''}).status_code == 422
    assert client.get('/ai/health').json()['groq'] is False
    assert 'records' in client.get('/ai/schema').json()['screens']
    # voice needs a key
    assert client.get('/ai/listen').status_code == 503
    response = client.post('/ai/transcribe', files={'audio': ('a.wav', b'RIFF')})
    assert response.status_code == 503
