"""Record activity windows, decisions, alerts and mission events in PostgreSQL.

Read-only on ROS: subscribes only, never publishes robot commands.

Subscribed topics (all std_msgs/String with JSON content):
  /surveillance/pose_activity_preview        external-camera pose windows
  /surveillance/robot_pose_activity_preview  robot-camera pose windows
  /surveillance/pose_decision_preview        external-camera decisions
  /surveillance/mission_event                runner events (patrol, observation)

The database URL comes from --db-url or SURVEILLANCE_DB_URL. If the database
is down the node keeps running and writes the queued events when it returns.
"""
import argparse
import json
import os
import signal
import sys
import threading
import time
import uuid
from pathlib import Path

from activity_db import (
    DEFAULT_DB_URL, ActivityRecorder, DatabaseWriter, InvalidMessage,
    parse_decision, parse_mission_event, parse_window, utcnow,
)

ROOT = Path(__file__).resolve().parent
TOPICS = {
    '/surveillance/pose_activity_preview': ('window', 'external'),
    '/surveillance/robot_pose_activity_preview': ('window', 'robot'),
    '/surveillance/pose_decision_preview': ('decision', None),
    '/surveillance/mission_event': ('mission', None),
}
READY_TEXT = 'Activity database logger ready.'


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--session-id', default=None,
                        help='UUID shared with the runner (default: new UUID)')
    parser.add_argument('--mode', required=True, choices=('standing', 'walking', 'running'))
    parser.add_argument('--log-file', default=None)
    parser.add_argument('--waypoints', default=str(ROOT / 'config/patrol_waypoints.json'))
    parser.add_argument('--db-url', default=os.environ.get('SURVEILLANCE_DB_URL', DEFAULT_DB_URL))
    args, ros_args = parser.parse_known_args()

    try:
        import psycopg2
    except ImportError:
        print('psycopg2 is not installed for this Python. Activity history will not be saved. '
              'Install it with: sudo apt install python3-psycopg2', flush=True)
        # Exit cleanly: the database is optional for the demo.
        return 0

    session_id = args.session_id or str(uuid.uuid4())
    route = None
    try:
        route = json.loads(Path(args.waypoints).read_text())
    except (OSError, ValueError) as error:
        print('Patrol route not recorded: ' + str(error), flush=True)

    recorder = ActivityRecorder(session_id, args.mode, route_config=route,
                                log_file=args.log_file)

    def connect():
        connection = psycopg2.connect(args.db_url, connect_timeout=3,
                                      application_name='activity_db_logger')
        connection.autocommit = False
        return connection

    writer = DatabaseWriter(recorder, connect,
                            log=lambda text: print(text, flush=True))

    import rclpy
    from rclpy.signals import SignalHandlerOptions
    from std_msgs.msg import String

    rclpy.init(args=ros_args, signal_handler_options=SignalHandlerOptions.NO)
    node = rclpy.create_node('activity_db_logger')
    stop = threading.Event()
    rejected = {'count': 0, 'last_report': 0.0}

    def reject(topic, error):
        rejected['count'] += 1
        now = time.monotonic()
        if now - rejected['last_report'] > 10:
            rejected['last_report'] = now
            node.get_logger().warning(f'Ignored message on {topic}: {error} '
                                      f'({rejected["count"]} ignored so far)')

    def make_callback(topic, kind, camera):
        def callback(message):
            received = utcnow()
            try:
                data = json.loads(message.data)
                if kind == 'window':
                    writer.submit('window', parse_window(data, camera), received)
                elif kind == 'decision':
                    writer.submit('decision', parse_decision(data), received)
                else:
                    event = parse_mission_event(data, recorder.session_id)
                    if event is not None:
                        writer.submit('mission', event, received)
            except (ValueError, InvalidMessage) as error:
                reject(topic, error)
        return callback

    subscriptions = [
        node.create_subscription(String, topic, make_callback(topic, kind, camera), 50)
        for topic, (kind, camera) in TOPICS.items()
    ]

    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: stop.set())

    writer.start()
    print(f'{READY_TEXT} Session {recorder.session_id}, mode {args.mode}.', flush=True)
    last_status = time.monotonic()
    try:
        while rclpy.ok() and not stop.is_set():
            rclpy.spin_once(node, timeout_sec=0.2)
            now = time.monotonic()
            if now - last_status > 60:
                last_status = now
                node.get_logger().info(
                    f'Database rows written: {writer.written}, queued: {writer.pending}, '
                    f'dropped: {writer.dropped}, connected: {writer.connected}')
    finally:
        for subscription in subscriptions:
            node.destroy_subscription(subscription)
        node.destroy_node()
        rclpy.try_shutdown()
        drained = writer.close('Session stopped')
        print('Activity database logger stopped'
              + ('.' if drained else '; some events may not have been written.'), flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
