#!/usr/bin/env python3
"""Create the surveillance PostgreSQL database and apply database/schema.sql.

Typical use inside WSL (PostgreSQL installed with apt):

    sudo -u postgres python3 setup_local_db.py --create
    python3 setup_local_db.py                 # re-apply the schema later

--create makes the login role and database named in the URL, using the
admin connection (default: the local postgres superuser over the Unix socket).
--seed-demo adds a few clearly-labelled demo sessions so the dashboard has
something to show before the first real run. Real runs are logged by
ros_ws/activity_db_logger.py.
"""
import argparse
import datetime as dt
import os
import random
import sys
import uuid
from pathlib import Path
from urllib.parse import unquote, urlparse

ROOT = Path(__file__).resolve().parent
SCHEMA = ROOT / 'database' / 'schema.sql'
DEFAULT_DB_URL = 'postgresql://surveillance:surveillance@127.0.0.1:5432/surveillance'
DEMO_REASON = 'Demo seed data (setup_local_db.py --seed-demo)'
TABLES = ('alerts', 'mission_events', 'activities', 'decisions', 'activity_windows',
          'tracks', 'sessions', 'routes', 'schema_version')


def parse_target(url):
    parts = urlparse(url)
    if parts.scheme not in ('postgresql', 'postgres'):
        raise SystemExit('The database URL must start with postgresql://')
    user = unquote(parts.username or '')
    password = unquote(parts.password or '')
    database = (parts.path or '/').lstrip('/')
    if not user or not database:
        raise SystemExit('The database URL needs a user name and a database name.')
    return user, password, database


def create_role_and_database(psycopg2, admin_url, url):
    from psycopg2 import sql
    user, password, database = parse_target(url)
    connection = psycopg2.connect(admin_url)
    connection.autocommit = True
    try:
        with connection.cursor() as cursor:
            cursor.execute('SELECT 1 FROM pg_roles WHERE rolname = %s', (user,))
            if cursor.fetchone() is None:
                cursor.execute(sql.SQL('CREATE ROLE {} LOGIN PASSWORD %s').format(
                    sql.Identifier(user)), (password,))
                print(f'Created role {user}.')
            else:
                cursor.execute(sql.SQL('ALTER ROLE {} LOGIN PASSWORD %s').format(
                    sql.Identifier(user)), (password,))
                print(f'Role {user} exists; password updated.')
            cursor.execute('SELECT 1 FROM pg_database WHERE datname = %s', (database,))
            if cursor.fetchone() is None:
                cursor.execute(sql.SQL('CREATE DATABASE {} OWNER {}').format(
                    sql.Identifier(database), sql.Identifier(user)))
                print(f'Created database {database}.')
            else:
                print(f'Database {database} exists.')
    finally:
        connection.close()


def apply_schema(connection, reset):
    with connection.cursor() as cursor:
        if reset:
            cursor.execute('DROP VIEW IF EXISTS activity_records')
            for table in TABLES:
                cursor.execute(f'DROP TABLE IF EXISTS {table} CASCADE')
            print('Dropped existing surveillance tables.')
        cursor.execute(SCHEMA.read_text())
    connection.commit()
    print('Schema applied.')


def seed_demo(connection, sessions=6, seed=7):
    """Insert labelled demo sessions spread over the last week."""
    rng = random.Random(seed)
    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    with connection.cursor() as cursor:
        for index in range(sessions):
            mode = ('standing', 'walking', 'running')[index % 3]
            session_id = str(uuid.uuid4())
            started = now - dt.timedelta(days=6 - index, hours=rng.randint(0, 6))
            sim = 0.0
            cursor.execute(
                'INSERT INTO sessions (session_id, mode, started_at) VALUES (%s, %s, %s)',
                (session_id, mode, started))
            track = f'{uuid.uuid4().hex}:1'
            cursor.execute(
                """INSERT INTO tracks (track_id, session_id, camera_source, first_seen_at,
                                       last_seen_at, first_source_time, last_source_time)
                   VALUES (%s, %s, 'external', %s, %s, 0, 0)""",
                (track, session_id, started, started))
            activity = mode
            speed_range = {'standing': (0.02, 0.2), 'walking': (0.6, 1.0),
                           'running': (1.3, 1.8)}[mode]
            for leg in range(1, 5):
                event_time = started + dt.timedelta(seconds=40 * leg)
                cursor.execute(
                    """INSERT INTO mission_events (session_id, created_at, source_time, event,
                                                   component, leg, message)
                       VALUES (%s, %s, %s, 'patrol_leg_completed', 'patrol', %s, %s)""",
                    (session_id, event_time, 40.0 * leg, leg, f'Patrol leg {leg}/4 completed.'))
            for episode in range(rng.randint(2, 4)):
                windows = rng.randint(3, 16)
                start = sim + rng.uniform(4, 20)
                end = start + 2.0 * windows
                speeds = [rng.uniform(*speed_range) for _ in range(windows)]
                start_wall = started + dt.timedelta(seconds=start)
                cursor.execute(
                    """INSERT INTO activities (session_id, camera_source, track_id, activity_type,
                           started_at, ended_at, start_source_time, end_source_time,
                           window_count, mean_speed, max_speed, is_open)
                       VALUES (%s, 'external', %s, %s, %s, %s, %s, %s, %s, %s, %s, false)""",
                    (session_id, track, activity, start_wall,
                     started + dt.timedelta(seconds=end), start, end, windows,
                     sum(speeds) / windows, max(speeds)))
                if activity in ('walking', 'running'):
                    cursor.execute(
                        """INSERT INTO alerts (session_id, camera_source, created_at, track_id,
                                               activity_type, source_time)
                           VALUES (%s, 'external', %s, %s, %s, %s)""",
                        (session_id, start_wall, track, activity, start))
                sim = end
            if mode == 'standing':
                cursor.execute(
                    """INSERT INTO mission_events (session_id, created_at, source_time, event,
                                                   component, message)
                       VALUES (%s, %s, %s, 'standing_trigger', 'observation', %s)""",
                    (session_id, started + dt.timedelta(seconds=sim), sim,
                     'Fresh camera decision accepted for fixed-person test.'))
            cursor.execute(
                'UPDATE sessions SET ended_at = %s, end_reason = %s WHERE session_id = %s',
                (started + dt.timedelta(seconds=sim + 30), DEMO_REASON, session_id))
    connection.commit()
    print(f'Inserted {sessions} demo sessions (end_reason marks them as demo data).')


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--db-url', default=os.environ.get('SURVEILLANCE_DB_URL', DEFAULT_DB_URL))
    parser.add_argument('--create', action='store_true',
                        help='create the role and database first (needs admin rights)')
    parser.add_argument('--admin-url', default=os.environ.get('SURVEILLANCE_DB_ADMIN_URL',
                                                              'postgresql:///postgres'))
    parser.add_argument('--reset', action='store_true',
                        help='drop all surveillance tables before applying the schema')
    parser.add_argument('--seed-demo', action='store_true',
                        help='insert labelled demo sessions for the dashboard')
    parser.add_argument('--remove-demo', action='store_true',
                        help='delete the demo sessions inserted by --seed-demo')
    args = parser.parse_args()

    try:
        import psycopg2
    except ImportError:
        sys.exit('psycopg2 is required: sudo apt install python3-psycopg2 '
                 '(or pip install psycopg2-binary)')

    if args.reset:
        answer = input('This deletes all recorded surveillance history. Type "reset" to continue: ')
        if answer.strip() != 'reset':
            sys.exit('Cancelled.')
    if args.create:
        create_role_and_database(psycopg2, args.admin_url, args.db_url)

    try:
        connection = psycopg2.connect(args.db_url)
    except psycopg2.OperationalError as error:
        sys.exit(f'Could not connect to {urlparse(args.db_url).hostname}: {error}'
                 'Run with --create first, or check SURVEILLANCE_DB_URL.')
    try:
        apply_schema(connection, args.reset)
        if args.remove_demo:
            with connection.cursor() as cursor:
                cursor.execute('DELETE FROM sessions WHERE end_reason = %s', (DEMO_REASON,))
                print(f'Removed {cursor.rowcount} demo sessions.')
            connection.commit()
        if args.seed_demo:
            seed_demo(connection)
    finally:
        connection.close()
    print('Database ready.')


if __name__ == '__main__':
    main()
