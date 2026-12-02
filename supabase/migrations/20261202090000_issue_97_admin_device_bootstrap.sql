-- Issue #97: controlled break-glass bootstrap for the designated platform administrator.
-- This function is callable only with the DEV service_role credential from the
-- protected GitHub Environment workflow. It never grants access to browser users.

create or replace function public.bootstrap_approve_admin_device(
  p_device_id uuid,
  p_ticket_reference text,
  p_justification text,
  p_operator_audit_reference text,
  p_operator_login text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_target_user_id uuid;
  v_approved_sessions integer;
  v_audit_justification text;
begin
  if coalesce(auth.jwt() ->> 'role', '') <> 'service_role' then
    raise exception 'Privileged recovery operator required' using errcode = '42501';
  end if;

  if p_device_id is null
     or p_ticket_reference is null
     or length(btrim(p_ticket_reference)) not between 1 and 80
     or p_ticket_reference !~ '^[A-Za-z0-9#]'
     or p_ticket_reference ~ '[^A-Za-z0-9._/#-]'
     or p_operator_login is null
     or length(p_operator_login) not between 1 and 39
     or p_operator_login ~ '[^A-Za-z0-9-]'
     or p_operator_audit_reference is null
     or p_operator_audit_reference not like 'https://github.com/%/actions/runs/%'
     or right(p_operator_audit_reference, 1) !~ '[0-9]'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or p_operator_login !~ '^[A-Za-z0-9-]{1,39}$'
     or p_operator_audit_reference !~ '^https://github[.]com/.+/actions/runs/[0-9]+$'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or p_operator_audit_reference !~ '^https://github[.]com/.+/actions/runs/[0-9]+$'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or p_operator_login !~ '^[A-Za-z0-9-]{1,39}$'
     or p_operator_audit_reference !~ '^https://github[.]com/.+/actions/runs/[0-9]+$'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or p_operator_login !~ '^[A-Za-z0-9-]{1,39}$'
     or p_operator_audit_reference !~ '^https://github[.]com/.+/actions/runs/[0-9]+$'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or p_operator_audit_reference !~ '^https://github[.]com/.+/actions/runs/[0-9]+$'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';

     or p_operator_login !~ '^[A-Za-z0-9-]{1,39}$'
     or p_operator_audit_reference !~ '^https://github[.]com/.+/actions/runs/[0-9]+$'
     or nullif(btrim(p_justification), '') is null
     or length(p_justification) > 500 then
    raise exception 'Valid device, ticket, operator and justification are required'
      using errcode = '22023';
  end if;

  -- Serialize recovery attempts and prevent two operators bootstrapping in parallel.
  perform pg_advisory_xact_lock(9701, 97);

  -- Recovery is available only when no platform administrator currently has
  -- an approved, non-expired device session. It cannot be used as routine approval.
  if exists (
    select 1
      from public.platform_users pu
      join public.authorized_devices d on d.user_id = pu.user_id
      join public.device_sessions ds
        on ds.device_id = d.id and ds.user_id = d.user_id
      join auth.sessions s
        on s.id = ds.session_id and s.user_id = ds.user_id
     where pu.role = 'platform_admin'
       and d.status = 'approved'
       and ds.status = 'approved'
       and (s.not_after is null or s.not_after > now())
  ) then
    raise exception 'Bootstrap disabled: an authorized administrator session already exists'
      using errcode = '42501';
  end if;

  -- Only a pending device belonging to an existing platform_admin can be selected.
  select d.user_id
    into v_target_user_id
    from public.authorized_devices d
    join public.platform_users pu on pu.user_id = d.user_id
   where d.id = p_device_id
     and d.status = 'pending'
     and pu.role = 'platform_admin'
   for update of d;

  if v_target_user_id is null then
    raise exception 'Pending device for a platform administrator was not found'
      using errcode = 'P0002';
  end if;

  update public.authorized_devices
     set status = 'approved',
         approved_at = now(),
         approved_by = null,
         revoked_at = null,
         revoked_by = null
   where id = p_device_id
     and user_id = v_target_user_id
     and status = 'pending';

  update public.device_sessions ds
     set status = 'approved'
   where ds.device_id = p_device_id
     and ds.user_id = v_target_user_id
     and ds.status = 'pending'
     and exists (
       select 1
         from auth.sessions s
        where s.id = ds.session_id
          and s.user_id = ds.user_id
          and (s.not_after is null or s.not_after > now())
     );

  get diagnostics v_approved_sessions = row_count;
  if v_approved_sessions = 0 then
    raise exception 'No valid pending Auth session exists for this device'
      using errcode = 'P0002';
  end if;

  v_audit_justification := left(
    format(
      'Break-glass operator=%s; evidence=%s; reason=%s',
      p_operator_login,
      p_operator_audit_reference,
      btrim(p_justification)
    ),
    500
  );

  insert into public.administrative_audit_logs(
    actor_user_id,
    action,
    target_type,
    target_id,
    target_user_id,
    ticket_reference,
    justification,
    outcome
  )
  values (
    null,
    'device.bootstrap_approve',
    'device',
    p_device_id::text,
    v_target_user_id,
    p_ticket_reference,
    left(public.redact_audit_text(v_audit_justification), 500),
    'allowed'
  );
end;
$$;

revoke all on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.bootstrap_approve_admin_device(uuid, text, text, text, text)
  to service_role;

comment on function public.bootstrap_approve_admin_device(uuid, text, text, text, text) is
  'Issue #97: one controlled break-glass approval for a pending device owned by an existing platform_admin, callable only by protected DEV service_role workflow; records GitHub operator, ticket and run evidence.';
