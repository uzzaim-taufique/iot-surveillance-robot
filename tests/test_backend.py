import datetime as dt
import uuid

import pytest

pytest.importorskip('fastapi')
from fastapi.testclient import TestClient  # noqa: E402

from activity_db import ActivityRecorder, parse_decision, parse_mission_event, parse_window  # noqa: E402
from backend import main  # noqa: E402

from test_activity_db import TRACK2, decision, window  # noqa: E402


@pytest.fixture()
def client(db_url):
    database = main.Database(db_url)
    main.app.dependency_overrides[main.get_db] = lambda: database
    with TestClient(main.app) as test_client:
        yield test_client
    main.app.dependency_overrides.clear()
    database.close()


def record(db_url, when, mode='walking', windows=(), decisions=(), events=()):
    """Write one session through the real recorder."""
    import psycopg2
    connection = psycopg2.connect(db_url)
    recorder = ActivityRecorder(str(uuid.uuid4()), mode)
    clock = [when]

    def run(fn, *args):
        clock[0] += dt.timedelta(seconds=2)
        with connection.cursor() as cursor:
            commit = fn(cursor, *args, clock[0])
        connection.commit()
        if commit:
            commit()

    with connection.cursor() as cursor:
        recorder.start_session(cursor, when)
    connection.commit()
    for data, camera in windows:
        run(recorder.apply_window, parse_window(data, camera))
    for data in decisions:
        run(recorder.apply_decision, parse_decision(data))
    for data in events:
        data = dict(data, session_id=recorder.session_id)
        run(recorder.apply_mission_event, parse_mission_event(data, recorder.session_id))
    with connection.cursor() as cursor:
        recorder.end_session(cursor, clock[0] + dt.timedelta(seconds=5), 'Session stopped')
    connection.commit()
    connection.close()
    return recorder.session_id


NOW = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
TODAY = NOW.date().isoformat()


@pytest.fixture()
def populated(db_url):
    walking = record(
        db_url, NOW - dt.timedelta(minutes=30), 'walking',
        windows=[(window('walking_reference_match', s), 'external') for s in (10, 12, 14)]
        + [(window('running_reference_match', 16, speed=1.5), 'external')],
        decisions=[decision('walking_alert_candidate'), decision('running_alert_candidate')],
        events=[{'event': 'patrol_leg_completed', 'leg': leg, 'component': 'patrol'}
                for leg in (1, 2, 3, 4)],
    )
    standing = record(
        db_url, NOW - dt.timedelta(minutes=10), 'standing',
        windows=[(window('standing_reference_match', s, track=TRACK2, speed=0.1), 'external')
                 for s in range(10, 42, 2)],
        events=[{'event': 'standing_trigger', 'component': 'observation'},
                {'event': 'observation_reached', 'component': 'observation'}],
    )
    old = record(
        db_url, NOW - dt.timedelta(days=3), 'running',
        windows=[(window('running_reference_match', s, speed=1.6), 'external')
                 for s in (10, 12)],
    )
    return {'walking': walking, 'standing': standing, 'old': old}


def test_health(client):
    body = client.get('/api/health').json()
    assert body == {'status': 'ok', 'database': True, 'schema_version': 1, 'detail': None}


def test_health_reports_database_down():
    database = main.Database('postgresql://nobody@127.0.0.1:1/none')
    main.app.dependency_overrides[main.get_db] = lambda: database
    try:
        with TestClient(main.app) as test_client:
            body = test_client.get('/api/health').json()
            assert body['database'] is False and body['status'] == 'degraded'
            assert test_client.get('/api/activities/recent').status_code == 503
    finally:
        main.app.dependency_overrides.clear()


def test_activities_by_date_and_people(client, populated):
    stats = {row['activity_type']: row for row in
             client.get('/api/activities/by-date', params={'date': TODAY}).json()}
    assert stats['walking']['count'] == 1 and stats['walking']['total_duration_sec'] == 6.0
    assert stats['running']['count'] == 1
    assert stats['standing']['count'] == 1 and stats['standing']['total_duration_sec'] == 32.0
    people = client.get('/api/people/by-date', params={'date': TODAY}).json()
    assert people['count'] == 2 and people['unit'] == 'tracks'


def test_summary(client, populated):
    body = client.get('/api/summary', params={'date': TODAY}).json()
    assert body['sessions'] == 2
    assert body['alerts'] == 2
    assert body['standing_triggers'] == 1
    assert body['observations_reached'] == 1
    assert body['patrol_legs_completed'] == 4


def test_all_activities_filters_and_paging(client, populated):
    page = client.get('/api/activities/all', params={'limit': 2}).json()
    assert page['total'] == 4 and len(page['items']) == 2
    assert page['items'][0]['session_mode'] == 'standing'  # newest first
    running = client.get('/api/activities/all', params={'activity_type': 'running'}).json()
    assert running['total'] == 2
    today = client.get('/api/activities/all', params={'date': TODAY}).json()
    assert today['total'] == 3
    longest = client.get('/api/activities/all', params={'sort': 'longest', 'limit': 1}).json()
    assert longest['items'][0]['duration_sec'] == 32.0
    by_track = client.get('/api/activities/all', params={'track': TRACK2[-6:]}).json()
    assert by_track['total'] == 1
    session = client.get('/api/activities/all',
                         params={'session_id': populated['old']}).json()
    assert session['total'] == 1
    assert client.get('/api/activities/all',
                      params={'activity_type': 'jumping'}).status_code == 422
    # LIKE wildcards in the search box are treated literally
    assert client.get('/api/activities/all', params={'track': '%'}).json()['total'] == 0


def test_timezone_offset_moves_dates(client, populated):
    # 14 hours ahead, today's activity may land on tomorrow; totals stay the same.
    base = client.get('/api/activities/daily', params={'days': 7}).json()
    shifted = client.get('/api/activities/daily',
                         params={'days': 7, 'utc_offset_minutes': 14 * 60}).json()
    total = lambda rows: sum(r['standing'] + r['walking'] + r['running'] for r in rows)  # noqa
    assert total(base) == total(shifted) == 4
    assert len(base) == 7 and base[-1]['date'] == TODAY


def test_max_day_recent_alerts_sessions(client, populated):
    max_day = client.get('/api/activities/max-day').json()
    assert max_day['date'] == TODAY and max_day['count'] == 3
    assert client.get('/api/activities/max-day',
                      params={'activity_type': 'running'}).json()['count'] == 1
    recent = client.get('/api/activities/recent', params={'limit': 1}).json()
    assert recent[0]['activity_type'] == 'standing'
    alerts = client.get('/api/alerts').json()
    assert [a['activity_type'] for a in alerts] == ['running', 'walking']
    acked = client.post(f"/api/alerts/{alerts[0]['alert_id']}/acknowledge").json()
    assert acked['acknowledged'] is True
    assert client.post('/api/alerts/999999/acknowledge').status_code == 404
    sessions = client.get('/api/sessions').json()
    assert len(sessions) == 3
    walking = next(s for s in sessions if s['session_id'] == populated['walking'])
    assert walking['legs_completed'] == 4 and walking['alerts'] == 2
    detail = client.get(f"/api/sessions/{populated['standing']}").json()
    assert [e['event'] for e in detail['events']] == ['standing_trigger', 'observation_reached']
    assert client.get(f'/api/sessions/{uuid.uuid4()}').status_code == 404
    by_session = client.get('/api/activities/by-session',
                            params={'session_id': populated['walking']}).json()
    assert {s['activity_type']: s['count'] for s in by_session} == {
        'standing': 0, 'walking': 1, 'running': 1}
    events = client.get('/api/mission-events', params={'event': 'standing_trigger'}).json()
    assert len(events) == 1
    cameras = client.get('/api/activities/by-camera', params={'date': TODAY}).json()
    assert {c['camera_source'] for c in cameras} == {'external'}


def test_empty_database(client):
    assert client.get('/api/activities/max-day').json() is None
    assert client.get('/api/activities/all').json()['total'] == 0
    stats = client.get('/api/activities/by-date').json()
    assert [s['count'] for s in stats] == [0, 0, 0]
