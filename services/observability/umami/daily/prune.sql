-- What is older than 25 months goes, and then the visitors with nothing left.
\set old 'now() - interval ''25 months'''
BEGIN;
DELETE FROM event_data WHERE created_at < :old;
DELETE FROM revenue WHERE created_at < :old;
DELETE FROM website_event WHERE created_at < :old;
DELETE FROM session_data WHERE created_at < :old;
DELETE FROM session_link WHERE created_at < :old;
DELETE FROM session s WHERE s.created_at < :old
  AND NOT EXISTS (SELECT 1 FROM website_event e WHERE e.session_id = s.session_id);
COMMIT;
