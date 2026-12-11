"""The runner turns process output into mission events for the database logger."""
import io
import uuid

from activity_db import parse_mission_event
from flutter_demo_runner import DemoHost


class FakeProbe:
    clock = 42.5

    def __init__(self):
        self.events = []

    def publish_event(self, payload):
        self.events.append(payload)


class FakeProcess:
    def __init__(self, lines):
        self.stdout = io.StringIO(''.join(line + '\n' for line in lines))


def test_markers_and_legs_become_events(tmp_path):
    host = DemoHost('standing', root=tmp_path)
    host.probe = FakeProbe()
    host.write = lambda line: None
    host.read_output('patrol', FakeProcess([
        '[INFO] [1.0] [patrol_once]: Patrol leg 1/4: x=2.628, y=1.044',
        '[INFO] [9.0] [patrol_once]: Patrol leg 1/4 completed.',
        '[INFO] [9.5] [patrol_once]: Patrol leg 1/4: x=2.628, y=1.044',  # marker only once
    ]))
    host.read_output('observation', FakeProcess([
        '[INFO] [30.0] [pose_observation_bridge]: Fresh camera decision accepted for fixed-person test.',
        '[INFO] [31.0] [pose_observation_bridge]: Observation goal sent.',
        '[INFO] [60.0] [pose_observation_bridge]: Resuming patrol at leg 2/4.',
        '[ERROR] [61.0] [pose_observation_bridge]: Controller disabled. Patrol cancelled.',
    ]))
    events = [(e['event'], e['component'], e['leg']) for e in host.probe.events]
    assert events == [
        ('patrol_goal', 'patrol', None),
        ('patrol_leg_started', 'patrol', 1),
        ('patrol_leg_completed', 'patrol', 1),
        ('patrol_leg_started', 'patrol', 1),
        ('standing_trigger', 'observation', None),
        ('observation_goal', 'observation', None),
        ('patrol_resumed_at_leg', 'observation', 2),
        ('process_error', 'observation', None),
    ]
    assert host.errors['observation'].startswith('[ERROR]')
    # Every event passes the logger's validation for this session.
    for payload in host.probe.events:
        assert payload['session_id'] == host.session_id
        assert payload['source_time'] == 42.5
        assert parse_mission_event(payload, host.session_id) is not None
    uuid.UUID(host.session_id)
    host.logfile.close()
    host.session_lock.close()


def test_mission_without_probe_is_ignored(tmp_path):
    host = DemoHost('walking', root=tmp_path)
    host.mission('anything')  # no probe yet: must not raise
    host.logfile.close()
    host.session_lock.close()
