-- AWA local database schema (SQLite 3.37+)
-- Stored at ~/.local/share/awa/awa.db. Nothing in here ever leaves the machine.
-- The Rust app can load this same file later with include_str!("schema.sql").
-- Every statement is safe to re-run (IF NOT EXISTS / INSERT OR IGNORE).

PRAGMA journal_mode = WAL;   -- lets the shell write while the daemon reads

-- User-adjustable settings (SRS 2.1.2.3, 3.3.7).
CREATE TABLE IF NOT EXISTS settings (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
INSERT OR IGNORE INTO settings (key, value) VALUES ('max_history', '1000');
INSERT OR IGNORE INTO settings (key, value) VALUES ('enabled', '1');

-- One row per command the user runs (SRS 2.1.2.2, 3.3.6).
CREATE TABLE IF NOT EXISTS commands (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    command     TEXT    NOT NULL,
    cwd         TEXT    NOT NULL,          -- directory it was run in
    session     TEXT,                      -- which terminal ran it (NULL for imported history)
    exit_code   INTEGER,                   -- NULL until the command finishes
    duration_ms INTEGER,
    created_at  INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE INDEX IF NOT EXISTS idx_commands_command ON commands (command);
CREATE INDEX IF NOT EXISTS idx_commands_cwd     ON commands (cwd);

-- Keep only the newest max_history rows (SRS 2.1.2.3).
CREATE TRIGGER IF NOT EXISTS trim_history AFTER INSERT ON commands
BEGIN
    DELETE FROM commands
    WHERE id <= NEW.id - (SELECT CAST(value AS INTEGER) FROM settings WHERE key = 'max_history');
END;

-- Saved command explanations, so repeats don't need the model again (SRS 2.1.2.5).
CREATE TABLE IF NOT EXISTS explanations (
    command     TEXT PRIMARY KEY,
    explanation TEXT    NOT NULL,
    destructive INTEGER NOT NULL DEFAULT 0, -- 1 if flagged (rm -rf, dd, ...)
    created_at  INTEGER NOT NULL DEFAULT (unixepoch())
);

-- Cached index of the working directory's files, used as model context (SRS 3.3.7).
CREATE TABLE IF NOT EXISTS file_cache (
    dir        TEXT    NOT NULL,           -- directory that was indexed
    name       TEXT    NOT NULL,           -- entry inside it
    is_dir     INTEGER NOT NULL,
    indexed_at INTEGER NOT NULL DEFAULT (unixepoch()),
    PRIMARY KEY (dir, name)
);

-- Commands ranked for suggestions: most-used first, then most recent.
CREATE VIEW IF NOT EXISTS command_frequency AS
SELECT command,
       COUNT(*)        AS uses,
       MAX(created_at) AS last_used,
       SUM(exit_code = 0) AS successes
FROM commands
GROUP BY command;
