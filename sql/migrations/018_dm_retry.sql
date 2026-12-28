-- Migrace: ruční opakování DM se stejnou časovou značkou („odeslat znovu“ = dodatečné vyžádání ACK)
ALTER TABLE dm_queue
    ADD COLUMN IF NOT EXISTS queued_at DATETIME NULL COMMENT 'Kdy se zpráva naposledy zařadila (ruční opakování)' AFTER next_at;
