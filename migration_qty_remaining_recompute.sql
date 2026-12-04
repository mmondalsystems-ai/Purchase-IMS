-- Run once in the Supabase SQL editor. Safe to re-run.

-- Remaining = Total Qty (Fixed) - quantity already used by Planned, non-cancelled entries that match
-- Project + Construction Type + Block + LOT + Material Name. Always derived, never hand-maintained,
-- so adding/changing rows in the master sheets can no longer make it drift.
-- For repeated rows of the same combination only the first one (lowest dup_no) is deducted from.
create or replace function ims_qty_recompute(p_project text default null)
returns integer
language plpgsql
as $$
declare
  n integer;
begin
  with used as (
    select r.project,
           lower(btrim(r.construction_type)) as ct,
           lower(btrim(r.block))             as bl,
           lower(btrim(r.lot))               as lo,
           lower(btrim(r.material_name))     as mn,
           sum(r.quantity)                   as qty
      from ims_requests r
     where r.planned = 'Planned' and not r.cancelled
       and (p_project is null or r.project = p_project)
     group by 1, 2, 3, 4, 5
  ),
  first_dup as (
    select project, construction_type, block, lot, material_name, min(dup_no) as d
      from ims_qty_master
     where (p_project is null or project = p_project)
     group by 1, 2, 3, 4, 5
  ),
  calc as (
    select q.id,
           case
             when q.total_qty is null then null
             when q.dup_no = f.d then q.total_qty - coalesce(u.qty, 0)
             else q.total_qty
           end as new_remaining
      from ims_qty_master q
      join first_dup f
        on f.project = q.project and f.construction_type = q.construction_type and f.block = q.block
       and f.lot = q.lot and f.material_name = q.material_name
      left join used u
        on u.project = q.project
       and u.ct = lower(btrim(q.construction_type)) and u.bl = lower(btrim(q.block))
       and u.lo = lower(btrim(q.lot))               and u.mn = lower(btrim(q.material_name))
     where (p_project is null or q.project = p_project)
  )
  update ims_qty_master q
     set remaining = c.new_remaining
    from calc c
   where q.id = c.id and q.remaining is distinct from c.new_remaining;
  get diagnostics n = row_count;
  return n;
end;
$$;

create or replace function ims_sync_masters(p jsonb, overwrite_remaining boolean default false)
returns jsonb
language plpgsql
as $$
declare
  n_people    integer := 0;
  n_vendors   integer := 0;
  n_materials integer := 0;
  n_tasks     integer := 0;
  n_stage     integer := 0;
  n_access    integer := 0;
  n_qty       integer := 0;
begin
  if p ? 'people' then
    insert into ims_people (name, email)
    select distinct on (lower(btrim(x ->> 'name')))
           btrim(x ->> 'name'),
           lower(btrim(coalesce(x ->> 'email', '')))
    from jsonb_array_elements(p -> 'people') as x
    where btrim(coalesce(x ->> 'name', '')) <> ''
    order by lower(btrim(x ->> 'name'))
    on conflict (lower(name)) do update set email = excluded.email;
    get diagnostics n_people = row_count;
  end if;

  if p ? 'vendors' then
    insert into ims_vendors (name)
    select distinct btrim(v)
    from jsonb_array_elements_text(p -> 'vendors') as v
    where btrim(v) <> ''
    on conflict (name) do nothing;
    get diagnostics n_vendors = row_count;
  end if;

  if p ? 'materials' then
    insert into ims_materials (name)
    select distinct btrim(v)
    from jsonb_array_elements_text(p -> 'materials') as v
    where btrim(v) <> ''
    on conflict (name) do nothing;
    get diagnostics n_materials = row_count;
  end if;

  if p ? 'tasks' then
    insert into ims_tasks (name)
    select distinct btrim(v)
    from jsonb_array_elements_text(p -> 'tasks') as v
    where btrim(v) <> ''
    on conflict (name) do nothing;
    get diagnostics n_tasks = row_count;
  end if;

  if p ? 'stage_config' then
    insert into ims_stage_config (stage_key, project, approver)
    select distinct on (x ->> 'stage_key', x ->> 'project')
           x ->> 'stage_key',
           x ->> 'project',
           btrim(coalesce(x ->> 'approver', ''))
    from jsonb_array_elements(p -> 'stage_config') as x
    where coalesce(x ->> 'stage_key', '') <> '' and coalesce(x ->> 'project', '') <> ''
    order by x ->> 'stage_key', x ->> 'project'
    on conflict (stage_key, project) do update set approver = excluded.approver;
    get diagnostics n_stage = row_count;
  end if;

  if p ? 'access_control' then
    delete from ims_access_control where true;
    insert into ims_access_control (sort_order, access_types, projects, stage_keys, notes, names_emails)
    select t.ord::integer,
           coalesce(t.x ->> 'access_types', ''),
           coalesce(t.x ->> 'projects', ''),
           coalesce(t.x ->> 'stage_keys', ''),
           coalesce(t.x ->> 'notes', ''),
           coalesce(t.x ->> 'names_emails', '')
    from jsonb_array_elements(p -> 'access_control') with ordinality as t(x, ord);
    get diagnostics n_access = row_count;
  end if;

  if p ? 'qty_master' then
    insert into ims_qty_master
      (material_status, construction_type, block, lot, material_name, uom,
       total_qty, remaining, project, dup_no)
    select coalesce(t.x ->> 'material_status', ''),
           coalesce(t.x ->> 'construction_type', ''),
           coalesce(t.x ->> 'block', ''),
           coalesce(t.x ->> 'lot', ''),
           coalesce(t.x ->> 'material_name', ''),
           coalesce(t.x ->> 'uom', ''),
           nullif(t.x ->> 'total_qty', '')::numeric,
           nullif(t.x ->> 'remaining', '')::numeric,
           coalesce(t.x ->> 'project', ''),
           coalesce(nullif(t.x ->> 'dup_no', '')::integer, 1)
    from jsonb_array_elements(p -> 'qty_master') with ordinality as t(x, ord)
    order by t.ord
    on conflict (project, construction_type, block, lot, material_name, dup_no)
    do update set
      material_status = excluded.material_status,
      uom             = excluded.uom,
      total_qty       = excluded.total_qty,
      remaining       = case when overwrite_remaining then excluded.remaining
                             else ims_qty_master.remaining end;
    get diagnostics n_qty = row_count;
  end if;

  -- Remaining is always derived from the entries, whatever the sheet says.
  perform ims_qty_recompute(null);

  return jsonb_build_object(
    'people', n_people, 'vendors', n_vendors, 'materials', n_materials, 'tasks', n_tasks,
    'stage_config', n_stage, 'access_control', n_access, 'qty_master', n_qty
  );
end;
$$;

-- Fix every Remaining right now:
select ims_qty_recompute(null) as rows_corrected;
