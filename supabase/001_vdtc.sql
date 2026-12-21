begin;

create schema if not exists vdtc_private;
revoke all on schema vdtc_private from public, anon, authenticated;
grant usage on schema vdtc_private to authenticated;

create table public.vdtc_units (
  code text primary key,
  name text not null,
  level text not null check (level in ('Cấp tỉnh', 'Cấp xã', 'Đơn vị khác'))
);

create table vdtc_private.memberships (
  user_id uuid primary key references auth.users (id) on delete cascade,
  role text not null check (role in ('unit', 'stc')),
  unit_code text references public.vdtc_units (code),
  active boolean not null default true,
  check ((role = 'unit' and unit_code is not null) or (role = 'stc' and unit_code is null))
);

create table public.vdtc_allocations (
  id uuid primary key default gen_random_uuid(),
  budget_year smallint not null check (budget_year between 2000 and 2100),
  tracking_code text not null,
  project_code text,
  title text not null,
  source text not null,
  kind text not null,
  unit_code text references public.vdtc_units (code),
  planned numeric(18,3) not null check (planned >= 0),
  assigned numeric(18,3) check (assigned >= 0),
  decision text,
  unique (budget_year, tracking_code),
  check (kind <> 'Dự án' or unit_code is not null)
);

create table public.vdtc_disbursements (
  allocation_id uuid not null references public.vdtc_allocations (id),
  month date not null check (extract(day from month) = 1),
  amount numeric(18,3) not null,
  evidence text not null default '' check (char_length(evidence) <= 400),
  note text not null default '' check (char_length(note) <= 1000),
  revision integer not null default 1 check (revision >= 1),
  updated_at timestamptz not null default now(),
  updated_by uuid not null,
  primary key (allocation_id, month)
);

create table vdtc_private.disbursement_log (
  id bigint generated always as identity primary key,
  allocation_id uuid not null references public.vdtc_allocations(id),
  month date not null,
  revision integer not null,
  changed_at timestamptz not null,
  changed_by uuid not null,
  previous_record jsonb,
  new_record jsonb not null
);

create index vdtc_allocations_by_unit on public.vdtc_allocations (unit_code);
create index vdtc_disbursements_by_month on public.vdtc_disbursements (month);

alter table public.vdtc_units enable row level security;
alter table public.vdtc_allocations enable row level security;
alter table public.vdtc_disbursements enable row level security;
alter table vdtc_private.memberships enable row level security;
alter table vdtc_private.disbursement_log enable row level security;
revoke all on public.vdtc_units, public.vdtc_allocations, public.vdtc_disbursements
  from public, anon, authenticated;
grant select on public.vdtc_units, public.vdtc_allocations, public.vdtc_disbursements to authenticated;

create function vdtc_private.can_read_unit(p_unit_code text) returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from vdtc_private.memberships m
    where m.user_id = (select auth.uid()) and m.active
      and (m.role = 'stc' or m.unit_code = p_unit_code)
  );
$$;
revoke all on function vdtc_private.can_read_unit(text) from public, anon, authenticated;
grant execute on function vdtc_private.can_read_unit(text) to authenticated;

create policy vdtc_unit_read on public.vdtc_units
  for select to authenticated using (vdtc_private.can_read_unit(code));
create policy vdtc_allocation_read on public.vdtc_allocations
  for select to authenticated using (vdtc_private.can_read_unit(unit_code));
create policy vdtc_disbursement_read on public.vdtc_disbursements
  for select to authenticated using (
    exists (select 1 from public.vdtc_allocations a where a.id = allocation_id)
  );

create function vdtc_private.vdtc_profile()
returns table (role text, unit_code text)
language sql stable security definer set search_path = ''
as $$
  select m.role, m.unit_code from vdtc_private.memberships m
  where m.user_id = (select auth.uid()) and m.active;
$$;
revoke all on function vdtc_private.vdtc_profile() from public, anon, authenticated;
grant execute on function vdtc_private.vdtc_profile() to authenticated;

create function vdtc_private.vdtc_save_disbursement(
  p_allocation_id uuid, p_month date, p_amount numeric,
  p_evidence text, p_note text, p_expected_revision integer
) returns public.vdtc_disbursements
language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  before_row public.vdtc_disbursements;
  saved public.vdtc_disbursements;
begin
  if actor is null or not exists (
    select 1 from public.vdtc_allocations a
    join vdtc_private.memberships m on m.unit_code = a.unit_code
    where a.id = p_allocation_id and a.kind = 'Dự án'
      and a.budget_year = extract(year from p_month)
      and m.user_id = actor and m.role = 'unit' and m.active
  ) then
    raise insufficient_privilege using message = 'Tài khoản không có quyền nhập cho dòng vốn này.';
  end if;
  if p_expected_revision is null or p_expected_revision < 0
    or p_month is null or extract(day from p_month) <> 1
    or p_amount is null or p_amount::text in ('NaN', 'Infinity', '-Infinity')
    or abs(p_amount) >= 1000000000000000 or round(p_amount, 3) <> p_amount then
    raise invalid_parameter_value using message = 'Kiểm tra kỳ báo cáo và số tiền nhập (tối đa 3 chữ số thập phân).';
  end if;

  if p_expected_revision = 0 then
    insert into public.vdtc_disbursements (allocation_id, month, amount, evidence, note, updated_by)
    values (p_allocation_id, p_month, p_amount, coalesce(p_evidence, ''), coalesce(p_note, ''), actor)
    on conflict (allocation_id, month) do nothing
    returning * into saved;
  else
    select * into before_row from public.vdtc_disbursements
    where allocation_id = p_allocation_id and month = p_month for update;
    if before_row.revision = p_expected_revision then
      update public.vdtc_disbursements
      set amount = p_amount, evidence = coalesce(p_evidence, ''), note = coalesce(p_note, ''),
        revision = revision + 1, updated_by = actor, updated_at = now()
      where allocation_id = p_allocation_id and month = p_month
      returning * into saved;
    end if;
  end if;

  if saved.allocation_id is null then
    raise sqlstate '40001' using message = 'Dòng này vừa được cập nhật. Hãy tải lại số liệu trước khi lưu.';
  end if;

  insert into vdtc_private.disbursement_log
    (allocation_id, month, revision, changed_at, changed_by, previous_record, new_record)
  values (
    saved.allocation_id, saved.month, saved.revision, saved.updated_at, actor,
    case when before_row.revision is not null then to_jsonb(before_row) end, to_jsonb(saved)
  );
  return saved;
end;
$$;
revoke all on function vdtc_private.vdtc_save_disbursement(uuid,date,numeric,text,text,integer)
  from public, anon, authenticated;
grant execute on function vdtc_private.vdtc_save_disbursement(uuid,date,numeric,text,text,integer)
  to authenticated;


create function public.vdtc_profile()
returns table (role text, unit_code text)
language sql stable security invoker set search_path = ''
as $$
  select role, unit_code from vdtc_private.vdtc_profile();
$$;
revoke all on function public.vdtc_profile() from public, anon, authenticated;
grant execute on function public.vdtc_profile() to authenticated;

create function public.vdtc_save_disbursement(
  p_allocation_id uuid, p_month date, p_amount numeric,
  p_evidence text, p_note text, p_expected_revision integer
) returns public.vdtc_disbursements
language sql security invoker set search_path = ''
as $$
  select * from vdtc_private.vdtc_save_disbursement(
    p_allocation_id, p_month, p_amount, p_evidence, p_note, p_expected_revision
  );
$$;
revoke all on function public.vdtc_save_disbursement(uuid,date,numeric,text,text,integer)
  from public, anon, authenticated;
grant execute on function public.vdtc_save_disbursement(uuid,date,numeric,text,text,integer)
  to authenticated;

commit;
