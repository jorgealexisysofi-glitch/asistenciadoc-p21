// Sesión del maestro (login por NIP) guardada en el dispositivo.
import type { SesionProfesor } from '../types'

const SESION_KEY = 'asistenciadoc:sesion'

export function leerSesionLocal(): SesionProfesor | null {
  try {
    const raw = localStorage.getItem(SESION_KEY)
    return raw ? (JSON.parse(raw) as SesionProfesor) : null
  } catch {
    return null
  }
}

export function guardarSesionLocal(sesion: SesionProfesor) {
  localStorage.setItem(SESION_KEY, JSON.stringify(sesion))
}

export function borrarSesionLocal() {
  localStorage.removeItem(SESION_KEY)
}

/** Token que identifica al maestro ante el servidor (null si entró con Supabase Auth) */
export function tokenSesion(): string | null {
  return leerSesionLocal()?.token ?? null
}

/** El servidor no reconoce la sesión: hay que volver a entrar con el NIP */
export function esSesionInvalida(error: { code?: string }): boolean {
  return error.code === 'PT401'
}

/** El servidor recibió el registro y lo rechazó (reintentar no lo arregla) */
export function esRechazo(error: { code?: string }): boolean {
  return error.code === 'P0001'
}
