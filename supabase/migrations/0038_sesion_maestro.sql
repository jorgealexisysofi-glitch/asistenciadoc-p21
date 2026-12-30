-- ============================================================================
-- Migración: sesión segura del maestro (PASO 1 de 2)
--
-- Antes, registrar_asistencia aceptaba cualquier p_profesor_id sin comprobar
-- quién llamaba: bastaba conocer un id para registrar por otra persona. Ahora
-- el login por NIP entrega un token secreto y el servidor obtiene de él al
-- maestro. En la base solo se guarda el hash del token.
--
-- Este paso SOLO AGREGA: la app publicada sigue funcionando igual.
-- Orden: 1) ejecutar este archivo  2) publicar la app nueva y probarla
--        3) ejecutar 0039_cerrar_registro_sin_sesion.sql
--
-- Ejecutar en: Supabase Dashboard → SQL Editor → New query → Run. Idempotente.
-- ============================================================================

create table if not exists public.sesiones_maestro (
  token_hash  text primary key,
  profesor_id uuid not null references public.profesores (id) on delete cascade,
  creado_en   timestamptz not null default now(),
  expira_en   timestamptz not null default now() + interval '180 days'
);
create index if not exists idx_sesiones_maestro_profesor
  on public.sesiones_maestro (profesor_id);

-- Sin políticas: solo se accede desde las funciones SECURITY DEFINER.
alter table public.sesiones_maestro enable row level security;
revoke all on public.sesiones_maestro from public, anon, authenticated;

-- ============================================================================
-- Funciones internas (prefijo _): NO se pueden llamar desde la API
-- ============================================================================

create or replace function public._hash_token(p_token text)
returns text language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(p_token, 'UTF8')), 'hex');
$$;

create or replace function public._crear_sesion_maestro(p_profesor_id uuid)
returns text
language plpgsql security definer set search_path = public as $$
declare
  -- Dos UUID v4 = 244 bits aleatorios
  v_token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  delete from public.sesiones_maestro s where s.expira_en < now();
  insert into public.sesiones_maestro (token_hash, profesor_id)
  values (public._hash_token(v_token), p_profesor_id);
  return v_token;
end; $$;

-- Maestro dueño del token; sin token, el vinculado a la cuenta de Supabase Auth
-- (administradores que también dan clase). Error PT401 si no hay sesión válida.
create or replace function public._profesor_de_sesion(p_token text)
returns uuid
language plpgsql stable security definer set search_path = public as $$
declare
  v_id uuid;
begin
  if p_token is not null then
    select p.id into v_id
      from public.sesiones_maestro s
      join public.profesores p on p.id = s.profesor_id and p.activo
     where s.token_hash = public._hash_token(p_token)
       and s.expira_en > now();
  else
    select p.id into v_id
      from public.profesores p
     where p.user_id = auth.uid() and p.activo;
  end if;

  if v_id is null then
    raise exception 'Tu sesión venció. Vuelve a entrar con tu NIP.' using errcode = 'PT401';
  end if;
  return v_id;
end; $$;

-- Hora real del registro: now() en línea, o la del teléfono si fue sin conexión.
create or replace function public._momento_valido(p_momento timestamptz)
returns timestamptz
language plpgsql stable set search_path = public as $$
begin
  if p_momento is null then
    return now();
  end if;
  if p_momento > now() + interval '5 minutes' then
    raise exception 'La hora del teléfono está adelantada. Corrígela e intenta de nuevo.';
  end if;
  if p_momento < now() - interval '7 days' then
    raise exception 'El registro sin conexión tiene más de 7 días.';
  end if;
  return least(p_momento, now());
end; $$;

create or replace function public._registrar_entrada(
  p_profesor_id uuid, p_horario_id uuid, p_metodo text, p_beacon text,
  p_lat float8, p_lon float8, p_momento timestamptz
)
returns table (
  id uuid, fecha date, hora_registro timestamptz, estado text, metodo_deteccion text
)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_momento timestamptz := public._momento_valido(p_momento);
  v_local   timestamp := v_momento at time zone 'America/Mexico_City';
  v_fecha   date := v_local::date;
  v_h       public.horarios%rowtype;
begin
  select h.* into v_h
    from public.horarios h
   where h.id = p_horario_id and h.profesor_id = p_profesor_id and h.activo;
  if not found then
    raise exception 'Esta clase no está en tu horario.';
  end if;

  -- 5 min de margen por diferencias entre el reloj del teléfono y el servidor.
  if v_h.dia_semana <> extract(isodow from v_fecha)::int
     or v_local < v_fecha + v_h.hora_inicio - interval '5 minutes'
     or v_local > v_fecha + v_h.hora_fin + interval '5 minutes' then
    raise exception 'Esta clase no está en curso.';
  end if;

  -- 12 min de tolerancia: debe coincidir con TOLERANCIA_MIN (src/lib/asistencia.ts).
  -- El aula se toma del horario, no de lo que mande el teléfono.
  insert into public.registros_asistencia
        (horario_id, profesor_id, aula_id, fecha, hora_registro, metodo_deteccion,
         beacon_detectado, estado, latitud, longitud)
  values (v_h.id, p_profesor_id, v_h.aula_id, v_fecha, v_momento, p_metodo, p_beacon,
         case when v_local <= v_fecha + v_h.hora_inicio + interval '12 minutes'
              then 'presente' else 'tarde' end,
         p_lat, p_lon)
  on conflict (horario_id, fecha) do nothing;

  -- Si ya existía (doble registro / reintento) se devuelve sin modificar.
  return query
    select ra.id, ra.fecha, ra.hora_registro, ra.estado, ra.metodo_deteccion
      from public.registros_asistencia ra
     where ra.horario_id = v_h.id and ra.fecha = v_fecha;
end; $$;

-- Supabase concede EXECUTE a anon/authenticated por defecto: hay que quitarlo
-- a cada rol; revocar solo a PUBLIC no basta.
revoke execute on function public._hash_token(text) from public, anon, authenticated;
revoke execute on function public._crear_sesion_maestro(uuid) from public, anon, authenticated;
revoke execute on function public._profesor_de_sesion(text) from public, anon, authenticated;
revoke execute on function public._momento_valido(timestamptz) from public, anon, authenticated;
revoke execute on function
  public._registrar_entrada(uuid, uuid, text, text, float8, float8, timestamptz)
  from public, anon, authenticated;

-- ============================================================================
-- Funciones que usa la app
-- ============================================================================

-- Login: igual que verificar_nip, pero además entrega el token de la sesión.
create or replace function public.iniciar_sesion_maestro(p_numero_empleado text, p_nip text)
returns table (
  id uuid, nombre text, apellidos text, admin boolean, nip_temporal boolean, token text
)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_p public.profesores%rowtype;
begin
  select p.* into v_p
    from public.profesores p
   where p.numero_empleado = p_numero_empleado and p.nip = p_nip and p.activo;
  if not found then
    return;  -- sin filas = credenciales incorrectas
  end if;
  return query
    select v_p.id, v_p.nombre, v_p.apellidos, v_p.admin, v_p.nip_temporal,
           public._crear_sesion_maestro(v_p.id);
end; $$;

create or replace function public.cerrar_sesion_maestro(p_token text)
returns void language sql security definer set search_path = public as $$
  delete from public.sesiones_maestro where token_hash = public._hash_token(p_token);
$$;

-- Cambiar o resetear el NIP cierra todas las sesiones abiertas con el anterior.
create or replace function public._cerrar_sesiones_por_nip()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.sesiones_maestro where profesor_id = new.id;
  return new;
end; $$;
revoke execute on function public._cerrar_sesiones_por_nip() from public, anon, authenticated;

drop trigger if exists trg_cerrar_sesiones_por_nip on public.profesores;
create trigger trg_cerrar_sesiones_por_nip
  after update of nip on public.profesores
  for each row execute function public._cerrar_sesiones_por_nip();

-- Devuelve el token nuevo, o null si el NIP actual es incorrecto.
create or replace function public.cambiar_nip_maestro(
  p_token text, p_nip_actual text, p_nip_nuevo text
)
returns text
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := public._profesor_de_sesion(p_token);
begin
  if p_nip_nuevo is null or p_nip_nuevo !~ '^[0-9]{4}$' then
    raise exception 'El NIP debe tener 4 dígitos.';
  end if;
  update public.profesores
     set nip = p_nip_nuevo, nip_temporal = false
   where id = v_id and nip = p_nip_actual;
  if not found then
    return null;
  end if;
  return public._crear_sesion_maestro(v_id);
end; $$;

create or replace function public.registrar_asistencia_maestro(
  p_token text, p_horario_id uuid, p_metodo text, p_beacon text,
  p_lat float8 default null, p_lon float8 default null,
  p_momento timestamptz default null
)
returns table (
  id uuid, fecha date, hora_registro timestamptz, estado text, metodo_deteccion text
)
language plpgsql security definer set search_path = public as $$
declare
  v_profesor uuid := public._profesor_de_sesion(p_token);
begin
  if p_metodo is null or p_metodo not in ('wifi', 'bluetooth')
     or coalesce(p_beacon, '') = '' then
    raise exception 'Falta detectar la señal del aula.';
  end if;
  return query select * from public._registrar_entrada(
    v_profesor, p_horario_id, p_metodo, p_beacon, p_lat, p_lon, p_momento);
end; $$;

-- Punto de control (/checador): se identifica con número + NIP en cada registro.
create or replace function public.registrar_asistencia_kiosco(
  p_numero_empleado text, p_nip text, p_horario_id uuid
)
returns table (
  id uuid, fecha date, hora_registro timestamptz, estado text, metodo_deteccion text
)
language plpgsql security definer set search_path = public as $$
declare
  v_profesor uuid;
begin
  select p.id into v_profesor
    from public.profesores p
   where p.numero_empleado = p_numero_empleado and p.nip = p_nip and p.activo;
  if v_profesor is null then
    raise exception 'Código o NIP incorrecto';
  end if;
  return query select * from public._registrar_entrada(
    v_profesor, p_horario_id, 'kiosco', null, null, null, null);
end; $$;

create or replace function public.registrar_salida_maestro(
  p_token text, p_horario_id uuid, p_momento timestamptz default null
)
returns table (hora_salida timestamptz)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_profesor uuid := public._profesor_de_sesion(p_token);
  v_momento  timestamptz := public._momento_valido(p_momento);
  v_local    timestamp := v_momento at time zone 'America/Mexico_City';
  v_fecha    date := v_local::date;
  v_fin      time;
begin
  select h.hora_fin into v_fin
    from public.horarios h
   where h.id = p_horario_id and h.profesor_id = v_profesor and h.activo;
  if not found then
    raise exception 'Esta clase no está en tu horario.';
  end if;

  if v_local < v_fecha + v_fin - interval '30 minutes'
     or v_local > v_fecha + v_fin + interval '30 minutes' then
    raise exception 'Fuera de la ventana para firmar salida';
  end if;

  return query
    update public.registros_asistencia ra
       set hora_salida = coalesce(ra.hora_salida, v_momento)
     where ra.horario_id = p_horario_id
       and ra.fecha = v_fecha
       and ra.profesor_id = v_profesor
    returning ra.hora_salida;
  if not found then
    raise exception 'Primero debes firmar tu entrada';
  end if;
end; $$;

grant execute on function public.iniciar_sesion_maestro(text, text) to anon, authenticated;
grant execute on function public.cerrar_sesion_maestro(text) to anon, authenticated;
grant execute on function public.cambiar_nip_maestro(text, text, text) to anon, authenticated;
grant execute on function
  public.registrar_asistencia_maestro(text, uuid, text, text, float8, float8, timestamptz)
  to anon, authenticated;
grant execute on function public.registrar_asistencia_kiosco(text, text, uuid)
  to anon, authenticated;
grant execute on function public.registrar_salida_maestro(text, uuid, timestamptz)
  to anon, authenticated;

notify pgrst, 'reload schema';
