"""Surveillance analytics API (FastAPI + PostgreSQL).

Run from the repository root:

    uvicorn backend.main:app --host 127.0.0.1 --port 8000

Database URL: SURVEILLANCE_DB_URL
(default postgresql://surveillance:surveillance@127.0.0.1:5432/surveillance).

Dates are calendar days in the caller's time zone, given as
utc_offset_minutes (the Flutter app sends DateTime.now().timeZoneOffset).
"Tracks" are temporary camera tracks, not verified people.
"""
from __future__ import annotations

import contextlib
import datetime as dt
import os
import threading
import uuid
from typing import Literal, Optional

from fastapi import Depends, FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

DEFAULT_DB_URL = 'postgresql://surveillance:surveillance@127.0.0.1:5432/surveillance'
ActivityType = Literal['standing', 'walking', 'running']
CameraSource = Literal['external', 'robot']

@contextlib.asynccontextmanager
async def lifespan(_app):
    yield
    database.close()


app = FastAPI(
    lifespan=lifespan,
    title='Surveillance Analytics API',
    version='1.0.0',
    description='Activity history recorded by ros_ws/activity_db_logger.py.',
)
app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r'^https?://(localhost|127\.0\.0\.1)(:\d+)?$',
    allow_methods=['GET', 'POST'],
    allow_headers=['*'],
)


# -- database ---------------------------------------------------------------
class Database:
    def __init__(self, url: str):
        self.url = url
        self._pool = None
        self._lock = threading.Lock()

    def pool(self):
        with self._lock:
            if self._pool is None:
                from psycopg2.pool import ThreadedConnectionPool
                self._pool = ThreadedConnectionPool(1, 8, self.url, connect_timeout=3,
                                                    application_name='surveillance_api')
            return self._pool

    @contextlib.contextmanager
    def cursor(self):
        import psycopg2
        import psycopg2.errors
        import psycopg2.extras
        try:
            pool = self.pool()
            connection = pool.getconn()
        except psycopg2.OperationalError as error:
            raise HTTPException(503, f'Database unavailable: {str(error).strip()}') from error
        broken = False
        try:
            with connection.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cursor:
                yield cursor
            connection.commit()
        except psycopg2.OperationalError as error:
            broken = True
            raise HTTPException(503, f'Database unavailable: {str(error).strip()}') from error
        except psycopg2.errors.UndefinedTable as error:
            connection.rollback()
            raise HTTPException(503, 'Database schema missing. Run setup_local_db.py.') from error
        except Exception:
            connection.rollback()
            raise
        finally:
            pool.putconn(connection, close=broken or connection.closed != 0)

    def close(self):
        with self._lock:
            if self._pool is not None:
                self._pool.closeall()
                self._pool = None


database = Database(os.environ.get('SURVEILLANCE_DB_URL', DEFAULT_DB_URL))


def get_db() -> Database:
    return database




# -- models -----------------------------------------------------------------
class Health(BaseModel):
    status: str
    database: bool
    schema_version: Optional[int] = None
    detail: Optional[str] = None


class ActivityRecord(BaseModel):
    activity_id: int
    session_id: uuid.UUID
    session_mode: str
    camera_source: str
    track_id: Optional[str]
    activity_type: str
    started_at: dt.datetime
    ended_at: Optional[dt.datetime]
    start_source_time: float
    end_source_time: float
    duration_sec: float
    window_count: int
    mean_speed: Optional[float]
    max_speed: Optional[float]
    is_open: bool


class ActivityPage(BaseModel):
    total: int
    limit: int
    offset: int
    items: list[ActivityRecord]


class ActivityStat(BaseModel):
    activity_type: str
    count: int
    total_duration_sec: float
    mean_duration_sec: float


class CameraActivityStat(ActivityStat):
    camera_source: str


class TrackCount(BaseModel):
    date: dt.date
    count: int
    unit: str = 'tracks'
    note: str = ('Temporary camera tracks. A person who leaves and returns, or a track '
                 'break, counts again. Identities are not verified.')


class MaxActivityDay(BaseModel):
    date: dt.date
    count: int
    total_duration_sec: float


class DailyActivity(BaseModel):
    date: dt.date
    standing: int
    walking: int
    running: int


class Alert(BaseModel):
    alert_id: int
    session_id: uuid.UUID
    camera_source: str
    created_at: dt.datetime
    track_id: Optional[str]
    activity_type: str
    source_time: Optional[float]
    acknowledged: bool


class SessionSummary(BaseModel):
    session_id: uuid.UUID
    mode: str
    route_id: Optional[str]
    started_at: dt.datetime
    ended_at: Optional[dt.datetime]
    end_reason: Optional[str]
    activities: int
    alerts: int
    tracks: int
    legs_completed: int
    standing_triggers: int


class MissionEvent(BaseModel):
    event_id: int
    session_id: uuid.UUID
    created_at: dt.datetime
    source_time: Optional[float]
    event: str
    component: Optional[str]
    leg: Optional[int]
    message: Optional[str]


class SessionDetail(SessionSummary):
    events: list[MissionEvent]
    activity_stats: list[ActivityStat]


class Summary(BaseModel):
    date: dt.date
    tracks: int
    alerts: int
    sessions: int
    activities: list[ActivityStat]
    standing_triggers: int
    observations_reached: int
    patrol_legs_completed: int
    process_errors: int


# -- helpers ----------------------------------------------------------------
OFFSET = Query(0, ge=-14 * 60, le=14 * 60,
               description='Caller time-zone offset from UTC in minutes')


def local_date(column: str) -> str:
    """SQL for the caller-local calendar date of a timestamptz column."""
    return f"(({column}) AT TIME ZONE 'UTC' + make_interval(mins => %(offset)s))::date"


def today(offset: int) -> dt.date:
    return (dt.datetime.now(dt.timezone.utc) + dt.timedelta(minutes=offset)).date()


def stats_from(rows) -> list[ActivityStat]:
    by_type = {row['activity_type']: row for row in rows}
    result = []
    for name in ('standing', 'walking', 'running'):
        row = by_type.get(name)
        count = int(row['count']) if row else 0
        total = float(row['total']) if row and row['total'] is not None else 0.0
        result.append(ActivityStat(activity_type=name, count=count, total_duration_sec=total,
                                   mean_duration_sec=total / count if count else 0.0))
    return result


ACTIVITY_COLUMNS = """activity_id, session_id, session_mode, camera_source, track_id,
    activity_type, started_at, ended_at, start_source_time, end_source_time,
    duration_sec, window_count, mean_speed, max_speed, is_open"""


# -- endpoints --------------------------------------------------------------
@app.get('/api/health', response_model=Health)
def health(db: Database = Depends(get_db)):
    try:
        with db.cursor() as cursor:
            cursor.execute('SELECT max(version) AS version FROM schema_version')
            row = cursor.fetchone()
        return Health(status='ok', database=True, schema_version=row['version'])
    except HTTPException as error:
        return Health(status='degraded', database=False, detail=str(error.detail))


@app.get('/api/summary', response_model=Summary)
def summary(date: Optional[dt.date] = None, utc_offset_minutes: int = OFFSET,
            db: Database = Depends(get_db)):
    day = date or today(utc_offset_minutes)
    params = {'day': day, 'offset': utc_offset_minutes}
    with db.cursor() as cursor:
        cursor.execute(f"""
            SELECT activity_type, count(*) AS count, sum(duration_sec) AS total
            FROM activities WHERE {local_date('started_at')} = %(day)s
            GROUP BY activity_type""", params)
        stats = stats_from(cursor.fetchall())
        cursor.execute(f"""
            SELECT
              (SELECT count(*) FROM tracks WHERE {local_date('first_seen_at')} = %(day)s) AS tracks,
              (SELECT count(*) FROM alerts WHERE {local_date('created_at')} = %(day)s) AS alerts,
              (SELECT count(*) FROM sessions WHERE {local_date('started_at')} = %(day)s) AS sessions
            """, params)
        counts = cursor.fetchone()
        cursor.execute(f"""
            SELECT event, count(*) AS count FROM mission_events
            WHERE {local_date('created_at')} = %(day)s
              AND event IN ('standing_trigger', 'observation_reached',
                            'patrol_leg_completed', 'process_error')
            GROUP BY event""", params)
        events = {row['event']: int(row['count']) for row in cursor.fetchall()}
    return Summary(date=day, tracks=counts['tracks'], alerts=counts['alerts'],
                   sessions=counts['sessions'], activities=stats,
                   standing_triggers=events.get('standing_trigger', 0),
                   observations_reached=events.get('observation_reached', 0),
                   patrol_legs_completed=events.get('patrol_leg_completed', 0),
                   process_errors=events.get('process_error', 0))


@app.get('/api/people/by-date', response_model=TrackCount)
def people_by_date(date: Optional[dt.date] = None, utc_offset_minutes: int = OFFSET,
                   camera_source: Optional[CameraSource] = None,
                   db: Database = Depends(get_db)):
    """Distinct tracks first seen on a date (the documentation calls them people)."""
    day = date or today(utc_offset_minutes)
    params = {'day': day, 'offset': utc_offset_minutes, 'camera': camera_source}
    with db.cursor() as cursor:
        cursor.execute(f"""
            SELECT count(*) AS count FROM tracks
            WHERE {local_date('first_seen_at')} = %(day)s
              AND (%(camera)s::text IS NULL OR camera_source = %(camera)s)""", params)
        return TrackCount(date=day, count=cursor.fetchone()['count'])


@app.get('/api/activities/by-date', response_model=list[ActivityStat])
def activities_by_date(date: Optional[dt.date] = None, utc_offset_minutes: int = OFFSET,
                       db: Database = Depends(get_db)):
    params = {'day': date or today(utc_offset_minutes), 'offset': utc_offset_minutes}
    with db.cursor() as cursor:
        cursor.execute(f"""
            SELECT activity_type, count(*) AS count, sum(duration_sec) AS total
            FROM activities WHERE {local_date('started_at')} = %(day)s
            GROUP BY activity_type""", params)
        return stats_from(cursor.fetchall())


@app.get('/api/activities/by-session', response_model=list[ActivityStat])
def activities_by_session(session_id: uuid.UUID, db: Database = Depends(get_db)):
    """Replaces the documentation's by-video endpoint: the system has no videos."""
    with db.cursor() as cursor:
        cursor.execute("""
            SELECT activity_type, count(*) AS count, sum(duration_sec) AS total
            FROM activities WHERE session_id = %s GROUP BY activity_type""", (str(session_id),))
        return stats_from(cursor.fetchall())


@app.get('/api/activities/by-camera', response_model=list[CameraActivityStat])
def activities_by_camera(date: Optional[dt.date] = None, utc_offset_minutes: int = OFFSET,
                         db: Database = Depends(get_db)):
    params = {'day': date or today(utc_offset_minutes), 'offset': utc_offset_minutes}
    with db.cursor() as cursor:
        cursor.execute(f"""
            SELECT camera_source, activity_type, count(*) AS count, sum(duration_sec) AS total
            FROM activities WHERE {local_date('started_at')} = %(day)s
            GROUP BY camera_source, activity_type ORDER BY camera_source, activity_type""", params)
        rows = cursor.fetchall()
    return [CameraActivityStat(camera_source=row['camera_source'],
                               activity_type=row['activity_type'], count=row['count'],
                               total_duration_sec=float(row['total'] or 0),
                               mean_duration_sec=float(row['total'] or 0) / row['count'])
            for row in rows]


@app.get('/api/activities/recent', response_model=list[ActivityRecord])
def recent_activities(limit: int = Query(20, ge=1, le=200), db: Database = Depends(get_db)):
    with db.cursor() as cursor:
        cursor.execute(f"""SELECT {ACTIVITY_COLUMNS} FROM activity_records
                           ORDER BY started_at DESC, activity_id DESC LIMIT %s""", (limit,))
        return cursor.fetchall()


@app.get('/api/activities/all', response_model=ActivityPage)
def all_activities(
    limit: int = Query(50, ge=1, le=500),
    offset: int = Query(0, ge=0),
    activity_type: Optional[ActivityType] = None,
    camera_source: Optional[CameraSource] = None,
    session_id: Optional[uuid.UUID] = None,
    date: Optional[dt.date] = None,
    utc_offset_minutes: int = OFFSET,
    track: Optional[str] = Query(None, max_length=80, description='Track ID substring'),
    min_duration: Optional[float] = Query(None, ge=0),
    sort: Literal['newest', 'oldest', 'longest'] = 'newest',
    db: Database = Depends(get_db),
):
    """Paginated, filterable activity history for the Activity Records screen."""
    conditions = []
    params: dict = {'offset': utc_offset_minutes}
    if activity_type:
        conditions.append('activity_type = %(activity_type)s')
        params['activity_type'] = activity_type
    if camera_source:
        conditions.append('camera_source = %(camera_source)s')
        params['camera_source'] = camera_source
    if session_id:
        conditions.append('session_id = %(session_id)s')
        params['session_id'] = str(session_id)
    if date:
        conditions.append(f"{local_date('started_at')} = %(day)s")
        params['day'] = date
    if track:
        conditions.append("track_id ILIKE %(track)s ESCAPE '\\'")
        escaped = track.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_')
        params['track'] = f'%{escaped}%'
    if min_duration is not None:
        conditions.append('duration_sec >= %(min_duration)s')
        params['min_duration'] = min_duration
    where = ('WHERE ' + ' AND '.join(conditions)) if conditions else ''
    order = {
        'newest': 'started_at DESC, activity_id DESC',
        'oldest': 'started_at ASC, activity_id ASC',
        'longest': 'duration_sec DESC, activity_id DESC',
    }[sort]
    params['limit'] = limit
    params['row_offset'] = offset
    with db.cursor() as cursor:
        cursor.execute(f'SELECT count(*) AS total FROM activity_records {where}', params)
        total = cursor.fetchone()['total']
        cursor.execute(f"""SELECT {ACTIVITY_COLUMNS} FROM activity_records {where}
                           ORDER BY {order} LIMIT %(limit)s OFFSET %(row_offset)s""", params)
        items = cursor.fetchall()
    return ActivityPage(total=total, limit=limit, offset=offset, items=items)


@app.get('/api/activities/max-day', response_model=Optional[MaxActivityDay])
def max_activity_day(activity_type: Optional[ActivityType] = None,
                     utc_offset_minutes: int = OFFSET, db: Database = Depends(get_db)):
    """The day with the most activity episodes (optionally of one type)."""
    params = {'offset': utc_offset_minutes, 'activity_type': activity_type}
    with db.cursor() as cursor:
        cursor.execute(f"""
            SELECT {local_date('started_at')} AS date, count(*) AS count,
                   sum(duration_sec) AS total
            FROM activities
            WHERE %(activity_type)s::text IS NULL OR activity_type = %(activity_type)s
            GROUP BY 1 ORDER BY count DESC, total DESC, date DESC LIMIT 1""", params)
        row = cursor.fetchone()
    if row is None:
        return None
    return MaxActivityDay(date=row['date'], count=row['count'],
                          total_duration_sec=float(row['total'] or 0))


@app.get('/api/activities/daily', response_model=list[DailyActivity])
def daily_activities(days: int = Query(14, ge=1, le=366), utc_offset_minutes: int = OFFSET,
                     db: Database = Depends(get_db)):
    """Episode counts per day for the dashboard chart, oldest first, gaps filled."""
    end = today(utc_offset_minutes)
    start = end - dt.timedelta(days=days - 1)
    params = {'start': start, 'end': end, 'offset': utc_offset_minutes}
    with db.cursor() as cursor:
        cursor.execute(f"""
            SELECT {local_date('started_at')} AS date, activity_type, count(*) AS count
            FROM activities
            WHERE {local_date('started_at')} BETWEEN %(start)s AND %(end)s
            GROUP BY 1, 2""", params)
        rows = cursor.fetchall()
    table = {start + dt.timedelta(days=i): {'standing': 0, 'walking': 0, 'running': 0}
             for i in range(days)}
    for row in rows:
        table[row['date']][row['activity_type']] = row['count']
    return [DailyActivity(date=day, **counts) for day, counts in table.items()]


@app.get('/api/alerts', response_model=list[Alert])
def alerts(limit: int = Query(50, ge=1, le=500), session_id: Optional[uuid.UUID] = None,
           camera_source: Optional[CameraSource] = None, db: Database = Depends(get_db)):
    with db.cursor() as cursor:
        cursor.execute("""
            SELECT alert_id, session_id, camera_source, created_at, track_id, activity_type,
                   source_time, acknowledged
            FROM alerts
            WHERE (%(session)s::uuid IS NULL OR session_id = %(session)s::uuid)
              AND (%(camera)s::text IS NULL OR camera_source = %(camera)s)
            ORDER BY created_at DESC, alert_id DESC LIMIT %(limit)s""",
                       {'session': str(session_id) if session_id else None,
                        'camera': camera_source, 'limit': limit})
        return cursor.fetchall()


@app.post('/api/alerts/{alert_id}/acknowledge', response_model=Alert)
def acknowledge_alert(alert_id: int, db: Database = Depends(get_db)):
    with db.cursor() as cursor:
        cursor.execute("""
            UPDATE alerts SET acknowledged = true WHERE alert_id = %s
            RETURNING alert_id, session_id, camera_source, created_at, track_id,
                      activity_type, source_time, acknowledged""", (alert_id,))
        row = cursor.fetchone()
    if row is None:
        raise HTTPException(404, 'Alert not found')
    return row


SESSION_SUMMARY_SQL = """
    SELECT s.session_id, s.mode, s.route_id, s.started_at, s.ended_at, s.end_reason,
      (SELECT count(*) FROM activities a WHERE a.session_id = s.session_id) AS activities,
      (SELECT count(*) FROM alerts l WHERE l.session_id = s.session_id) AS alerts,
      (SELECT count(*) FROM tracks t WHERE t.session_id = s.session_id) AS tracks,
      (SELECT count(DISTINCT leg) FROM mission_events e WHERE e.session_id = s.session_id
         AND e.event = 'patrol_leg_completed') AS legs_completed,
      (SELECT count(*) FROM mission_events e WHERE e.session_id = s.session_id
         AND e.event = 'standing_trigger') AS standing_triggers
    FROM sessions s
"""


@app.get('/api/sessions', response_model=list[SessionSummary])
def sessions(limit: int = Query(20, ge=1, le=200), db: Database = Depends(get_db)):
    with db.cursor() as cursor:
        cursor.execute(SESSION_SUMMARY_SQL + ' ORDER BY s.started_at DESC LIMIT %s', (limit,))
        return cursor.fetchall()


@app.get('/api/sessions/{session_id}', response_model=SessionDetail)
def session_detail(session_id: uuid.UUID, db: Database = Depends(get_db)):
    with db.cursor() as cursor:
        cursor.execute(SESSION_SUMMARY_SQL + ' WHERE s.session_id = %s', (str(session_id),))
        row = cursor.fetchone()
        if row is None:
            raise HTTPException(404, 'Session not found')
        cursor.execute("""
            SELECT event_id, session_id, created_at, source_time, event, component, leg, message
            FROM mission_events WHERE session_id = %s
            ORDER BY created_at, event_id LIMIT 1000""", (str(session_id),))
        events = cursor.fetchall()
        cursor.execute("""
            SELECT activity_type, count(*) AS count, sum(duration_sec) AS total
            FROM activities WHERE session_id = %s GROUP BY activity_type""", (str(session_id),))
        stats = stats_from(cursor.fetchall())
    return SessionDetail(**row, events=events, activity_stats=stats)


@app.get('/api/mission-events', response_model=list[MissionEvent])
def mission_events(session_id: Optional[uuid.UUID] = None,
                   event: Optional[str] = Query(None, pattern=r'^[a-z][a-z0-9_]{0,63}$'),
                   limit: int = Query(100, ge=1, le=1000), db: Database = Depends(get_db)):
    with db.cursor() as cursor:
        cursor.execute("""
            SELECT event_id, session_id, created_at, source_time, event, component, leg, message
            FROM mission_events
            WHERE (%(session)s::uuid IS NULL OR session_id = %(session)s::uuid)
              AND (%(event)s::text IS NULL OR event = %(event)s)
            ORDER BY created_at DESC, event_id DESC LIMIT %(limit)s""",
                       {'session': str(session_id) if session_id else None,
                        'event': event, 'limit': limit})
        return cursor.fetchall()
