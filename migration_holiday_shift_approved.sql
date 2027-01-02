-- One-off: stages that are ALREADY approved (actual date present) and whose planned date falls on a company
-- holiday: the planned date moves to the next working day (time of day kept) and Delay (days) is recalculated
-- with the app's own rule: (planned - actual) in days, 2 decimals. Pending stages are handled by
-- migration_holiday_shift.sql. Safe to run again: after the first run nothing is left on a holiday.
do $$
declare
  holidays date[] := array[
    date '2027-01-01', date '2027-01-23', date '2027-01-26', date '2027-03-22', date '2027-05-01', date '2027-10-02', date '2027-10-06', date '2027-10-07', date '2027-10-08', date '2027-10-09', date '2027-10-30', date '2027-12-25'
  ];
  r record;
  new_ts timestamptz;
  moved integer := 0;
begin
  for r in
    select sr_no, stage_key, planned_at, actual_at, delay_days from ims_request_stages
    where planned_at is not null and actual_at is not null
  loop
    if (r.planned_at at time zone 'Asia/Kolkata')::date = any (holidays) then
      new_ts := r.planned_at;
      while extract(dow from (new_ts at time zone 'Asia/Kolkata')::date) = 0
         or (new_ts at time zone 'Asia/Kolkata')::date = any (holidays) loop
        new_ts := new_ts + interval '1 day';
      end loop;
      update ims_request_stages
         set planned_at = new_ts,
             delay_days = round((extract(epoch from (new_ts - r.actual_at)) / 86400.0)::numeric, 2)
       where sr_no = r.sr_no and stage_key = r.stage_key;
      moved := moved + 1;
    end if;
  end loop;
  raise notice 'Approved stages moved: %', moved;
end $$;
