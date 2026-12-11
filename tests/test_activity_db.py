import datetime as dt
import time
import uuid

import pytest

from activity_db import (
    ActivityRecorder, DatabaseWriter, InvalidMessage, parse_decision,
    parse_mission_event, parse_window, route_id_for,
)

TRACK = 'a' * 32 + ':1'
TRACK2 = 'a' * 32 + ':2'
ROUTE = {'frame_id': 'map', 'waypoints': [{'x': 1.0, 'y': 2.0, 'yaw': 0.0}] * 3}
T0 = dt.datetime(2026, 11, 20, 10, 0, tzinfo=dt.timezone.utc)


def window(result, start, end=None, track=TRACK, speed=0.8, **extra):
    end = start + 2.0 if end is None else end
    data = {
        'preview': True, 'method': 'normalized_hip_speed_reference', 'result': result,
        'reason': None, 'speed_torso_lengths_per_second': speed, 'source_time': end,
        'window_start': start, 'window_end': end, 'valid_poses': 9, 'max_source_gap': 0.25,
        'activity_confidence': None, 'track_id': track,
        'tracking_method': 'single_person_bbox_gate', 'track_continuity': True,
        'identity_verified': False,
    }
    data.update(extra)
    return data


def insufficient(reason='insufficient_data: exactly one pose required'):
    return {'preview': True, 'method': 'normalized_hip_speed_reference',
            'result': 'insufficient_data', 'reason': reason,
            'speed_torso_lengths_per_second': None, 'source_time': None,
            'window_start': None, 'window_end': None, 'valid_poses': 0,
            'max_source_gap': None, 'activity_confidence': None, 'track_id': None}


def decision(action, track=TRACK, seconds=0.0, source=10.0):
    return {'preview': True, 'action': action, 'reason': 'x',
            'stationary_scene_seconds': seconds, 'source_time': source,
            'track_id': track, 'identity_verified': False, 'navigation_authorized': False}


# -- parsing -----------------------------------------------------------------
def test_parse_window_accepts_monitor_payload():
    parsed = parse_window(window('walking_reference_match', 10.0), 'external')
    assert parsed['activity'] == 'walking'
    assert parsed['valid_poses'] == 9


def test_parse_window_rejects_bad_payloads():
    with pytest.raises(InvalidMessage):
        parse_window(window('jumping', 1.0), 'external')
    with pytest.raises(InvalidMessage):
        parse_window(window('walking_reference_match', 1.0, track='person-1'), 'external')
    with pytest.raises(InvalidMessage):
        parse_window(window('walking_reference_match', 1.0, speed=float('nan')), 'external')
    with pytest.raises(InvalidMessage):
        parse_window(window('walking_reference_match', 1.0, camera_source='robot'), 'external')
    with pytest.raises(InvalidMessage):
        parse_window(dict(window('walking_reference_match', 1.0), preview=False), 'external')
    # insufficient_data windows carry no timing or track and are still valid
    assert parse_window(insufficient(), 'robot')['activity'] is None


def test_parse_decision_and_event():
    assert parse_decision(decision('running_alert_candidate'))['action'] == 'running_alert_candidate'
    with pytest.raises(InvalidMessage):
        parse_decision(decision('approach_person'))
    session = str(uuid.uuid4())
    assert parse_mission_event({'session_id': 'other', 'event': 'x'}, session) is None
    event = parse_mission_event({'session_id': session, 'event': 'patrol_leg_completed',
                                 'leg': 2, 'component': 'patrol'}, session)
    assert event['leg'] == 2
    with pytest.raises(InvalidMessage):
        parse_mission_event({'session_id': session, 'event': 'Bad Event'}, session)
    with pytest.raises(InvalidMessage):
        parse_mission_event({'session_id': session, 'event': 'x', 'leg': 5}, session)


def test_route_id_matches_runner_hash():
    import hashlib
    import json
    expected = hashlib.sha256(json.dumps(ROUTE, sort_keys=True).encode()).hexdigest()
    assert route_id_for(ROUTE) == expected


# -- recorder against PostgreSQL ------------------------------------------------
class Harness:
    def __init__(self, url, mode='walking'):
        import psycopg2
        self.connection = psycopg2.connect(url)
        self.recorder = ActivityRecorder(str(uuid.uuid4()), mode, route_config=ROUTE,
                                         log_file='/tmp/x.log')
        self.clock = T0
        self.run('session_start', None)

    def run(self, kind, payload):
        self.clock += dt.timedelta(seconds=2)
        with self.connection.cursor() as cursor:
            if kind == 'session_start':
                self.recorder.start_session(cursor, self.clock)
                commit = lambda: None  # noqa: E731
            elif kind == 'session_end':
                commit = self.recorder.end_session(cursor, self.clock, payload)
            elif kind == 'window':
                commit = self.recorder.apply_window(cursor, payload, self.clock)
            elif kind == 'decision':
                commit = self.recorder.apply_decision(cursor, payload, self.clock)
            else:
                commit = self.recorder.apply_mission_event(cursor, payload, self.clock)
        self.connection.commit()
        commit()

    def window(self, data, camera='external'):
        self.run('window', parse_window(data, camera))

    def query(self, sql, *params):
        with self.connection.cursor() as cursor:
            cursor.execute(sql, params)
            return cursor.fetchall()


def test_contiguous_windows_form_one_episode(db_url):
    h = Harness(db_url)
    for start in (10.0, 12.0, 14.0):
        h.window(window('walking_reference_match', start, speed=0.6 + start / 100))
    rows = h.query('SELECT activity_type, start_source_time, end_source_time, duration_sec, '
                   'window_count, mean_speed, is_open FROM activities')
    assert rows == [('walking', 10.0, 16.0, 6.0, 3, pytest.approx(0.72), True)]
    assert h.query('SELECT count(*) FROM activity_windows')[0][0] == 3
    assert h.query('SELECT count(*) FROM tracks')[0][0] == 1
    assert h.query('SELECT route_id FROM sessions')[0][0] == route_id_for(ROUTE)


def test_episode_splits_on_label_track_gap_and_lost_evidence(db_url):
    h = Harness(db_url)
    h.window(window('walking_reference_match', 10.0))
    h.window(window('running_reference_match', 12.0, speed=1.5))      # label change
    h.window(window('running_reference_match', 14.0, track=TRACK2))  # track change
    h.window(window('running_reference_match', 20.0, track=TRACK2))  # timing gap
    h.window(insufficient())                                         # evidence lost
    h.window(window('running_reference_match', 30.0, track=TRACK2))
    rows = h.query('SELECT activity_type, track_id, start_source_time, is_open '
                   'FROM activities ORDER BY activity_id')
    assert [(r[0], r[1][-1], r[2], r[3]) for r in rows] == [
        ('walking', '1', 10.0, False), ('running', '1', 12.0, False),
        ('running', '2', 14.0, False), ('running', '2', 20.0, False),
        ('running', '2', 30.0, True),
    ]


def test_uncertain_window_closes_episode(db_url):
    h = Harness(db_url)
    h.window(window('standing_reference_match', 10.0, speed=0.1))
    h.window(window('uncertain', 12.0, speed=0.4))
    h.window(window('standing_reference_match', 14.0, speed=0.1))
    assert h.query('SELECT count(*) FROM activities')[0][0] == 2


def test_cameras_keep_separate_episodes(db_url):
    h = Harness(db_url)
    robot_track = 'b' * 32 + ':1'
    h.window(window('walking_reference_match', 10.0))
    h.window(window('walking_reference_match', 10.0, track=robot_track,
                    camera_source='robot'), camera='robot')
    h.window(window('walking_reference_match', 12.0))
    rows = h.query('SELECT camera_source, window_count FROM activities ORDER BY camera_source')
    assert rows == [('external', 2), ('robot', 1)]


def test_alert_dedup_matches_app_rule(db_url):
    h = Harness(db_url)
    for item in (
        decision('walking_alert_candidate'),
        decision('walking_alert_candidate'),            # same key: no alert
        decision('hold_insufficient_evidence', track=None),
        decision('walking_alert_candidate'),            # key changed in between: alert
        decision('running_alert_candidate'),            # new action: alert
        decision('running_alert_candidate', track=TRACK2),  # new track: alert
    ):
        h.run('decision', parse_decision(item))
    rows = h.query('SELECT activity_type, right(track_id, 1) FROM alerts ORDER BY alert_id')
    assert rows == [('walking', '1'), ('walking', '1'), ('running', '1'), ('running', '2')]
    assert h.query('SELECT count(*) FROM decisions')[0][0] == 6


def test_robot_alerts_come_from_windows(db_url):
    h = Harness(db_url)
    track = 'c' * 32 + ':1'
    for start in (10.0, 12.0):
        h.window(window('running_reference_match', start, track=track, camera_source='robot',
                        speed=1.6), camera='robot')
    h.window(window('standing_reference_match', 14.0, track=track, camera_source='robot',
                    speed=0.1), camera='robot')
    assert h.query("SELECT camera_source, activity_type FROM alerts") == [('robot', 'running')]


def test_mission_events_and_session_end(db_url):
    h = Harness(db_url, mode='standing')
    session = h.recorder.session_id
    for leg in (1, 2):
        h.run('mission', parse_mission_event(
            {'session_id': session, 'event': 'patrol_leg_completed', 'leg': leg,
             'component': 'patrol', 'source_time': 30.0 * leg}, session))
    h.window(window('standing_reference_match', 10.0, speed=0.1))
    h.run('session_end', 'Session stopped')
    assert h.query('SELECT count(*) FROM mission_events')[0][0] == 2
    assert h.query('SELECT is_open FROM activities') == [(False,)]
    ended, reason = h.query('SELECT ended_at, end_reason FROM sessions')[0]
    assert ended is not None and reason == 'Session stopped'
    assert h.recorder.episodes == {}


def test_new_session_closes_stale_sessions(db_url):
    old = Harness(db_url)
    old.window(window('walking_reference_match', 10.0))
    Harness(db_url)
    rows = old.query('SELECT ended_at IS NOT NULL, end_reason FROM sessions '
                     'WHERE session_id = %s', old.recorder.session_id)
    assert rows == [(True, 'Logger stopped without closing the session')]
    assert old.query('SELECT is_open FROM activities') == [(False,)]


# -- writer: queueing and reconnection -------------------------------------------
def test_writer_queues_until_database_returns(db_url):
    import psycopg2
    recorder = ActivityRecorder(str(uuid.uuid4()), 'running')
    attempts = {'count': 0}
    logs = []

    def flaky_connect():
        attempts['count'] += 1
        if attempts['count'] < 3:
            raise psycopg2.OperationalError('server not ready')
        return psycopg2.connect(db_url)

    writer = DatabaseWriter(recorder, flaky_connect, log=logs.append)
    writer.start()
    for start in (10.0, 12.0, 14.0):
        writer.submit('window', parse_window(window('running_reference_match', start,
                                                    speed=1.5), 'external'))
    deadline = time.monotonic() + 15
    while writer.pending and time.monotonic() < deadline:
        time.sleep(0.1)
    assert writer.close('done')
    check = psycopg2.connect(db_url)
    with check.cursor() as cursor:
        cursor.execute('SELECT window_count, is_open FROM activities')
        assert cursor.fetchall() == [(3, False)]
        cursor.execute('SELECT end_reason FROM sessions')
        assert cursor.fetchall() == [('done',)]
    check.close()
    assert any('queued' in line for line in logs)
    assert attempts['count'] == 3


def test_writer_skips_rows_the_database_rejects(db_url):
    import psycopg2
    recorder = ActivityRecorder(str(uuid.uuid4()), 'walking')
    logs = []
    writer = DatabaseWriter(recorder, lambda: psycopg2.connect(db_url), log=logs.append)
    writer.start()
    bad = parse_window(window('walking_reference_match', 10.0), 'external')
    bad['valid_poses'] = -1  # violates a CHECK constraint
    writer.submit('window', bad)
    writer.submit('window', parse_window(window('walking_reference_match', 12.0), 'external'))
    assert writer.close('done')
    assert any('Skipped window' in line for line in logs)
    check = psycopg2.connect(db_url)
    with check.cursor() as cursor:
        cursor.execute('SELECT count(*) FROM activity_windows')
        assert cursor.fetchone()[0] == 1
    check.close()
