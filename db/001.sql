\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = pg_catalog;
SELECT pg_advisory_xact_lock(hashtext('oagent.install'));
SELECT to_regnamespace('oagent') IS NULL AS fresh \gset
\if :fresh
CREATE SCHEMA oagent;
REVOKE ALL ON SCHEMA oagent FROM public;
CREATE TABLE oagent.migration (version int PRIMARY KEY, digest text NOT NULL);
INSERT INTO oagent.migration VALUES (1, :'digest');
CREATE TABLE oagent.revisions (
 seq bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
 tenant_id text NOT NULL DEFAULT 'local',
 actor_id text NOT NULL DEFAULT 'operator',
 kind text NOT NULL,
 entity_id text NOT NULL,
 revision int NOT NULL,
 operation text NOT NULL,
 thread text NOT NULL,
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 change_set_id xid8 NOT NULL DEFAULT pg_current_xact_id(),
 payload jsonb NOT NULL,
 PRIMARY KEY(tenant_id,kind,entity_id,revision)
);
CREATE INDEX ON oagent.revisions(thread,seq);
CREATE TABLE oagent.outbox (
 event_id bigint PRIMARY KEY REFERENCES oagent.revisions(seq),
 tenant_id text, kind text, entity_id text, revision int, operation text, change_set_id xid8
);
CREATE FUNCTION oagent.emit() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
 INSERT INTO oagent.outbox VALUES (NEW.seq,NEW.tenant_id,NEW.kind,NEW.entity_id,NEW.revision,NEW.operation,NEW.change_set_id);
 RETURN NEW;
END $$;
CREATE TRIGGER emit AFTER INSERT ON oagent.revisions FOR EACH ROW EXECUTE FUNCTION oagent.emit();
CREATE FUNCTION oagent.immutable() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN RAISE EXCEPTION 'immutable'; END $$;
CREATE TRIGGER immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON oagent.revisions FOR EACH STATEMENT EXECUTE FUNCTION oagent.immutable();
CREATE FUNCTION oagent.apply(req jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE item jsonb; result jsonb; previous int;
BEGIN
 CASE req->>'op'
 WHEN 'append' THEN
  PERFORM pg_advisory_xact_lock(hashtext('oagent.append'));
  FOR item IN SELECT value FROM jsonb_array_elements(req->'rows') LOOP
   SELECT coalesce(max(revision),0) INTO previous FROM oagent.revisions
    WHERE kind=item->>'kind' AND entity_id=item->>'id';
   IF previous+1 <> (item->>'revision')::int THEN RETURN 'false'::jsonb; END IF;
  END LOOP;
  FOR item IN SELECT value FROM jsonb_array_elements(req->'rows') LOOP
   INSERT INTO oagent.revisions(kind,entity_id,revision,operation,thread,payload)
   VALUES(item->>'kind',item->>'id',(item->>'revision')::int,
    CASE WHEN item->>'revision'='1' THEN 'create' ELSE 'update' END,item->>'thread',item->'value');
  END LOOP;
  RETURN 'true'::jsonb;
 WHEN 'get' THEN
  SELECT payload INTO result FROM oagent.revisions WHERE kind=req->>'kind' AND entity_id=req->>'id' ORDER BY revision DESC LIMIT 1;
 WHEN 'history' THEN
  SELECT jsonb_agg(payload || jsonb_build_object('seq',seq) ORDER BY seq) INTO result
   FROM oagent.revisions WHERE kind='message' AND thread=req->>'thread';
  result:=coalesce(result,'[]'::jsonb);
 ELSE RAISE EXCEPTION 'unknown operation';
 END CASE;
 RETURN coalesce(result,'null'::jsonb);
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA oagent FROM public;
REVOKE ALL ON ALL TABLES IN SCHEMA oagent FROM public;
\else
SELECT EXISTS (SELECT FROM oagent.migration WHERE version=1 AND digest=:'digest') AS compatible \gset
\if :compatible
\else
DO $$ BEGIN RAISE EXCEPTION 'migration checksum mismatch'; END $$;
\endif
\endif
COMMIT;
