//! Persistent event log (SQLite). Live state — tabs, panes, agent status —
//! lives in the server's memory; this keeps the history of what each agent
//! did so it survives restarts. LLM traces will land here too.

use anyhow::{Context, Result};
use rusqlite::{Connection, params};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone)]
pub struct Event {
    pub ts: i64,
    pub kind: String,
    pub detail: String,
}

pub fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub struct Store {
    conn: Connection,
}

impl Store {
    pub fn open(path: &Path) -> Result<Store> {
        let conn = Connection::open(path).with_context(|| format!("opening {}", path.display()))?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                workspace TEXT NOT NULL,
                ts INTEGER NOT NULL,
                kind TEXT NOT NULL,
                detail TEXT NOT NULL DEFAULT ''
            );
            CREATE INDEX IF NOT EXISTS events_ws ON events(workspace, id);",
        )?;
        Ok(Store { conn })
    }

    pub fn open_default() -> Result<Store> {
        Store::open(&crate::paths::db_path()?)
    }

    pub fn record(&self, workspace: &str, kind: &str, detail: &str) -> Result<()> {
        self.conn.execute(
            "INSERT INTO events (workspace, ts, kind, detail) VALUES (?1, ?2, ?3, ?4)",
            params![workspace, now(), kind, detail],
        )?;
        Ok(())
    }

    /// Most recent events first.
    pub fn events(&self, workspace: &str, limit: usize) -> Result<Vec<Event>> {
        let mut stmt = self.conn.prepare(
            "SELECT ts, kind, detail FROM events WHERE workspace = ?1 ORDER BY id DESC LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![workspace, limit as i64], |r| {
            Ok(Event {
                ts: r.get(0)?,
                kind: r.get(1)?,
                detail: r.get(2)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn records_and_lists_newest_first() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Store::open(&tmp.path().join("s.db")).unwrap();
        store.record("auth", "PreToolUse", "Bash: ls").unwrap();
        store
            .record("auth", "Notification", "needs permission")
            .unwrap();
        store.record("other", "Stop", "").unwrap();
        let ev = store.events("auth", 10).unwrap();
        assert_eq!(ev.len(), 2);
        assert_eq!(ev[0].kind, "Notification");
    }
}
