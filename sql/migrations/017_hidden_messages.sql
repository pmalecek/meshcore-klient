-- Migrace: odstranění strojových zpráv začínajících „#~“ (např. data meshcore-ha-link).
-- Nové se už neukládají (MessageStore::hidden); tady se smažou ty dříve uložené.
DELETE FROM dm_queue WHERE msg_id IN (SELECT id FROM messages WHERE body LIKE '#~%');
DELETE FROM send_queue WHERE msg_id IN (SELECT id FROM messages WHERE body LIKE '#~%');
UPDATE messages SET reaction_of = NULL WHERE reaction_of IN (SELECT id FROM (SELECT id FROM messages WHERE body LIKE '#~%') x);
DELETE FROM messages WHERE body LIKE '#~%';
