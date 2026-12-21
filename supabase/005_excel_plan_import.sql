begin;

create function vdtc_private.unit_import_key(p_name text,p_level text) returns text
language sql immutable set search_path = ''
as $$ select p_level || ':' || lower(regexp_replace(btrim(p_name),'[[:space:]]+',' ','g')); $$;
revoke all on function vdtc_private.unit_import_key(text,text) from public,anon,authenticated;

create function vdtc_private.import_excel_plan(p_year integer,p_rows jsonb,p_expected jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  r record;
  old_plan public.vdtc_allocations;
  matched_unit text;
  match_count integer;
  unit_key text;
  action text;
  final_assigned numeric;
  final_decision text;
  work jsonb := '[]'::jsonb;
  failed jsonb := '[]'::jsonb;
  new_units jsonb := '{}'::jsonb;
  totals jsonb;
  preview jsonb;
  item jsonb;
  resolved_units jsonb := '{}'::jsonb;
begin
  perform vdtc_private.require_plan_admin();
  if p_year is distinct from 2027 or jsonb_typeof(p_rows) is distinct from 'array' then
    raise invalid_parameter_value using message='Chọn bảng kế hoạch vốn năm 2027.';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 500 then
    raise invalid_parameter_value using message='Mỗi lần nạp nhận từ 1 đến 500 dòng vốn.';
  end if;
  if p_expected is not null then
    lock table public.vdtc_units, public.vdtc_allocations in share row exclusive mode;
  end if;

  for r in select * from jsonb_to_recordset(p_rows) as rows(
    line integer,tracking_code text,project_code text,title text,source text,kind text,
    unit_name text,unit_level text,planned numeric,assigned numeric,decision text
  ) order by line,tracking_code loop
    begin
      r.tracking_code := upper(btrim(r.tracking_code));
      r.title := btrim(r.title);
      r.source := btrim(r.source);
      r.unit_name := nullif(regexp_replace(btrim(r.unit_name),'[[:space:]]+',' ','g'),'');
      r.project_code := nullif(btrim(r.project_code),'');
      r.decision := nullif(btrim(r.decision),'');
      if r.line is null or r.line<1 or r.tracking_code is null or r.tracking_code !~ '^[A-Z0-9][A-Z0-9_-]{0,39}$'
        or r.title is null or char_length(r.title) not between 1 and 600
        or r.source is null or char_length(r.source) not between 1 and 150
        or r.kind is null or r.kind not in ('Dự án','Chờ phân bổ','Nhiệm vụ','Tiết kiệm')
        or char_length(r.decision)>400 or char_length(r.project_code)>60
        or (r.kind='Dự án' and r.unit_name is null) or (r.unit_name is null) <> (r.unit_level is null)
        or (r.unit_name is not null and (char_length(r.unit_name)>250 or r.unit_level not in ('Cấp tỉnh','Cấp xã','Đơn vị khác'))) then
        raise invalid_parameter_value using message='Kiểm tra mã theo dõi, tên, nguồn vốn, loại khoản và đơn vị.';
      end if;
      if r.planned is null or r.planned::text in ('Infinity','-Infinity','NaN')
        or r.planned<0 or r.planned>=1000000000000000 or round(r.planned,3)<>r.planned
        or (r.assigned is null)<>(r.decision is null)
        or (r.assigned is not null and (r.assigned::text in ('Infinity','-Infinity','NaN')
          or r.assigned<0 or r.assigned>r.planned or round(r.assigned,3)<>r.assigned
          or (r.kind='Chờ phân bổ' and r.assigned>0))) then
        raise invalid_parameter_value using message='Kiểm tra số vốn kế hoạch, vốn đã giao và quyết định giao vốn.';
      end if;
      if exists(select 1 from jsonb_array_elements(work) v where v->>'tracking_code'=r.tracking_code) then
        raise invalid_parameter_value using message='Mã theo dõi bị trùng trong Excel.';
      end if;

      unit_key := vdtc_private.unit_import_key(r.unit_name,r.unit_level);
      select count(*), min(code) into match_count, matched_unit from public.vdtc_units u
      where vdtc_private.unit_import_key(u.name,u.level)=unit_key;
      if match_count>1 then raise invalid_parameter_value using message='Danh mục có nhiều đơn vị trùng tên và cấp.'; end if;

      select * into old_plan from public.vdtc_allocations
        where budget_year=p_year and tracking_code=r.tracking_code;
      final_assigned := coalesce(r.assigned,old_plan.assigned);
      final_decision := coalesce(r.decision,old_plan.decision);
      if old_plan.id is null then
        action := 'insert';
        if unit_key is not null and matched_unit is null then
          new_units := new_units || jsonb_build_object(unit_key,jsonb_build_array(r.unit_name,r.unit_level));
        end if;
      else
        if old_plan.kind is distinct from r.kind or old_plan.source is distinct from r.source
          or old_plan.unit_code is distinct from matched_unit or (unit_key is not null and matched_unit is null)
          or (old_plan.project_code is not null and r.project_code is not null and old_plan.project_code<>r.project_code) then
          raise invalid_parameter_value using message='Mã này đã có trên hệ thống với nguồn, loại, đơn vị hoặc mã dự án khác.';
        end if;
        if final_assigned>r.planned or (final_assigned is null)<>(nullif(btrim(final_decision),'') is null) then
          raise invalid_parameter_value using message='Vốn kế hoạch thấp hơn vốn đã giao hoặc hồ sơ giao vốn chưa đủ.';
        end if;
        action := case when (old_plan.title,old_plan.planned,old_plan.assigned,old_plan.decision)
          is distinct from (r.title,r.planned,final_assigned,final_decision) then 'update' else 'same' end;
      end if;
      work := work || jsonb_build_array(jsonb_build_object(
        'line',r.line,'tracking_code',r.tracking_code,'budget_year',p_year,'project_code',r.project_code,
        'title',r.title,'source',r.source,'kind',r.kind,'unit_name',r.unit_name,'unit_key',unit_key,
        'unit_code',matched_unit,'planned',r.planned,'assigned',final_assigned,'decision',final_decision,
        'action',action,'before',to_jsonb(old_plan)));
    exception when invalid_parameter_value then
      failed := failed || jsonb_build_array(jsonb_build_object('line',r.line,'tracking_code',r.tracking_code,'message',sqlerrm));
    end;
  end loop;

  select jsonb_build_object(
    'inserted',count(*) filter(where v->>'action'='insert'),
    'updated',count(*) filter(where v->>'action'='update'),
    'unchanged',count(*) filter(where v->>'action'='same'),
    'new_units',(select count(*) from jsonb_object_keys(new_units)),
    'planned',coalesce(sum((v->>'planned')::numeric),0)) into totals
  from jsonb_array_elements(work) v;
  preview := jsonb_build_object('totals',totals,'rows',work,'errors',failed);
  if p_expected is null then return preview; end if;
  if jsonb_array_length(failed)>0 or p_expected is distinct from preview then
    raise sqlstate '40001' using message='Dữ liệu đã thay đổi hoặc còn lỗi. Hãy xem trước lại trước khi ghi.';
  end if;

  for unit_key,item in select key,value from jsonb_each(new_units) order by key loop
    matched_unit := 'DV-' || upper(replace(gen_random_uuid()::text,'-',''));
    perform vdtc_private.add_unit(matched_unit,item->>0,item->>1);
    resolved_units := resolved_units || jsonb_build_object(unit_key,matched_unit);
  end loop;
  for item in select v from jsonb_array_elements(work) v where v->>'action'<>'same' loop
    matched_unit := coalesce(item->>'unit_code',resolved_units->>(item->>'unit_key'));
    perform vdtc_private.save_plan(
      item || jsonb_build_object('unit_code',matched_unit), (item->'before'->>'plan_revision')::integer);
  end loop;
  return totals;
end;
$$;
revoke all on function vdtc_private.import_excel_plan(integer,jsonb,jsonb) from public,anon,authenticated;
grant execute on function vdtc_private.import_excel_plan(integer,jsonb,jsonb) to authenticated;

create function public.vdtc_import_excel_plan(p_year integer,p_rows jsonb,p_expected jsonb)
returns jsonb language sql security invoker set search_path = ''
as $$ select vdtc_private.import_excel_plan(p_year,p_rows,p_expected); $$;
revoke all on function public.vdtc_import_excel_plan(integer,jsonb,jsonb) from public,anon,authenticated;
grant execute on function public.vdtc_import_excel_plan(integer,jsonb,jsonb) to authenticated;

commit;
