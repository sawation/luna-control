// SQLite only. Device commands, provider credentials and the private gallery have
// no representation here. Proof bytes belong to one submission.
const taskSchema = [
  '''CREATE TABLE IF NOT EXISTS task_template (
    id TEXT PRIMARY KEY, category TEXT NOT NULL, title TEXT NOT NULL,
    criteria TEXT NOT NULL, minutes INTEGER NOT NULL,
    enabled INTEGER NOT NULL DEFAULT 1
  )''',
  '''CREATE TABLE IF NOT EXISTS task_day (
    day TEXT PRIMARY KEY, rest INTEGER NOT NULL DEFAULT 0
  )''',
  '''CREATE TABLE IF NOT EXISTS local_task (
    id INTEGER PRIMARY KEY, category TEXT NOT NULL, title TEXT NOT NULL,
    description TEXT NOT NULL, criteria TEXT NOT NULL,
    difficulty TEXT NOT NULL, created INTEGER NOT NULL, due INTEGER NOT NULL,
    day TEXT NOT NULL, template TEXT, estimated INTEGER NOT NULL,
    points INTEGER NOT NULL, images INTEGER NOT NULL, minutes INTEGER NOT NULL,
    pool TEXT, tomorrow INTEGER NOT NULL DEFAULT 0,
    state TEXT NOT NULL, finished INTEGER,
    UNIQUE(day, template)
  )''',
  '''CREATE INDEX IF NOT EXISTS local_task_day ON local_task(day,category)''',
  '''CREATE TABLE IF NOT EXISTS task_proof (
    id INTEGER PRIMARY KEY, task INTEGER NOT NULL REFERENCES local_task(id),
    note TEXT NOT NULL, photo BLOB, actual_minutes INTEGER NOT NULL,
    created INTEGER NOT NULL, decision TEXT, reviewer TEXT, comment TEXT
  )''',
  '''CREATE INDEX IF NOT EXISTS task_proof_task ON task_proof(task,id)''',
  '''CREATE TABLE IF NOT EXISTS task_reward (
    id INTEGER PRIMARY KEY, task INTEGER NOT NULL UNIQUE REFERENCES local_task(id),
    proof INTEGER NOT NULL UNIQUE REFERENCES task_proof(id),
    points INTEGER NOT NULL, images INTEGER NOT NULL, minutes INTEGER NOT NULL,
    pool TEXT, tomorrow INTEGER NOT NULL, reason TEXT NOT NULL, created INTEGER NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS legacy_task_review (
    id INTEGER PRIMARY KEY, title TEXT NOT NULL, approved INTEGER NOT NULL,
    note TEXT NOT NULL, created INTEGER NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS legacy_point_entry (
    id INTEGER PRIMARY KEY, delta INTEGER NOT NULL, reason TEXT NOT NULL,
    created INTEGER NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS task_badge (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, earned INTEGER NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS task_plan (
    id INTEGER PRIMARY KEY, name TEXT NOT NULL, started INTEGER NOT NULL,
    target_ms INTEGER NOT NULL, accrued_ms INTEGER NOT NULL DEFAULT 0,
    resumed INTEGER, ended INTEGER, state TEXT NOT NULL
  )''',
  '''CREATE UNIQUE INDEX IF NOT EXISTS task_plan_active ON task_plan((1))
    WHERE state IN ('running','paused')''',
  '''CREATE TABLE IF NOT EXISTS task_plan_suggestion (
    id INTEGER PRIMARY KEY, plan INTEGER NOT NULL REFERENCES task_plan(id),
    minutes INTEGER NOT NULL, reason TEXT NOT NULL, state TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS study_item (
    id INTEGER PRIMARY KEY, kind TEXT NOT NULL, prompt TEXT NOT NULL,
    answer TEXT NOT NULL, note TEXT NOT NULL, next_ms INTEGER NOT NULL,
    streak INTEGER NOT NULL DEFAULT 0, errors INTEGER NOT NULL DEFAULT 0,
    UNIQUE(kind,prompt)
  )''',
  '''CREATE TABLE IF NOT EXISTS study_attempt (
    id INTEGER PRIMARY KEY, item INTEGER NOT NULL REFERENCES study_item(id),
    correct INTEGER NOT NULL, created INTEGER NOT NULL, response TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS study_audio (
    item INTEGER NOT NULL REFERENCES study_item(id) ON DELETE CASCADE,
    part INTEGER NOT NULL CHECK(part BETWEEN 0 AND 127),
    wav BLOB NOT NULL CHECK(length(wav) BETWEEN 1 AND 65536),
    PRIMARY KEY(item,part)
  )''',
  '''CREATE TABLE IF NOT EXISTS study_exam (
    id INTEGER PRIMARY KEY,
    started INTEGER NOT NULL,
    finished INTEGER,
    state TEXT NOT NULL CHECK(state IN ('active','finished')),
    correct INTEGER,
    total INTEGER,
    CHECK (
      (state='active' AND finished IS NULL AND correct IS NULL AND total IS NULL) OR
      (state='finished' AND finished IS NOT NULL AND correct IS NOT NULL
        AND total IS NOT NULL AND correct>=0 AND correct<=total AND total>0)
    )
  )''',
  '''CREATE UNIQUE INDEX IF NOT EXISTS study_exam_active
    ON study_exam(state) WHERE state='active' ''',
  '''CREATE TABLE IF NOT EXISTS study_exam_item (
    exam INTEGER NOT NULL REFERENCES study_exam(id) ON DELETE CASCADE,
    position INTEGER NOT NULL CHECK(position>=0),
    section TEXT NOT NULL CHECK(section IN ('language','reading','listening')),
    item INTEGER NOT NULL REFERENCES study_item(id),
    response TEXT NOT NULL DEFAULT '',
    PRIMARY KEY(exam, position)
  )''',
];
