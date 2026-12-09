-- An invitation names a family and a role, so the invitee sees or declines it only after the second
-- factor, like every other family data (accepting already required it). The app asks for MFA first.

drop policy family_invitations_select on public.family_invitations;
create policy family_invitations_select on public.family_invitations for select to authenticated
  using (
    private.has_role(family_id, 'admin')
    or (private.mfa_ok() and email = lower(auth.jwt() ->> 'email')
        and accepted_at is null and declined_at is null and expires_at > now())
  );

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
    raise exception 'invitation not found' using errcode = 'P0002';
  end if;
end
$$;
