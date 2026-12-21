begin;

create or replace function vdtc_private.import_excel_disbursement(
  p_year integer, p_rows jsonb, p_expected jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := vdtc_private.require_plan_admin();
  review jsonb;
begin
  if p_year is distinct from 2027 or jsonb_typeof(p_rows) is distinct from 'array' then
    raise invalid_parameter_value using message = 'Chỉ nạp danh sách giải ngân năm 2027.';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 1500 then
    raise invalid_parameter_value using message = 'Mỗi lần nạp nhận từ 1 đến 1.500 dòng giải ngân.';
  end if;

  -- Serialize confirmation with manual edits and catalog changes while permitting reads.
  if p_expected is not null then
    lock table public.vdtc_allocations in share mode;
    lock table public.vdtc_disbursements in exclusive mode;
  end if;

  with incoming as (
    select r.line, upper(btrim(r.tracking_code)) as tracking_code, r.month, r.amount,
      nullif(btrim(r.evidence), '') as evidence, nullif(btrim(r.note), '') as note,
      count(*) over (partition by upper(btrim(r.tracking_code)), r.month) as copies
    from jsonb_to_recordset(p_rows) as r(line integer, tracking_code text, month date, amount numeric, evidence text, note text)
  ), checked as (
    select r.line, r.tracking_code, r.month, r.amount, a.id as allocation_id, a.title, a.plan_revision,
      u.name as unit_name, d.amount as previous_amount, coalesce(d.revision, 0) as revision,
      coalesce(r.evidence, d.evidence, '') as evidence, coalesce(r.note, d.note, '') as note,
      case
        when r.line is null or r.line < 1 then 'Số dòng trong tệp không hợp lệ.'
        when r.tracking_code is null or r.tracking_code !~ '^[A-Z0-9][A-Z0-9_-]{0,39}$' then 'Mã theo dõi không hợp lệ.'
        when r.month is null or not isfinite(r.month) or extract(year from r.month) <> p_year or extract(day from r.month) <> 1
          then 'Kỳ giải ngân phải là một tháng của năm 2027.'
        when r.amount is null or r.amount::text in ('NaN', 'Infinity', '-Infinity')
          or abs(r.amount) >= 1000000000000000 or round(r.amount, 3) <> r.amount
          then 'Số giải ngân phải là số hợp lệ, tối đa 3 chữ số thập phân.'
        when char_length(r.evidence) > 400 or char_length(r.note) > 1000 then 'Chứng từ hoặc ghi chú quá dài.'
        when r.copies > 1 then 'Mã theo dõi và kỳ giải ngân bị trùng trong tệp.'
        when a.id is null then 'Mã theo dõi chưa có trong danh mục vốn năm 2027.'
        when a.kind <> 'Dự án' then 'Mã theo dõi thuộc khoản vốn không phải dự án.'
      end as message,
      case when d.revision is null then 'insert'
        when row(r.amount, coalesce(r.evidence, d.evidence, ''), coalesce(r.note, d.note, ''))
           is distinct from row(d.amount, d.evidence, d.note) then 'update'
        else 'same'
      end as action
    from incoming r
    left join public.vdtc_allocations a on a.budget_year = p_year and a.tracking_code = r.tracking_code
    left join public.vdtc_units u on u.code = a.unit_code
    left join public.vdtc_disbursements d on d.allocation_id = a.id and d.month = r.month
  )
  select jsonb_build_object(
    'totals', jsonb_build_object(
      'inserted', count(*) filter (where message is null and action = 'insert'),
      'updated', count(*) filter (where message is null and action = 'update'),
      'unchanged', count(*) filter (where message is null and action = 'same')
    ),
    'rows', coalesce(jsonb_agg(jsonb_build_object(
      'line', line, 'tracking_code', tracking_code, 'title', title, 'unit_name', unit_name,
      'month', month, 'previous_amount', previous_amount, 'amount', amount, 'action', action,
      'allocation_id', allocation_id, 'evidence', evidence, 'note', note
    ) order by line, tracking_code, month) filter (where message is null), '[]'::jsonb),
    'errors', coalesce(jsonb_agg(jsonb_build_object('line', line, 'tracking_code', tracking_code, 'message', message)
      order by line, tracking_code, month) filter (where message is not null), '[]'::jsonb),
    'expected', coalesce(jsonb_agg(jsonb_build_array(allocation_id, month, revision, plan_revision)
      order by tracking_code, month) filter (where message is null), '[]'::jsonb)
  ) into review from checked;

  if p_expected is null then
    return review;
  end if;
  if jsonb_array_length(review->'errors') > 0 or p_expected is distinct from review->'expected' then
    raise sqlstate '40001' using message = 'Danh mục hoặc số giải ngân đã thay đổi. Hãy xem trước lại.';
  end if;

  with changed as materialized (
    select r.*, to_jsonb(d) as before_record
    from jsonb_to_recordset(review->'rows') as r(allocation_id uuid, month date, amount numeric, evidence text, note text, action text)
    left join public.vdtc_disbursements d using (allocation_id, month)
    where r.action <> 'same'
  ), saved as (
    insert into public.vdtc_disbursements as d (allocation_id, month, amount, evidence, note, updated_by)
    select allocation_id, month, amount, evidence, note, actor from changed
    on conflict (allocation_id, month) do update
    set amount = excluded.amount, evidence = excluded.evidence, note = excluded.note,
      revision = d.revision + 1, updated_at = now(), updated_by = excluded.updated_by
    returning d.*
  )
  insert into vdtc_private.disbursement_log
    (allocation_id, month, revision, changed_at, changed_by, previous_record, new_record)
  select s.allocation_id, s.month, s.revision, s.updated_at, actor, c.before_record, to_jsonb(s)
  from saved s join changed c using (allocation_id, month);

  return review->'totals';
end;
$$;

create or replace function public.vdtc_import_excel_disbursement(
  p_year integer, p_rows jsonb, p_expected jsonb
) returns jsonb
language sql security invoker set search_path = ''
as $$
  select vdtc_private.import_excel_disbursement(p_year, p_rows, p_expected);
$$;

revoke all on function vdtc_private.import_excel_disbursement(integer,jsonb,jsonb) from public, anon, authenticated;
revoke all on function public.vdtc_import_excel_disbursement(integer,jsonb,jsonb) from public, anon, authenticated;
grant execute on function vdtc_private.import_excel_disbursement(integer,jsonb,jsonb) to authenticated;
grant execute on function public.vdtc_import_excel_disbursement(integer,jsonb,jsonb) to authenticated;
notify pgrst, 'reload schema';
commit;
