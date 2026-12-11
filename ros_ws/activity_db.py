"""Turn the surveillance ROS messages into PostgreSQL rows.

This module has no ROS imports, so it can be tested without a ROS install.
activity_db_logger.py feeds it messages; the database work happens on one
worker thread, in arrival order, one transaction per message.

If PostgreSQL is unreachable the events wait in a bounded queue and are
written once the connection comes back. Losing the database never stops the
demo: the logger only reports the problem.
"""
from __future__ import annotations

import collections
import datetime as dt
import hashlib
import json
import math
import re
import threading
import time
import uuid
from typing import Any, Callable, Optional

CAMERAS = ('external', 'robot')
WINDOW_RESULTS = {
    'standing_reference_match': 'standing',
    'walking_reference_match': 'walking',
    'running_reference_match': 'running',
    'uncertain': None,
    'insufficient_data': None,
}
DECISION_ACTIONS = {
    'walking_alert_candidate', 'running_alert_candidate',
    'collect_stationary_evidence', 'stationary_review_candidate',
    'hold_insufficient_evidence',
}
ALERT_ACTIONS = {
    'walking_alert_candidate': 'walking',
    'running_alert_candidate': 'running',
}
TRACK_PATTERN = re.compile(r'[0-9a-f]{32}:[1-9][0-9]*')
EVENT_PATTERN = re.compile(r'[a-z][a-z0-9_]{0,63}')
MODES = ('standing', 'walking', 'running')
# Consecutive windows share an endpoint (the monitor keeps rows[-1:]).
CONTIGUOUS_TOLERANCE = 0.05
DEFAULT_DB_URL = 'postgresql://surveillance:surveillance@127.0.0.1:5432/surveillance'


class InvalidMessage(ValueError):
    """A ROS message that does not match the published format."""


def utcnow() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def route_id_for(config: dict) -> str:
    """Same hash flutter_demo_runner.py computes for the patrol config."""
    return hashlib.sha256(json.dumps(config, sort_keys=True).encode()).hexdigest()


def _number(value: Any, name: str, required: bool = False) -> Optional[float]:
    if value is None and not required:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise InvalidMessage(f'{name} must be a finite number')
    return float(value)


def _track(value: Any) -> Optional[str]:
    if value is None:
        return None
    if not isinstance(value, str) or TRACK_PATTERN.fullmatch(value) is None:
        raise InvalidMessage('track_id has an unexpected format')
    return value


def _text(value: Any, limit: int = 2000) -> Optional[str]:
    if value is None:
        return None
    return str(value)[:limit]


def parse_window(data: Any, camera: str) -> dict:
    """Validate one pose-window message from either monitor."""
    if camera not in CAMERAS:
        raise InvalidMessage('Unknown camera')
    if not isinstance(data, dict) or data.get('preview') is not True:
        raise InvalidMessage('Expected a preview pose window')
    result = data.get('result')
    if result not in WINDOW_RESULTS:
        raise InvalidMessage('Unknown window result')
    declared = data.get('camera_source')
    if declared is not None and declared != camera:
        raise InvalidMessage('camera_source does not match the topic')
    window = {
        'camera_source': camera,
        'result': result,
        'activity': WINDOW_RESULTS[result],
        'reason': _text(data.get('reason')),
        'method': _text(data.get('method'), 100),
        'speed': _number(data.get('speed_torso_lengths_per_second'), 'speed'),
        'window_start': _number(data.get('window_start'), 'window_start'),
        'window_end': _number(data.get('window_end'), 'window_end'),
        'source_time': _number(data.get('source_time'), 'source_time'),
        'valid_poses': None,
        'max_source_gap': _number(data.get('max_source_gap'), 'max_source_gap'),
        'activity_confidence': _number(data.get('activity_confidence'), 'activity_confidence'),
        'track_id': _track(data.get('track_id')),
        'raw': data,
    }
    poses = data.get('valid_poses')
    if poses is not None:
        poses = _number(poses, 'valid_poses')
        if poses < 0 or poses != int(poses):
            raise InvalidMessage('valid_poses must be a whole number')
        window['valid_poses'] = int(poses)
    confidence = window['activity_confidence']
    if confidence is not None and not 0 <= confidence <= 1:
        raise InvalidMessage('activity_confidence must be between 0 and 1')
    if window['activity'] is not None:
        # A classified window must carry its full timing evidence.
        if window['window_start'] is None or window['window_end'] is None:
            raise InvalidMessage('Classified window without timing')
        if window['window_end'] < window['window_start']:
            raise InvalidMessage('Window ends before it starts')
        if window['track_id'] is None:
            raise InvalidMessage('Classified window without a track')
    return window


def parse_decision(data: Any) -> dict:
    if not isinstance(data, dict) or data.get('preview') is not True:
        raise InvalidMessage('Expected a preview decision')
    action = data.get('action')
    if action not in DECISION_ACTIONS:
        raise InvalidMessage('Unknown decision action')
    seconds = _number(data.get('stationary_scene_seconds'), 'stationary_scene_seconds')
    return {
        'action': action,
        'reason': _text(data.get('reason')),
        'stationary_scene_seconds': seconds,
        'source_time': _number(data.get('source_time'), 'source_time'),
        'track_id': _track(data.get('track_id')),
        'raw': data,
    }


def parse_mission_event(data: Any, session_id: str) -> Optional[dict]:
    """Return None for events that belong to another session."""
    if not isinstance(data, dict):
        raise InvalidMessage('Expected a JSON object')
    if data.get('session_id') != session_id:
        return None
    event = data.get('event')
    if not isinstance(event, str) or EVENT_PATTERN.fullmatch(event) is None:
        raise InvalidMessage('Invalid event name')
    leg = data.get('leg')
    if leg is not None:
        if isinstance(leg, bool) or not isinstance(leg, int) or not 1 <= leg <= 4:
            raise InvalidMessage('leg must be 1-4')
    extra = data.get('data')
    if extra is not None and not isinstance(extra, dict):
        raise InvalidMessage('data must be an object')
    return {
        'event': event,
        'component': _text(data.get('component'), 64),
        'leg': leg,
        'message': _text(data.get('message')),
        'source_time': _number(data.get('source_time'), 'source_time'),
        'data': extra,
    }


class ActivityRecorder:
    """Applies parsed events to the database and keeps episode/alert state.

    In-memory state is only changed after the transaction commits, so a
    failed write can be retried without double counting.
    """

    def __init__(self, session_id: str, mode: str, route_config: Optional[dict] = None,
                 route_id: Optional[str] = None, log_file: Optional[str] = None):
        if mode not in MODES:
            raise ValueError('Unknown mode')
        self.session_id = str(uuid.UUID(session_id))
        self.mode = mode
        self.route_config = route_config
        self.route_id = route_id or (route_id_for(route_config) if route_config else None)
        self.log_file = log_file
        # camera -> open episode dict (activity_id, activity, track_id, end, count, sum, max)
        self.episodes: dict[str, dict] = {}
        # camera -> last (activity/action, track) key, like _lastAlertKey in main.dart
        self.alert_keys: dict[str, Optional[tuple]] = {camera: None for camera in CAMERAS}

    # -- session ---------------------------------------------------------
    def start_session(self, cursor, now: dt.datetime) -> None:
        # Close sessions a crashed logger left open, using their last activity time.
        cursor.execute(
            """
            WITH stale AS (
                SELECT s.session_id,
                       GREATEST(s.started_at,
                                COALESCE((SELECT max(received_at) FROM activity_windows w
                                          WHERE w.session_id = s.session_id), s.started_at),
                                COALESCE((SELECT max(created_at) FROM mission_events e
                                          WHERE e.session_id = s.session_id), s.started_at)
                       ) AS last_seen
                FROM sessions s
                WHERE s.ended_at IS NULL AND s.session_id <> %s
            )
            UPDATE sessions s
            SET ended_at = stale.last_seen,
                end_reason = 'Logger stopped without closing the session'
            FROM stale WHERE s.session_id = stale.session_id
            """, (self.session_id,))
        cursor.execute(
            """
            UPDATE activities a SET is_open = false,
                   ended_at = COALESCE(a.ended_at, s.ended_at)
            FROM sessions s
            WHERE a.session_id = s.session_id AND a.is_open AND s.ended_at IS NOT NULL
            """)
        if self.route_id and self.route_config is not None:
            cursor.execute(
                """
                INSERT INTO routes (route_id, frame_id, waypoints)
                VALUES (%s, %s, %s) ON CONFLICT (route_id) DO NOTHING
                """,
                (self.route_id, self.route_config.get('frame_id', 'map'),
                 json.dumps(self.route_config.get('waypoints', []))))
        cursor.execute(
            """
            INSERT INTO sessions (session_id, mode, route_id, log_file, started_at)
            VALUES (%s, %s, %s, %s, %s)
            ON CONFLICT (session_id) DO NOTHING
            """,
            (self.session_id, self.mode, self.route_id, self.log_file, now))

    def end_session(self, cursor, now: dt.datetime, reason: str) -> Callable[[], None]:
        cursor.execute(
            """
            UPDATE activities SET is_open = false, ended_at = COALESCE(ended_at, %s)
            WHERE session_id = %s AND is_open
            """, (now, self.session_id))
        cursor.execute(
            """
            UPDATE sessions SET ended_at = GREATEST(started_at, %s), end_reason = %s
            WHERE session_id = %s
            """, (now, reason[:500], self.session_id))

        def commit():
            self.episodes.clear()
        return commit

    # -- helpers -----------------------------------------------------------
    def _touch_track(self, cursor, track_id, camera, now, source_time):
        if track_id is None:
            return
        cursor.execute(
            """
            INSERT INTO tracks (track_id, session_id, camera_source, first_seen_at,
                                last_seen_at, first_source_time, last_source_time)
            VALUES (%s, %s, %s, %s, %s, %s, %s)
            ON CONFLICT (track_id) DO UPDATE
            SET last_seen_at = GREATEST(tracks.last_seen_at, EXCLUDED.last_seen_at),
                last_source_time = COALESCE(EXCLUDED.last_source_time, tracks.last_source_time)
            """,
            (track_id, self.session_id, camera, now, now, source_time, source_time))

    def _close_episode(self, cursor, camera, now):
        episode = self.episodes.get(camera)
        if episode is None:
            return
        cursor.execute(
            'UPDATE activities SET is_open = false, ended_at = %s WHERE activity_id = %s',
            (now, episode['activity_id']))

    def _alert(self, cursor, camera, activity, track_id, now, source_time):
        cursor.execute(
            """
            INSERT INTO alerts (session_id, camera_source, created_at, track_id,
                                activity_type, source_time)
            VALUES (%s, %s, %s, %s, %s, %s)
            """, (self.session_id, camera, now, track_id, activity, source_time))

    # -- events ------------------------------------------------------------
    def apply_window(self, cursor, window: dict, now: dt.datetime) -> Callable[[], None]:
        camera = window['camera_source']
        track_id = window['track_id']
        self._touch_track(cursor, track_id, camera, now, window['source_time'])
        cursor.execute(
            """
            INSERT INTO activity_windows (
                session_id, camera_source, received_at, track_id, result, reason, method,
                speed_torso_lengths_per_second, window_start, window_end, source_time,
                valid_poses, max_source_gap, activity_confidence, raw)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            """,
            (self.session_id, camera, now, track_id, window['result'], window['reason'],
             window['method'], window['speed'], window['window_start'], window['window_end'],
             window['source_time'], window['valid_poses'], window['max_source_gap'],
             window['activity_confidence'], json.dumps(window['raw'], allow_nan=False)))

        activity = window['activity']
        current = self.episodes.get(camera)
        new_episode = current
        if activity is None:
            self._close_episode(cursor, camera, now)
            new_episode = None
        else:
            continues = (
                current is not None
                and current['activity'] == activity
                and current['track_id'] == track_id
                and abs(window['window_start'] - current['end']) <= CONTIGUOUS_TOLERANCE
            )
            speed = window['speed']
            if continues:
                count = current['count'] + 1
                speed_n = current['speed_n'] + (speed is not None)
                total = current['speed_sum'] + (speed if speed is not None else 0.0)
                peak = current['speed_max']
                if speed is not None:
                    peak = speed if peak is None else max(peak, speed)
                cursor.execute(
                    """
                    UPDATE activities
                    SET end_source_time = %s, window_count = %s,
                        mean_speed = %s, max_speed = %s
                    WHERE activity_id = %s
                    """,
                    (window['window_end'], count, total / speed_n if speed_n else None,
                     peak, current['activity_id']))
                new_episode = dict(current, end=window['window_end'], count=count,
                                   speed_n=speed_n, speed_sum=total, speed_max=peak)
            else:
                self._close_episode(cursor, camera, now)
                cursor.execute(
                    """
                    INSERT INTO activities (
                        session_id, camera_source, track_id, activity_type, started_at,
                        start_source_time, end_source_time, window_count, mean_speed, max_speed)
                    VALUES (%s, %s, %s, %s, %s, %s, %s, 1, %s, %s)
                    RETURNING activity_id
                    """,
                    (self.session_id, camera, track_id, activity, now,
                     window['window_start'], window['window_end'], speed, speed))
                activity_id = cursor.fetchone()[0]
                new_episode = {
                    'activity_id': activity_id, 'activity': activity, 'track_id': track_id,
                    'end': window['window_end'], 'count': 1,
                    'speed_n': int(speed is not None),
                    'speed_sum': speed if speed is not None else 0.0,
                    'speed_max': speed,
                }

        # The robot camera has no decision node, so its alerts come from windows.
        new_key = self.alert_keys[camera]
        if camera == 'robot':
            new_key = (window['result'], track_id)
            if activity in ('walking', 'running') and new_key != self.alert_keys[camera]:
                self._alert(cursor, camera, activity, track_id, now, window['source_time'])

        def commit():
            if new_episode is None:
                self.episodes.pop(camera, None)
            else:
                self.episodes[camera] = new_episode
            self.alert_keys[camera] = new_key
        return commit

    def apply_decision(self, cursor, decision: dict, now: dt.datetime) -> Callable[[], None]:
        track_id = decision['track_id']
        self._touch_track(cursor, track_id, 'external', now, decision['source_time'])
        cursor.execute(
            """
            INSERT INTO decisions (session_id, received_at, track_id, action, reason,
                                   stationary_scene_seconds, source_time, raw)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
            """,
            (self.session_id, now, track_id, decision['action'], decision['reason'],
             decision['stationary_scene_seconds'], decision['source_time'],
             json.dumps(decision['raw'], allow_nan=False)))
        key = (decision['action'], track_id)
        activity = ALERT_ACTIONS.get(decision['action'])
        if activity is not None and key != self.alert_keys['external']:
            self._alert(cursor, 'external', activity, track_id, now, decision['source_time'])

        def commit():
            self.alert_keys['external'] = key
        return commit

    def apply_mission_event(self, cursor, event: dict, now: dt.datetime) -> Callable[[], None]:
        cursor.execute(
            """
            INSERT INTO mission_events (session_id, created_at, source_time, event,
                                        component, leg, message, data)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
            """,
            (self.session_id, now, event['source_time'], event['event'], event['component'],
             event['leg'], event['message'],
             json.dumps(event['data'], allow_nan=False) if event['data'] is not None else None))
        return lambda: None


class DatabaseWriter:
    """Background writer: one ordered queue, reconnects with backoff."""

    def __init__(self, recorder: ActivityRecorder, connect: Callable[[], Any],
                 log: Callable[[str], None] = print, max_queue: int = 20000):
        self.recorder = recorder
        self.connect = connect
        self.log = log
        self.queue: collections.deque = collections.deque()
        self.max_queue = max_queue
        self.dropped = 0
        self.written = 0
        self.condition = threading.Condition()
        self.closing = False
        self.thread = threading.Thread(target=self._run, name='activity-db-writer', daemon=True)
        self.connection = None
        self.connected = False
        self._last_error = None
        self._session_started = False

    def start(self):
        self.submit('session_start', None)
        self.thread.start()

    def submit(self, kind: str, payload: Any, when: Optional[dt.datetime] = None):
        with self.condition:
            if self.closing and kind != 'session_end':
                return
            if len(self.queue) >= self.max_queue:
                # Keep session bookkeeping; drop the oldest window instead.
                for index, item in enumerate(self.queue):
                    if item[0] == 'window':
                        del self.queue[index]
                        self.dropped += 1
                        break
                else:
                    self.dropped += 1
                    return
            self.queue.append((kind, payload, when or utcnow()))
            self.condition.notify()

    @property
    def pending(self) -> int:
        with self.condition:
            return len(self.queue)

    def close(self, reason: str, timeout: float = 8.0) -> bool:
        """Write the session end and wait for the queue to drain."""
        self.submit('session_end', reason)
        with self.condition:
            self.closing = True
            self.condition.notify()
        self.thread.join(timeout)
        drained = not self.thread.is_alive()
        if self.connection is not None:
            try:
                self.connection.close()
            except Exception:
                pass
        return drained

    def _report(self, message):
        if message != self._last_error:
            self.log(message)
            self._last_error = message

    def _apply(self, cursor, kind, payload, when):
        recorder = self.recorder
        if kind == 'session_start':
            recorder.start_session(cursor, when)
            return lambda: None
        if kind == 'session_end':
            return recorder.end_session(cursor, when, payload or 'Stopped')
        if kind == 'window':
            return recorder.apply_window(cursor, payload, when)
        if kind == 'decision':
            return recorder.apply_decision(cursor, payload, when)
        if kind == 'mission':
            return recorder.apply_mission_event(cursor, payload, when)
        raise ValueError('Unknown event kind: ' + kind)

    def _run(self):
        delay = 1.0
        while True:
            with self.condition:
                while not self.queue and not self.closing:
                    self.condition.wait(1.0)
                if not self.queue and self.closing:
                    return
                item = self.queue[0]
                kind, payload, when = item
            if self.connection is None:
                try:
                    self.connection = self.connect()
                    self.connected = True
                    self._last_error = None
                    self.log('Database connected.')
                    delay = 1.0
                except Exception as error:
                    self.connected = False
                    self._report('Database unavailable; events are queued: ' + str(error).strip())
                    if self.closing:
                        # Do not hold up shutdown waiting for a database that is down.
                        with self.condition:
                            pending = len(self.queue)
                        self.log(f'Shutdown: {pending} queued event(s) were not written.')
                        return
                    time.sleep(delay)
                    delay = min(delay * 2, 15.0)
                    continue
            try:
                with self.connection.cursor() as cursor:
                    commit_state = self._apply(cursor, kind, payload, when)
                self.connection.commit()
            except Exception as error:
                try:
                    self.connection.rollback()
                except Exception:
                    pass
                if _is_connection_error(error):
                    self._report('Database connection lost; retrying: ' + str(error).strip())
                    try:
                        self.connection.close()
                    except Exception:
                        pass
                    self.connection = None
                    self.connected = False
                    continue
                # A row the database rejects is skipped so it cannot block the queue.
                self._report(f'Skipped {kind} event: {str(error).strip()}')
                commit_state = None
            if commit_state is not None:
                commit_state()
                self.written += 1
            with self.condition:
                # The item may already have been dropped by a full queue.
                if self.queue and self.queue[0] is item:
                    self.queue.popleft()


def _is_connection_error(error: Exception) -> bool:
    try:
        import psycopg2
        if isinstance(error, (psycopg2.OperationalError, psycopg2.InterfaceError)):
            return True
    except ImportError:
        pass
    return isinstance(error, (ConnectionError, OSError))
