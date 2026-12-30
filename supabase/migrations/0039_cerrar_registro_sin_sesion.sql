-- ============================================================================
-- Migración: cerrar el registro sin sesión (PASO 2 de 2)
--
-- ⚠️  Ejecutar SOLO cuando la app nueva ya esté publicada y probada (requiere
-- 0038). Desde aquí, las versiones viejas de la app ya no pueden registrar: lo
-- guardan como pendiente y se envía al actualizarse y volver a entrar.
--
-- Para revertir en una emergencia:
--   grant execute on function public.registrar_asistencia(uuid, uuid, uuid, text,
--     text, float8, float8, timestamptz) to anon, authenticated;
--   grant execute on function public.registrar_salida(uuid, uuid, date, timestamptz)
--     to anon, authenticated;
--
-- Ejecutar en: Supabase Dashboard → SQL Editor → New query → Run. Idempotente.
-- ============================================================================

do $$
declare
  f regprocedure;
begin
  if to_regprocedure('public.registrar_salida_maestro(text, uuid, timestamptz)') is null then
    raise exception 'Primero ejecuta 0038_sesion_maestro.sql';
  end if;
  -- Todas las firmas que existan (pueden quedar versiones antiguas).
  for f in
    select p.oid::regprocedure from pg_proc p
     where p.pronamespace = 'public'::regnamespace
       and p.proname in ('registrar_asistencia', 'registrar_salida')
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
  end loop;
end $$;

-- Permitía a una cuenta de Supabase Auth insertar registros propios con
-- cualquier hora y estado, sin pasar por las validaciones. La app no la usa.
drop policy if exists registros_insert_propios on public.registros_asistencia;

notify pgrst, 'reload schema';
