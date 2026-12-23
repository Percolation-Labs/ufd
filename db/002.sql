\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = pg_catalog;
SELECT pg_advisory_xact_lock(hashtext('oagent.install'));
SELECT EXISTS(SELECT FROM oagent.migration WHERE version=2) AS installed \gset
\if :installed
SELECT EXISTS(SELECT FROM oagent.migration WHERE version=2 AND digest=:'digest') AS compatible \gset
\if :compatible
\else
DO $$ BEGIN RAISE EXCEPTION 'migration checksum mismatch'; END $$;
\endif
\else
INSERT INTO oagent.migration VALUES(2, :'digest');
CREATE FUNCTION oagent.page(req jsonb) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT coalesce(jsonb_agg(payload || jsonb_build_object('seq',seq) ORDER BY seq),'[]'::jsonb)
 FROM (
  SELECT seq,payload FROM oagent.revisions r
  WHERE kind=req->>'kind' AND tenant_id='local' AND seq>(req->>'after')::bigint
    AND ((kind='message' AND thread=req->>'thread') OR
         (kind IN ('agent','chat') AND NOT EXISTS (
           SELECT FROM oagent.revisions n WHERE n.tenant_id=r.tenant_id AND n.kind=r.kind
             AND n.entity_id=r.entity_id AND n.revision>r.revision)))
  ORDER BY seq LIMIT least((req->>'limit')::int,101)
 ) items
$$;
REVOKE ALL ON FUNCTION oagent.page(jsonb) FROM public;
\endif
COMMIT;
