import { useEffect, useRef } from 'react'
import toast from 'react-hot-toast'
import { contarPendientes, sincronizarCola } from '../lib/colaOffline'

/** Reintento mientras haya registros pendientes y la app esté a la vista */
const REINTENTO_MS = 60_000

/**
 * Avisa cuando se pierde/recupera la conexión y, al reconectar (o al abrir la
 * app con conexión), reenvía los registros de asistencia guardados sin red.
 */
export default function ConnectionWatcher() {
  const idRef = useRef<string | null>(null)

  useEffect(() => {
    async function sincronizar() {
      if (contarPendientes() === 0) return
      const n = await sincronizarCola()
      if (n > 0) {
        toast.success(
          n === 1
            ? 'Se sincronizó 1 registro guardado sin conexión.'
            : `Se sincronizaron ${n} registros guardados sin conexión.`
        )
      }
    }

    function offline() {
      idRef.current = toast.loading('Sin conexión. Tus registros se guardarán y se enviarán al reconectar.', {
        id: 'conexion',
      })
    }
    function online() {
      if (idRef.current) {
        toast.success('Conexión restablecida.', { id: 'conexion' })
        idRef.current = null
      }
      void sincronizar()
    }

    window.addEventListener('offline', offline)
    window.addEventListener('online', online)
    // Con WiFi sin internet el evento 'online' no avisa cuando vuelve el servicio:
    // se reintenta cada minuto y al regresar a la app.
    function reintentar() {
      if (document.visibilityState === 'visible') void sincronizar()
    }
    const intervalo = setInterval(reintentar, REINTENTO_MS)
    document.addEventListener('visibilitychange', reintentar)
    // Al abrir la app: si hay pendientes y hay red, sincronizar.
    if (navigator.onLine) void sincronizar()

    return () => {
      clearInterval(intervalo)
      document.removeEventListener('visibilitychange', reintentar)
      window.removeEventListener('offline', offline)
      window.removeEventListener('online', online)
    }
  }, [])

  return null
}
