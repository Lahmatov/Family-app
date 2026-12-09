-- "Not found" must reach clients as HTTP 404 (SQLSTATE PT404), never as a 500 (P0002).
begin;
select plan(1);

select is(
  (select array_agg(p.proname::text order by p.proname) from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.prosrc like '%''P0002''%'),
  null,
  'no API function raises P0002 (PostgREST would answer 500)'
);

select * from finish();
rollback;
