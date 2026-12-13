-- One row per install per UTC day it pinged. Apply: npx wrangler d1 execute ringstatus-usage --remote --file worker/schema.sql
CREATE TABLE IF NOT EXISTS pings (
  id TEXT NOT NULL,
  day TEXT NOT NULL,
  os TEXT NOT NULL,
  PRIMARY KEY (id, day)
);
