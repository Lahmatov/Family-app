-- Declining an invitation needs the second factor and the invitee's own address.
begin;
select plan(5);

select tests.set_id('alice', tests.create_user('alice@example.com'));
select tests.set_id('nina',  tests.create_user('nina@example.com'));
select tests.set_id('eve',   tests.create_user('eve@example.com'));
select tests.set_id('fam', tests.create_family(tests.id('alice')));

select tests.login(tests.id('alice'));
select public.request_action(tests.id('fam'), 'invite_member', '{"email":"nina@example.com","role":"adult"}');
select tests.logout();
select tests.set_id('inv', (select id from public.family_invitations where family_id = tests.id('fam')));

select tests.login(tests.id('nina'), 'aal1');
select throws_ok($$ select public.decline_invitation(tests.id('inv')) $$, '28000', null, 'declining requires MFA');

select tests.login(tests.id('eve'));
select throws_ok($$ select public.decline_invitation(tests.id('inv')) $$, 'P0002', null,
  'someone else cannot decline the invitation');

select tests.login(tests.id('nina'));
select lives_ok($$ select public.decline_invitation(tests.id('inv')) $$, 'invitee declines with MFA');
select is((select count(*)::int from public.family_invitations), 0, 'declined invitation is no longer offered');
select throws_ok($$ select public.decline_invitation(tests.id('inv')) $$, 'P0002', null, 'cannot decline twice');

select * from finish();
rollback;
