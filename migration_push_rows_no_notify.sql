-- Bulk push without webhook pings.
-- 1) Makes ims_notify_sheet() do nothing when the session flag ims.skip_notify = '1'.
--    It patches the EXISTING function in place, so the Apps Script URL you already pasted is kept.
-- 2) ims_push_rows() sets that flag for its own transaction only, so a bulk push sends no pings.
--    Normal saves from the app are not affected. The 1-minute pull trigger catches up afterwards.

do $$
declare
  d text;
begin
  if to_regprocedure('public.ims_notify_sheet()') is null then
    raise notice 'ims_notify_sheet() does not exist (webhook not set up); nothing to patch.';
    return;
  end if;
  d := pg_get_functiondef('public.ims_notify_sheet()'::regprocedure);
  if d like '%ims.skip_notify%' then
    raise notice 'ims_notify_sheet() is already patched.';
    return;
  end if;
  d := regexp_replace(d, '\mbegin\M',
    E'begin\n  if current_setting(''ims.skip_notify'', true) = ''1'' then return null; end if;', 'i');
  execute d;
end $$;

create or replace function ims_push_rows(p_rows jsonb) returns jsonb
language plpgsql as $$
declare
  r       jsonb;
  v_sr    integer;
  v_out   jsonb := '[]'::jsonb;
  v_res   jsonb;
begin
  perform set_config('ims.skip_notify', '1', true);   -- this transaction only
  for r in select value from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_sr := (r ->> 'sr_no')::integer;
    begin
      v_res := ims_push_row(v_sr, coalesce(r -> 'changes', '{}'::jsonb));
    exception when others then
      v_res := jsonb_build_object('ok', false, 'applied', '[]'::jsonb,
        'errors', jsonb_build_array(jsonb_build_object('key', 'sr_no', 'message', sqlerrm)));
    end;
    v_out := v_out || jsonb_build_object('sr_no', v_sr, 'result', v_res);
  end loop;
  return v_out;
end;
$$;

revoke all on function ims_push_rows(jsonb) from public;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on function ims_push_rows(jsonb) from anon;
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke all on function ims_push_rows(jsonb) from authenticated;
  end if;
end $$;
