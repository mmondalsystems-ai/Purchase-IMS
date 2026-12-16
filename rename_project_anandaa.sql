-- Rename the project "Orchard Anantaa" to "Orchard Anandaa" in every table that stores the project name.
-- Run once in the Supabase SQL editor AT THE SAME TIME as the app deploy (see the steps in the chat).
begin;
update ims_requests      set project = 'Orchard Anandaa' where project = 'Orchard Anantaa';
update ims_qty_master    set project = 'Orchard Anandaa' where project = 'Orchard Anantaa';
-- If the sheet already created rows for the new name, drop the old duplicates first (primary key is stage + project).
delete from ims_stage_config o
 where o.project = 'Orchard Anantaa'
   and exists (select 1 from ims_stage_config n where n.stage_key = o.stage_key and n.project = 'Orchard Anandaa');
update ims_stage_config  set project = 'Orchard Anandaa' where project = 'Orchard Anantaa';

-- Access Control stores project names inside a text list (comma separated). Rename the word there too.
update ims_access_control
   set projects = replace(projects, 'Orchard Anantaa', 'Orchard Anandaa')
 where projects like '%Orchard Anantaa%';

select 'ims_requests' as tbl, count(*) as rows_left_with_old_name from ims_requests where project = 'Orchard Anantaa'
union all select 'ims_qty_master', count(*) from ims_qty_master where project = 'Orchard Anantaa'
union all select 'ims_stage_config', count(*) from ims_stage_config where project = 'Orchard Anantaa'
union all select 'ims_access_control', count(*) from ims_access_control where projects like '%Orchard Anantaa%';
commit;
