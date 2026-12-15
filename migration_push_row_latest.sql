-- Latest ims_push_row: lowering a quantity is allowed even when Remaining is negative, and blank cells of a
-- stage the request does not have (e.g. Advance Posting) are ignored instead of being rejected.
create or replace function ims_push_row(p_sr_no integer, p_changes jsonb) returns jsonb
language plpgsql as $$
declare
  c_req_cols  constant text[] := array[
    'project','planned','construction_type','block','lot','material_name','material_type','task_name','point_of_uses','uom',
    'quantity','estimated_delivery_date','status','entry_status','cancelled','cancelled_by',
    'cancelled_at','cancel_reason','user_email','remarks','entry_timestamp'];
  c_nontext   constant text[] := array[
    'quantity','estimated_delivery_date','cancelled','cancelled_at','entry_timestamp'];
  c_stage_ts  constant text[] := array['planned_at','actual_at'];
  c_stage_txt constant text[] := array['approver','approved_by','status'];

  v_req        ims_requests%rowtype;
  v_stage_keys text[];
  v_applied    text[] := '{}';
  v_errors     jsonb := '[]'::jsonb;
  k            text;
  v            jsonb;
  val          text;
  v_sk         text;
  v_field      text;
  v_matched    boolean;
  v_new_qty    numeric;
  v_q          record;
begin
  -- Timestamps typed in the sheet are Kolkata time.
  perform set_config('timezone', 'Asia/Kolkata', true);

  select * into v_req from ims_requests where sr_no = p_sr_no for update;
  if not found then
    return jsonb_build_object('ok', false, 'applied', '[]'::jsonb,
      'errors', jsonb_build_array(jsonb_build_object('key', 'sr_no',
        'message', 'Sr No ' || p_sr_no || ' was not found in Supabase.')));
  end if;

  select coalesce(array_agg(distinct stage_key), '{}') into v_stage_keys
    from ims_request_stages where sr_no = p_sr_no;

  for k, v in select key, value from jsonb_each(coalesce(p_changes, '{}'::jsonb)) loop
    begin
      val := case when jsonb_typeof(v) = 'null' then null else v #>> '{}' end;
      v_matched := false;

      -- ---- request level ----
      if k = any (c_req_cols) then
        v_matched := true;
        if val is null and not (k = any (c_nontext)) then val := ''; end if;
        if val = '' and k = any (c_nontext) then val := null; end if;

        if k = 'quantity' then
          if val is null then raise exception 'Quantity cannot be empty.'; end if;
          v_new_qty := val::numeric;
          if v_req.planned = 'Planned' and not v_req.cancelled then
            select id, remaining into v_q
              from ims_qty_master
             where project = v_req.project and construction_type = v_req.construction_type
               and block = v_req.block and lot = v_req.lot and material_name = v_req.material_name
             order by dup_no, id limit 1 for update;
            if found then
              -- Lowering a quantity always frees stock, so only an increase is checked against Remaining.
              if v_new_qty > v_req.quantity
                 and coalesce(v_q.remaining, 0) - (v_new_qty - v_req.quantity) < 0 then
                raise exception 'Quantity % is more than the Remaining % in Material Quantity Master.',
                  v_new_qty, coalesce(v_q.remaining, 0);
              end if;
              update ims_qty_master
                 set remaining = coalesce(remaining, 0) - (v_new_qty - v_req.quantity)
               where id = v_q.id;
            end if;
          end if;
          v_req.quantity := v_new_qty;
        end if;

        execute format(
          'update ims_requests set %I = (jsonb_populate_record(null::ims_requests, jsonb_build_object(%L, %L::text))).%I where sr_no = %s',
          k, k, val, k, p_sr_no);
      end if;

      -- ---- stage level ----
      if not v_matched then
        foreach v_sk in array v_stage_keys loop
          if left(k, length(v_sk) + 1) = v_sk || '_' then
            v_field := substr(k, length(v_sk) + 2);
            v_matched := true;

            if v_field = any (c_stage_txt) then
              update ims_request_stages set
                approver    = case when v_field = 'approver'    then coalesce(val, '') else approver end,
                approved_by = case when v_field = 'approved_by' then coalesce(val, '') else approved_by end,
                status      = case when v_field = 'status'      then coalesce(val, '') else status end
               where sr_no = p_sr_no and stage_key = v_sk;
            elsif v_field = any (c_stage_ts) then
              if val = '' then val := null; end if;
              update ims_request_stages set
                planned_at = case when v_field = 'planned_at' then val::timestamptz else planned_at end,
                actual_at  = case when v_field = 'actual_at'  then val::timestamptz else actual_at end
               where sr_no = p_sr_no and stage_key = v_sk;
            elsif v_field = 'delay_days' then
              if val = '' then val := null; end if;
              update ims_request_stages set delay_days = val::numeric
               where sr_no = p_sr_no and stage_key = v_sk;
            else
              -- stage specific extra field (indentNo, vendorName, poAmount, poNo, ...)
              update ims_request_stages
                 set extras = jsonb_set(
                       extras, array[v_field],
                       case
                         when v_field = 'poAmount' and val ~ '^-?[0-9]+(\.[0-9]+)?$' then to_jsonb(val::numeric)
                         else to_jsonb(coalesce(val, ''))
                       end,
                       true)
               where sr_no = p_sr_no and stage_key = v_sk;
            end if;
            exit;
          end if;
        end loop;
      end if;

      if not v_matched
         and (val is null or val = '')
         and k ~ '^[A-Za-z0-9]+_(status|approver|approved_by|planned_at|actual_at|delay_days)$' then
        -- A blank cell of a stage this request does not have (for example Advance Posting on a
        -- request without advance payment). There is nothing to save, so it is not an error.
        continue;
      end if;

      if not v_matched then
        raise exception 'Unknown column key "%".', k;
      end if;

      v_applied := v_applied || k;
    exception when others then
      v_errors := v_errors || jsonb_build_object('key', k, 'message', sqlerrm);
    end;
  end loop;

  return jsonb_build_object('ok', jsonb_array_length(v_errors) = 0,
                            'applied', to_jsonb(v_applied), 'errors', v_errors);
end;
$$;

-- ---------------------------------------------------------------------------
-- Only the service_role key (used by Apps Script) may call these functions.
-- ---------------------------------------------------------------------------
revoke all on function ims_flat_request(integer) from public;
revoke all on function ims_changes_since(timestamptz, integer, integer) from public;
