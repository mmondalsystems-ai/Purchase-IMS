-- One statement: every stage (pending AND approved) whose planned date is on a company holiday moves to the
-- next working day (not a Sunday, not a holiday). Time of day is kept. For approved stages (actual date present)
-- Delay (days) is recalculated as (planned - actual) in days, 2 decimals. The shifted rows are shown as the result.
with h as (
  select array[
    date '2027-01-01', date '2027-01-23', date '2027-01-26', date '2027-03-22',
    date '2027-05-01', date '2027-10-02', date '2027-10-06', date '2027-10-07',
    date '2027-10-08', date '2027-10-09', date '2027-10-30', date '2027-12-25'
  ] as days
),
todo as (
  select s.sr_no, s.stage_key, s.planned_at, s.actual_at,
         (s.planned_at at time zone 'Asia/Kolkata')::date as d,
         (select min(g::date) from h, generate_series(
              (s.planned_at at time zone 'Asia/Kolkata')::date,
              (s.planned_at at time zone 'Asia/Kolkata')::date + 14, interval '1 day') g
          where extract(dow from g) <> 0 and g::date <> all (h.days)) as nd
  from ims_request_stages s, h
  where s.planned_at is not null
    and (s.planned_at at time zone 'Asia/Kolkata')::date = any (h.days)
)
update ims_request_stages s
   set planned_at = t.planned_at + (t.nd - t.d) * interval '1 day',
       delay_days = case when t.actual_at is not null
                         then round((extract(epoch from (t.planned_at + (t.nd - t.d) * interval '1 day' - t.actual_at)) / 86400.0)::numeric, 2)
                         else s.delay_days end
  from todo t
 where s.sr_no = t.sr_no and s.stage_key = t.stage_key
returning s.sr_no, s.stage_key, s.planned_at at time zone 'Asia/Kolkata' as planned_ist, s.actual_at, s.delay_days;
