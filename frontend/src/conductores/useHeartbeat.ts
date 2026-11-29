// Heartbeat de ubicación (RF-4.1 / RF-4.3): un ÚNICO intervalo de 1 s que
// recorre los conductores del store y envía los que estén activos y con el
// turno vencido. No hay timers por conductor: al desmontar se limpia este
// intervalo y al dar de baja un conductor simplemente deja de aparecer en
// el recorrido (nada queda huérfano).
import { useEffect, useState } from 'react'
import { enviarUbicacion, obtenerEstadoConductores } from './conductoresStore'

const TICK_MS = 1000

/**
 * Corre el scheduler del heartbeat y devuelve el reloj del cliente (epoch ms)
 * refrescado cada segundo, para que la UI calcule el badge "vencido".
 * Debe montarse una sola vez (en el panel de conductores).
 */
export function useHeartbeat(): number {
  const [ahora, setAhora] = useState(() => Date.now())

  useEffect(() => {
    const timer = window.setInterval(() => {
      const t = Date.now()
      setAhora(t)

      // Estado fresco del store: el closure del efecto nunca se queda viejo.
      const { conductores, pausaGlobal } = obtenerEstadoConductores()
      if (pausaGlobal) return
      for (const c of conductores) {
        if (!c.pausado && !c.enVuelo && t >= c.proximoEnvio) {
          void enviarUbicacion(c.id)
        }
      }
    }, TICK_MS)

    return () => {
      window.clearInterval(timer)
    }
  }, [])

  return ahora
}
