-- "Not found" from RPCs answered HTTP 500, which hides real server errors in monitoring. PostgREST turns
-- SQLSTATE PTxyz into HTTP status xyz, so these functions now raise PT404. Bodies are otherwise unchanged
-- copies of their latest definitions; CREATE OR REPLACE keeps the existing grants.

create or replace function public.approve_request(p_request uuid) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_family uuid;
  v_req public.approval_requests;
begin
  perform private.require_mfa();

  select family_id into v_family from public.approval_requests where id = p_request;
  if v_family is null or not private.has_role(v_family, 'admin') then
    raise exception 'request not found' using errcode = 'PT404';
  end if;

  perform 1 from public.families where id = v_family for update;

  select * into v_req from public.approval_requests where id = p_request for update;
  if v_req.id is null then
    raise exception 'request not found' using errcode = 'PT404';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'request is not pending' using errcode = '55000';
  end if;
  if v_req.expires_at < now() then
    raise exception 'request expired' using errcode = '55000';
  end if;
  if v_req.requested_by = auth.uid() then
    raise exception 'a second admin must approve' using errcode = '42501';
  end if;
  if v_req.requested_by is null or not exists (
    select 1 from public.family_members
    where family_id = v_req.family_id and user_id = v_req.requested_by and role = 'admin'
  ) then
    raise exception 'requester is no longer an admin' using errcode = '55000';
  end if;

  update public.approval_requests
    set status = 'executed', decided_by = auth.uid(), decided_at = now()
    where id = v_req.id
    returning * into v_req;

  perform private.audit(v_req.family_id, 'approval.approved', 'approval_request', v_req.id,
    jsonb_build_object('action', v_req.action));

  -- delete_family removes the audit trail with the family; that is intended.
  perform private.execute_approval(v_req);
end
$$;

create or replace function public.reject_request(p_request uuid) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_req public.approval_requests;
  v_status public.approval_status;
begin
  perform private.require_mfa();

  select * into v_req from public.approval_requests where id = p_request for update;
  if v_req.id is null or not private.has_role(v_req.family_id, 'admin') then
    raise exception 'request not found' using errcode = 'PT404';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'request is not pending' using errcode = '55000';
  end if;

  v_status := case when v_req.requested_by = auth.uid() then 'cancelled' else 'rejected' end;

  update public.approval_requests
    set status = v_status, decided_by = auth.uid(), decided_at = now()
    where id = v_req.id;

  perform private.audit(v_req.family_id, 'approval.' || v_status::text, 'approval_request', v_req.id,
    jsonb_build_object('action', v_req.action));
end
$$;

create or replace function public.accept_invitation(p_invitation uuid) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_inv public.family_invitations;
  v_email text := lower(auth.jwt() ->> 'email');
begin
  perform private.require_mfa();

  select * into v_inv from public.family_invitations where id = p_invitation for update;
  if v_inv.id is null or v_email is null or v_inv.email <> v_email then
    raise exception 'invitation not found' using errcode = 'PT404';
  end if;
  if v_inv.accepted_at is not null or v_inv.declined_at is not null or v_inv.expires_at < now() then
    raise exception 'invitation is no longer valid' using errcode = '55000';
  end if;

  insert into public.family_members (family_id, user_id, role)
  values (v_inv.family_id, auth.uid(), v_inv.role)
  on conflict (family_id, user_id) do nothing;

  update public.family_invitations set accepted_at = now() where id = v_inv.id;

  perform private.audit(v_inv.family_id, 'member.joined', 'user', auth.uid(),
    jsonb_build_object('role', v_inv.role, 'invitation_id', v_inv.id));

  return v_inv.family_id;
end
$$;

create or replace function public.decline_invitation(p_invitation uuid) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.require_mfa();

  update public.family_invitations
    set declined_at = now()
    where id = p_invitation and email = lower(auth.jwt() ->> 'email')
      and accepted_at is null and declined_at is null;

  if not found then
    raise exception 'invitation not found' using errcode = 'PT404';
  end if;
end
$$;

create or replace function public.vault_share_key(p_key uuid, p_user uuid, p_wrapped bytea) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_key public.vault_keys;
begin
  perform private.require_mfa();
  select * into v_key from public.vault_keys where id = p_key;
  if v_key.id is null or not private.holds_key(p_key) then
    raise exception 'key not found' using errcode = 'PT404';
  end if;
  perform private.require_role(v_key.family_id, 'adult');
  if v_key.kind <> 'family' then
    raise exception 'personal keys cannot be shared' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.family_members
    where family_id = v_key.family_id and user_id = p_user and role in ('admin', 'adult')
  ) then
    raise exception 'the recipient must be an adult member' using errcode = '42501';
  end if;
  if not exists (select 1 from public.vault_identities where user_id = p_user) then
    raise exception 'the recipient has no vault identity yet' using errcode = '55000';
  end if;

  insert into public.vault_key_wraps (key_id, user_id, family_id, wrapped)
  values (p_key, p_user, v_key.family_id, p_wrapped);

  perform private.audit(v_key.family_id, 'vault.key_shared', 'vault_key', p_key, jsonb_build_object('user_id', p_user));
end
$$;

create or replace function public.vault_rotate_family_key(p_new_key_id uuid, p_family uuid, p_wraps jsonb, p_items jsonb) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_old public.vault_keys;
  v_new uuid;
  v_wrap jsonb;
  v_item jsonb;
  v_user uuid;
  v_updated int;
  v_items int;
begin
  perform private.require_role(p_family, 'admin');
  if jsonb_typeof(p_wraps) <> 'array' or jsonb_typeof(p_items) <> 'array' then
    raise exception 'wraps and items must be arrays' using errcode = '22023';
  end if;

  select * into v_old from public.vault_keys
  where family_id = p_family and kind = 'family' order by version desc limit 1 for update;
  if v_old.id is null or not private.holds_key(v_old.id) then
    raise exception 'key not found' using errcode = 'PT404';
  end if;

  insert into public.vault_keys (id, family_id, kind, version) values (p_new_key_id, p_family, 'family', v_old.version + 1)
  returning id into v_new;

  for v_wrap in select * from jsonb_array_elements(p_wraps) loop
    v_user := (v_wrap ->> 'user_id')::uuid;
    if not exists (
      select 1 from public.family_members
      where family_id = p_family and user_id = v_user and role in ('admin', 'adult')
    ) or not exists (select 1 from public.vault_identities where user_id = v_user) then
      raise exception 'every recipient must be an adult member with a vault identity' using errcode = '42501';
    end if;
    insert into public.vault_key_wraps (key_id, user_id, family_id, wrapped)
    values (v_new, v_user, p_family, decode(v_wrap ->> 'wrapped', 'base64'));
  end loop;

  if not exists (select 1 from public.vault_key_wraps where key_id = v_new and user_id = auth.uid()) then
    raise exception 'the admin must keep access' using errcode = '22023';
  end if;

  select count(*) into v_items from public.vault_items where key_id = v_old.id;
  if v_items <> jsonb_array_length(p_items) then
    raise exception 'every item of the old key must be re-wrapped' using errcode = '22023';
  end if;
  for v_item in select * from jsonb_array_elements(p_items) loop
    update public.vault_items
      set key_id = v_new, wrapped_item_key = decode(v_item ->> 'wrapped_item_key', 'base64')
      where id = (v_item ->> 'id')::uuid and key_id = v_old.id and family_id = p_family;
    get diagnostics v_updated = row_count;
    if v_updated <> 1 then
      raise exception 'unknown item in the list' using errcode = '22023';
    end if;
  end loop;

  delete from public.vault_keys where id = v_old.id;  -- its wraps cascade
  perform private.audit(p_family, 'vault.key_rotated', 'vault_key', v_new,
    jsonb_build_object('version', v_old.version + 1, 'items', v_items));
  return v_new;
end
$$;

create or replace function public.vault_key_holders(p_key uuid) returns setof uuid
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.require_mfa();
  if not private.holds_key(p_key) then
    raise exception 'key not found' using errcode = 'PT404';
  end if;
  return query select user_id from public.vault_key_wraps where key_id = p_key;
end
$$;
