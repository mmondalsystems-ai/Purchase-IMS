-- Bulk version of ims_push_row: pushes many rows in ONE call (used by "Push selected rows").
-- Each row is handled on its own, so one bad row never stops the others.
create or replace function ims_push_rows(p_rows jsonb) returns jsonb
language plpgsql as $$
declare
  r       jsonb;
  v_sr    integer;
  v_out   jsonb := '[]'::jsonb;
  v_res   jsonb;
begin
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
