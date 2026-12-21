begin;

alter table public.vdtc_allocations
  add column plan_revision integer not null default 1 check (plan_revision > 0);

create table vdtc_private.plan_log (
  id bigint generated always as identity primary key,
  allocation_id uuid not null references public.vdtc_allocations (id),
  changed_by uuid not null,
  changed_at timestamptz not null default now(),
  previous_record jsonb,
  new_record jsonb not null
);
alter table vdtc_private.plan_log enable row level security;
revoke all on vdtc_private.plan_log from public, anon, authenticated;

create function vdtc_private.require_plan_admin() returns uuid
language plpgsql stable set search_path = ''
as $$
declare actor uuid := auth.uid();
begin
  if actor is null or not exists (
    select 1 from vdtc_private.memberships m where m.user_id=actor and m.role='admin' and m.active
  ) then raise insufficient_privilege using message='Chỉ quản trị viên được cập nhật danh mục vốn.'; end if;
  return actor;
end;
$$;
revoke all on function vdtc_private.require_plan_admin() from public, anon, authenticated;

create function vdtc_private.add_unit(p_code text,p_name text,p_level text) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform vdtc_private.require_plan_admin();
  if p_code is null or upper(btrim(p_code)) !~ '^[A-Z0-9][A-Z0-9_-]{0,39}$'
    or p_name is null or char_length(btrim(p_name)) not between 1 and 250
    or p_level is null or p_level not in ('Cấp tỉnh','Cấp xã','Đơn vị khác') then
    raise invalid_parameter_value using message='Kiểm tra mã, tên và cấp đơn vị.';
  end if;
  insert into public.vdtc_units(code,name,level)
    values(upper(btrim(p_code)),btrim(p_name),p_level)
    on conflict(code) do nothing;
  if not found then raise unique_violation using message='Mã đơn vị đã tồn tại.'; end if;
end;
$$;
revoke all on function vdtc_private.add_unit(text,text,text) from public, anon, authenticated;
grant execute on function vdtc_private.add_unit(text,text,text) to authenticated;

create function vdtc_private.save_plan(
  p_entry jsonb,p_expected_revision integer
) returns void language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := vdtc_private.require_plan_admin();
  payload public.vdtc_allocations := jsonb_populate_record(null::public.vdtc_allocations,p_entry);
  prior public.vdtc_allocations;
  saved public.vdtc_allocations;
  planned_amount numeric := (p_entry->>'planned')::numeric;
  assigned_amount numeric := nullif(p_entry->>'assigned','')::numeric;
begin
  payload.tracking_code := upper(btrim(payload.tracking_code));
  payload.title := btrim(payload.title);
  payload.source := btrim(payload.source);
  payload.decision := nullif(btrim(payload.decision),'');
  payload.project_code := nullif(btrim(payload.project_code),'');
  if payload.budget_year is null or payload.budget_year not between 2000 and 2100
    or payload.tracking_code is null or payload.tracking_code !~ '^[A-Z0-9][A-Z0-9_-]{0,39}$'
    or payload.title is null or char_length(payload.title) not between 1 and 600
    or planned_amount is null or planned_amount::text in ('NaN','Infinity','-Infinity')
    or planned_amount < 0 or round(planned_amount,3) <> planned_amount
    or (payload.decision is null) <> (assigned_amount is null)
    or char_length(payload.decision) > 400
    or (assigned_amount is not null and (
      assigned_amount::text in ('NaN','Infinity','-Infinity') or assigned_amount < 0 or assigned_amount > planned_amount
      or round(assigned_amount,3) <> assigned_amount)) then
    raise invalid_parameter_value using message='Kiểm tra năm, mã, tên, số vốn và quyết định giao vốn.';
  end if;
  if p_expected_revision is null then
    if payload.source is null or char_length(payload.source) not between 1 and 150
      or payload.kind is null or payload.kind not in ('Dự án','Chờ phân bổ','Nhiệm vụ','Tiết kiệm')
      or (payload.kind='Dự án' and payload.unit_code is null)
      or (payload.kind='Chờ phân bổ' and assigned_amount > 0)
      or char_length(payload.project_code) > 60 then
      raise invalid_parameter_value using message='Kiểm tra nguồn vốn, loại khoản, đơn vị và mã dự án.';
    end if;
    insert into public.vdtc_allocations(budget_year,tracking_code,project_code,title,source,kind,unit_code,planned,assigned,decision)
    values(payload.budget_year,payload.tracking_code,payload.project_code,payload.title,payload.source,payload.kind,payload.unit_code,planned_amount,assigned_amount,payload.decision)
    on conflict(budget_year,tracking_code) do nothing
    returning * into saved;
    if not found then raise unique_violation using message='Mã theo dõi đã tồn tại trong năm.'; end if;
  else
    select * into prior from public.vdtc_allocations
    where budget_year=payload.budget_year and tracking_code=payload.tracking_code for update;
    if not found or prior.plan_revision <> p_expected_revision then
      raise sqlstate '40001' using message='Dòng vốn đã thay đổi. Hãy tải lại danh mục trước khi sửa.';
    end if;
    if prior.kind='Chờ phân bổ' and assigned_amount > 0 then
      raise invalid_parameter_value using message='Khoản chờ phân bổ cần được giao theo dòng vốn chi tiết.';
    end if;
    update public.vdtc_allocations
    set title=payload.title,planned=planned_amount,assigned=assigned_amount,decision=payload.decision,
      plan_revision=plan_revision+1
    where id=prior.id returning * into saved;
  end if;
  insert into vdtc_private.plan_log(allocation_id,changed_by,previous_record,new_record)
    values(saved.id,actor,case when prior.id is not null then to_jsonb(prior) end,to_jsonb(saved));
end;
$$;
revoke all on function vdtc_private.save_plan(jsonb,integer) from public, anon, authenticated;
grant execute on function vdtc_private.save_plan(jsonb,integer) to authenticated;

create function public.vdtc_add_unit(p_code text,p_name text,p_level text) returns void
language sql security invoker set search_path = ''
as $$ select vdtc_private.add_unit(p_code,p_name,p_level); $$;
revoke all on function public.vdtc_add_unit(text,text,text) from public, anon, authenticated;
grant execute on function public.vdtc_add_unit(text,text,text) to authenticated;

create function public.vdtc_save_plan(p_entry jsonb,p_expected_revision integer) returns void
language sql security invoker set search_path = ''
as $$ select vdtc_private.save_plan(p_entry,p_expected_revision); $$;
revoke all on function public.vdtc_save_plan(jsonb,integer) from public, anon, authenticated;
grant execute on function public.vdtc_save_plan(jsonb,integer) to authenticated;

commit;
