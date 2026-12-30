// Datos guardados en el teléfono para poder registrar SIN internet:
//   • el horario completo del maestro (se descarga al entrar y al abrir la app)
//   • las marcas de hoy (qué entradas y salidas ya hizo, enviadas o pendientes)
import type { ClaseSalida, EstadoAsistencia, HorarioActivo, RegistroClase } from '../types'
import { horaActual, hoyISO, limite, supabase } from './supabase'

const CLAVE_HORARIO = 'asistenciadoc:horario-completo'
const CLAVE_MARCAS = 'asistenciadoc:marcas'

/** Ventana para firmar salida, en minutos antes/después del fin (igual que el servidor) */
const VENTANA_SALIDA_MIN = 30

function leer<T>(clave: string): T | null {
  try {
    const raw = localStorage.getItem(clave)
    return raw ? (JSON.parse(raw) as T) : null
  } catch {
    return null
  }
}

function guardar(clave: string, valor: unknown) {
  try {
    localStorage.setItem(clave, JSON.stringify(valor))
  } catch {
    /* memoria llena: se ignora */
  }
}

// ---------- Horario ----------------------------------------------------------

/** Descarga y guarda el horario. Devuelve false si no hubo internet de verdad. */
export async function descargarHorario(profesorId: string): Promise<boolean> {
  const { data, error } = await supabase
    .rpc('get_horario_completo', { p_profesor_id: profesorId })
    .abortSignal(limite())
  if (error) return false
  guardar(CLAVE_HORARIO, { profesorId, horarios: data ?? [] })
  return true
}

/** Horario guardado de este maestro (null si nunca se ha descargado) */
function horarioGuardado(profesorId: string): HorarioActivo[] | null {
  const cache = leer<{ profesorId: string; horarios: HorarioActivo[] }>(CLAVE_HORARIO)
  return cache?.profesorId === profesorId ? cache.horarios : null
}

export function hayHorarioGuardado(profesorId: string): boolean {
  return horarioGuardado(profesorId) !== null
}

function clasesDeHoy(profesorId: string): HorarioActivo[] {
  const dia = new Date().getDay() || 7 // ISO: 1=Lunes … 7=Domingo
  return (horarioGuardado(profesorId) ?? [])
    .filter((h) => h.dia_semana === dia)
    .sort((a, b) => a.hora_inicio.localeCompare(b.hora_inicio))
}

/** Clase en curso ahora */
export function claseActivaGuardada(profesorId: string): HorarioActivo | null {
  const ahora = horaActual()
  return (
    clasesDeHoy(profesorId).find((h) => ahora >= h.hora_inicio && ahora < h.hora_fin) ?? null
  )
}

/** Clase de hoy en curso o la siguiente */
export function proximaClaseGuardada(profesorId: string): HorarioActivo | null {
  const ahora = horaActual()
  return clasesDeHoy(profesorId).find((h) => h.hora_fin > ahora) ?? null
}

const aMinutos = (hora: string) => {
  const [h, m] = hora.split(':').map(Number)
  return h * 60 + (m ?? 0)
}

/** Clase cuya salida se puede firmar ahora; requiere haber marcado la entrada */
export function claseParaSalidaGuardada(profesorId: string): ClaseSalida | null {
  const ahora = aMinutos(horaActual())
  const h = clasesDeHoy(profesorId).find(
    (c) =>
      Math.abs(ahora - aMinutos(c.hora_fin)) < VENTANA_SALIDA_MIN &&
      marcaDeHoy(c.horario_id, 'entrada')
  )
  if (!h) return null
  return {
    horario_id: h.horario_id,
    materia_nombre: h.materia_nombre,
    aula_nombre: h.aula_nombre,
    hora_inicio: h.hora_inicio,
    hora_fin: h.hora_fin,
    hora_salida: marcaDeHoy(h.horario_id, 'salida')?.momento ?? null,
  }
}

// ---------- Marcas de hoy ----------------------------------------------------

interface Marca {
  horario_id: string
  fecha: string
  tipo: 'entrada' | 'salida'
  momento: string
  estado?: EstadoAsistencia
}

function marcasDeHoy(): Marca[] {
  const hoy = hoyISO()
  return (leer<Marca[]>(CLAVE_MARCAS) ?? []).filter((m) => m.fecha === hoy)
}

function marcaDeHoy(horarioId: string, tipo: Marca['tipo']): Marca | undefined {
  return marcasDeHoy().find((m) => m.horario_id === horarioId && m.tipo === tipo)
}

export function anotarMarca(marca: Omit<Marca, 'fecha'>) {
  const otras = marcasDeHoy().filter(
    (m) => !(m.horario_id === marca.horario_id && m.tipo === marca.tipo)
  )
  guardar(CLAVE_MARCAS, [...otras, { ...marca, fecha: hoyISO() }])
}

/** Olvida una marca que el servidor no aceptó, para poder repetirla */
export function borrarMarca(horarioId: string, tipo: Marca['tipo']) {
  guardar(
    CLAVE_MARCAS,
    marcasDeHoy().filter((m) => !(m.horario_id === horarioId && m.tipo === tipo))
  )
}

/** Registro de entrada de hoy según el teléfono */
export function registroGuardado(horarioId: string): RegistroClase | null {
  const m = marcaDeHoy(horarioId, 'entrada')
  return m ? { id: 'local', estado: m.estado ?? 'presente', hora_registro: m.momento } : null
}
