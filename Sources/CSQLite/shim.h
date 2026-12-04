// Linux has no SQLite3 Swift module (macOS ships one in its SDK), so
// GlassmuxCore reaches the system libsqlite3 through this header instead.
#include <sqlite3.h>
