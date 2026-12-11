"""Test fixtures. Needs a PostgreSQL server where TEST_DB_ADMIN_URL may create databases.

    TEST_DB_ADMIN_URL=postgresql://postgres@127.0.0.1:5432/postgres pytest tests

Tests are skipped when no server is reachable.
"""
import os
import sys
import uuid
from pathlib import Path
from urllib.parse import urlparse, urlunparse

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / 'ros_ws'))

ADMIN_URL = os.environ.get('TEST_DB_ADMIN_URL', 'postgresql://postgres@127.0.0.1:5432/postgres')


@pytest.fixture()
def db_url():
    psycopg2 = pytest.importorskip('psycopg2')
    name = 'surveillance_test_' + uuid.uuid4().hex[:8]
    try:
        admin = psycopg2.connect(ADMIN_URL, connect_timeout=3)
    except psycopg2.OperationalError as error:
        pytest.skip(f'PostgreSQL not reachable: {error}')
    admin.autocommit = True
    with admin.cursor() as cursor:
        cursor.execute(f'CREATE DATABASE {name}')
    url = urlunparse(urlparse(ADMIN_URL)._replace(path='/' + name))
    connection = psycopg2.connect(url)
    with connection.cursor() as cursor:
        cursor.execute((ROOT / 'database' / 'schema.sql').read_text())
    connection.commit()
    connection.close()
    try:
        yield url
    finally:
        with admin.cursor() as cursor:
            cursor.execute(f'DROP DATABASE IF EXISTS {name} WITH (FORCE)')
        admin.close()
