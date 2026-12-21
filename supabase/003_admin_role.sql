begin;
alter table vdtc_private.memberships
  drop constraint memberships_role_check,
  drop constraint memberships_check,
  add constraint memberships_role_check check (role in ('unit','stc','admin')),
  add constraint memberships_unit_scope check ((role='unit') = (unit_code is not null));

create or replace function vdtc_private.can_read_unit(p_unit_code text) returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from vdtc_private.memberships m
    where m.user_id=(select auth.uid()) and m.active
      and (m.role in ('admin','stc') or m.unit_code=p_unit_code)
  );
$$;

create function vdtc_private.list_members()
returns table(user_id uuid,email text,member_role text,unit_code text,active boolean)
language sql stable security definer set search_path = ''
as $$
  select u.id,u.email::text,m.role,m.unit_code,coalesce(m.active,false)
  from auth.users u left join vdtc_private.memberships m on m.user_id=u.id
  where u.email is not null and exists (
    select 1 from vdtc_private.memberships actor
    where actor.user_id=(select auth.uid()) and actor.active and actor.role='admin'
  );
$$;
revoke all on function vdtc_private.list_members() from public,anon,authenticated;
grant execute on function vdtc_private.list_members() to authenticated;

create function vdtc_private.set_member(p_user uuid,p_role text,p_unit_code text,p_active boolean)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (
    select 1 from vdtc_private.memberships actor
    where actor.user_id=(select auth.uid()) and actor.active and actor.role='admin'
  ) then raise insufficient_privilege using message='Cần quyền quản trị để phân quyền tài khoản.'; end if;
  if p_user is null or p_role is null or p_role not in ('unit','stc') or p_active is null
    or (p_role='unit') <> (p_unit_code is not null) then
    raise invalid_parameter_value using message='Chọn vai trò và đơn vị hợp lệ.';
  end if;
  insert into vdtc_private.memberships as member (user_id,role,unit_code,active)
  values(p_user,p_role,p_unit_code,p_active)
  on conflict (user_id) do update set role=excluded.role,unit_code=excluded.unit_code,active=excluded.active
  where member.role <> 'admin';
  if not found then raise insufficient_privilege using message='Không thể sửa quyền của tài khoản quản trị.'; end if;
end;
$$;
revoke all on function vdtc_private.set_member(uuid,text,text,boolean) from public,anon,authenticated;
grant execute on function vdtc_private.set_member(uuid,text,text,boolean) to authenticated;

create function public.vdtc_admin_members()
returns table(user_id uuid,email text,member_role text,unit_code text,active boolean)
language sql stable security invoker set search_path = ''
as $$ select * from vdtc_private.list_members(); $$;
revoke all on function public.vdtc_admin_members() from public,anon,authenticated;
grant execute on function public.vdtc_admin_members() to authenticated;

create function public.vdtc_admin_set_member(p_user uuid,p_role text,p_unit_code text,p_active boolean)
returns void language sql security invoker set search_path = ''
as $$ select vdtc_private.set_member(p_user,p_role,p_unit_code,p_active); $$;
revoke all on function public.vdtc_admin_set_member(uuid,text,text,boolean) from public,anon,authenticated;
grant execute on function public.vdtc_admin_set_member(uuid,text,text,boolean) to authenticated;

commit;
