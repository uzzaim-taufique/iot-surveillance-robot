-- Surveillance analytics schema (PostgreSQL 13+).
--
-- Every table is keyed to a run of the Flutter demo (a "session"), because the
-- ROS nodes use simulation time, which restarts at zero for each Gazebo run.
-- Wall-clock times (timestamptz) are used for dates and reports; simulation
-- times (seconds) are kept alongside them for checking against ROS logs.
--
-- Track IDs are temporary single-camera box tracks ("<32 hex>:<n>"), not
-- identities. The code publishes identity_verified=false, so the analytics
-- API reports "tracks", never "people".
--
-- The script is idempotent: it can be run again on an existing database.

CREATE TABLE IF NOT EXISTS schema_version (
    version     integer PRIMARY KEY,
    applied_at  timestamptz NOT NULL DEFAULT now()
);

-- One row per patrol configuration (config/patrol_waypoints.json).
-- route_id is the SHA-256 the runner computes over the sorted JSON.
CREATE TABLE IF NOT EXISTS routes (
    route_id      text PRIMARY KEY CHECK (route_id ~ '^[0-9a-f]{64}$'),
    frame_id      text NOT NULL DEFAULT 'map',
    waypoints     jsonb NOT NULL,
    first_used_at timestamptz NOT NULL DEFAULT now()
);

-- One row per Flutter "Start Gazebo Simulation" run.
CREATE TABLE IF NOT EXISTS sessions (
    session_id  uuid PRIMARY KEY,
    mode        text NOT NULL CHECK (mode IN ('standing', 'walking', 'running')),
    route_id    text REFERENCES routes (route_id),
    log_file    text,
    started_at  timestamptz NOT NULL DEFAULT now(),
    ended_at    timestamptz,
    end_reason  text,
    CHECK (ended_at IS NULL OR ended_at >= started_at)
);
CREATE INDEX IF NOT EXISTS sessions_started_idx ON sessions (started_at DESC);

-- Temporary person tracks seen by one camera in one session.
CREATE TABLE IF NOT EXISTS tracks (
    track_id          text PRIMARY KEY CHECK (track_id ~ '^[0-9a-f]{32}:[1-9][0-9]*$'),
    session_id        uuid NOT NULL REFERENCES sessions (session_id) ON DELETE CASCADE,
    camera_source     text NOT NULL CHECK (camera_source IN ('external', 'robot')),
    first_seen_at     timestamptz NOT NULL DEFAULT now(),
    last_seen_at      timestamptz NOT NULL DEFAULT now(),
    first_source_time double precision,
    last_source_time  double precision
);
CREATE INDEX IF NOT EXISTS tracks_session_idx ON tracks (session_id);
CREATE INDEX IF NOT EXISTS tracks_first_seen_idx ON tracks (first_seen_at);

-- Every two-second pose window published by live_pose_monitor.py
-- (/surveillance/pose_activity_preview) or live_robot_pose_monitor.py
-- (/surveillance/robot_pose_activity_preview), including insufficient_data.
CREATE TABLE IF NOT EXISTS activity_windows (
    window_id           bigserial PRIMARY KEY,
    session_id          uuid NOT NULL REFERENCES sessions (session_id) ON DELETE CASCADE,
    camera_source       text NOT NULL CHECK (camera_source IN ('external', 'robot')),
    received_at         timestamptz NOT NULL DEFAULT now(),
    track_id            text REFERENCES tracks (track_id) ON DELETE SET NULL,
    result              text NOT NULL CHECK (result IN (
                            'standing_reference_match', 'walking_reference_match',
                            'running_reference_match', 'uncertain', 'insufficient_data')),
    reason              text,
    method              text,
    speed_torso_lengths_per_second double precision,
    window_start        double precision,
    window_end          double precision,
    source_time         double precision,
    valid_poses         integer CHECK (valid_poses IS NULL OR valid_poses >= 0),
    max_source_gap      double precision,
    activity_confidence double precision CHECK (
                            activity_confidence IS NULL
                            OR activity_confidence BETWEEN 0 AND 1),
    raw                 jsonb NOT NULL
);
CREATE INDEX IF NOT EXISTS activity_windows_session_idx
    ON activity_windows (session_id, camera_source, received_at);
CREATE INDEX IF NOT EXISTS activity_windows_received_idx ON activity_windows (received_at);

-- Every decision published by pose_decision_preview.py
-- (/surveillance/pose_decision_preview). The node only publishes on change.
CREATE TABLE IF NOT EXISTS decisions (
    decision_id               bigserial PRIMARY KEY,
    session_id                uuid NOT NULL REFERENCES sessions (session_id) ON DELETE CASCADE,
    received_at               timestamptz NOT NULL DEFAULT now(),
    track_id                  text REFERENCES tracks (track_id) ON DELETE SET NULL,
    action                    text NOT NULL CHECK (action IN (
                                  'walking_alert_candidate', 'running_alert_candidate',
                                  'collect_stationary_evidence', 'stationary_review_candidate',
                                  'hold_insufficient_evidence')),
    reason                    text,
    stationary_scene_seconds  double precision,
    source_time               double precision,
    raw                       jsonb NOT NULL
);
CREATE INDEX IF NOT EXISTS decisions_session_idx ON decisions (session_id, received_at);

-- Continuous episodes of one activity on one track (what the documentation
-- calls ACTIVITIES). Built by the logger from consecutive windows; an episode
-- closes when the label or track changes, evidence is lost, or the session ends.
CREATE TABLE IF NOT EXISTS activities (
    activity_id        bigserial PRIMARY KEY,
    session_id         uuid NOT NULL REFERENCES sessions (session_id) ON DELETE CASCADE,
    camera_source      text NOT NULL CHECK (camera_source IN ('external', 'robot')),
    track_id           text REFERENCES tracks (track_id) ON DELETE SET NULL,
    activity_type      text NOT NULL CHECK (activity_type IN ('standing', 'walking', 'running')),
    started_at         timestamptz NOT NULL,
    ended_at           timestamptz,
    start_source_time  double precision NOT NULL,
    end_source_time    double precision NOT NULL,
    duration_sec       double precision GENERATED ALWAYS AS
                           (end_source_time - start_source_time) STORED,
    window_count       integer NOT NULL DEFAULT 1 CHECK (window_count >= 1),
    mean_speed         double precision,
    max_speed          double precision,
    is_open            boolean NOT NULL DEFAULT true,
    CHECK (end_source_time >= start_source_time)
);
CREATE INDEX IF NOT EXISTS activities_started_idx ON activities (started_at DESC);
CREATE INDEX IF NOT EXISTS activities_session_idx ON activities (session_id, camera_source);
CREATE INDEX IF NOT EXISTS activities_type_idx ON activities (activity_type, started_at);

-- Walking/running notifications: the rows behind the app's Activity Log.
-- Deduplicated with the same rule as main.dart: a new alert only when the
-- (activity, track) key changes for that camera.
CREATE TABLE IF NOT EXISTS alerts (
    alert_id       bigserial PRIMARY KEY,
    session_id     uuid NOT NULL REFERENCES sessions (session_id) ON DELETE CASCADE,
    camera_source  text NOT NULL CHECK (camera_source IN ('external', 'robot')),
    created_at     timestamptz NOT NULL DEFAULT now(),
    track_id       text REFERENCES tracks (track_id) ON DELETE SET NULL,
    activity_type  text NOT NULL CHECK (activity_type IN ('walking', 'running')),
    source_time    double precision,
    acknowledged   boolean NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS alerts_created_idx ON alerts (created_at DESC);

-- Robot responses and patrol progress reported by the runner on
-- /surveillance/mission_event (standing trigger, observation goal, patrol
-- legs, completion, errors, component start/stop).
CREATE TABLE IF NOT EXISTS mission_events (
    event_id     bigserial PRIMARY KEY,
    session_id   uuid NOT NULL REFERENCES sessions (session_id) ON DELETE CASCADE,
    created_at   timestamptz NOT NULL DEFAULT now(),
    source_time  double precision,
    event        text NOT NULL CHECK (event ~ '^[a-z][a-z0-9_]{0,63}$'),
    component    text,
    leg          integer CHECK (leg IS NULL OR leg BETWEEN 1 AND 4),
    message      text,
    data         jsonb
);
CREATE INDEX IF NOT EXISTS mission_events_session_idx ON mission_events (session_id, created_at);
CREATE INDEX IF NOT EXISTS mission_events_event_idx ON mission_events (event, created_at);

-- Flat view used by the Activity Records screen.
CREATE OR REPLACE VIEW activity_records AS
SELECT a.activity_id,
       a.session_id,
       s.mode            AS session_mode,
       a.camera_source,
       a.track_id,
       a.activity_type,
       a.started_at,
       a.ended_at,
       a.start_source_time,
       a.end_source_time,
       a.duration_sec,
       a.window_count,
       a.mean_speed,
       a.max_speed,
       a.is_open
FROM activities a
JOIN sessions s USING (session_id);

INSERT INTO schema_version (version) VALUES (1) ON CONFLICT DO NOTHING;
