// Store en memoria de los conductores simulados (Etapa 2).
// Un solo store concentra la lista, el intervalo del heartbeat y la pausa
// global. NO hay timers por conductor: el hook useHeartbeat recorre esta
// lista cada segundo, así que dar de baja un conductor no deja nada huérfano.
import { useSyncExternalStore } from 'react'
import { actualizarEstadoOperativo, actualizarUbicacion } from '@/api/endpoints'
import { ApiError, esApiError } from '@/api/problem'
import type { CuerpoJson, OpEstadoOperativo } from '@/api/types'

type EstadoOperativoBody = CuerpoJson<OpEstadoOperativo>

export interface ErrorConductor {
  /** Status HTTP del intento fallido (0 = sin respuesta). */
  status: number
  /** `code` del problem+json tal cual llega (puede ser undefined). */
  code?: string
  /** Explicación del problema (o mensaje del aviso/fallo de red). */
  detail: string
  /** Segundos de Retry-After, si el servidor lo envió. */
  retryAfter: number | null
}

export interface ConductorSimulado {
  id: string
  lat: number
  lon: number
  /** Pausa individual (Pausar/Reanudar por conductor). */
  pausado: boolean
  /** Inicio de la pausa efectiva (individual o global), si corresponde. */
  pausaActivaDesde: number | null
  /** Tiempo acumulado en pausa, excluido del contador sin respuesta. */
  tiempoPausadoMs: number
  /** true mientras hay un PUT en vuelo (evita envíos solapados). */
  enVuelo: boolean
  /** Epoch ms del próximo envío programado. */
  proximoEnvio: number
  /** Epoch ms del alta: base del badge "vencido" si nunca respondió. */
  creadoEn: number
  /** Status HTTP del último intento (200, 201, 4xx, 5xx…). */
  ultimoStatus: number | null
  /** Epoch ms de la última respuesta exitosa. */
  ultimoExitoEn: number | null
  /** `expira_en` de la última respuesta exitosa (contrato). */
  expiraEn: string | null
  /** Último error, si el último intento falló. */
  ultimoError: ErrorConductor | null
  estadoOperativo: Pick<EstadoOperativoBody, 'connected' | 'available'>
  actualizandoEstadoOperativo: boolean
  statusEstadoOperativo: number | null
  errorEstadoOperativo: ApiError | null
}

export interface EstadoConductores {
  conductores: ConductorSimulado[]
  /** Cadencia del heartbeat en ms (default 10 s < TTL 30 s del backend). */
  intervaloMs: number
  /** Pausa global: ningún conductor envía mientras esté activa. */
  pausaGlobal: boolean
}

const INTERVALO_DEFAULT_MS = 10_000
const INTERVALO_MIN_MS = 1_000
const INTERVALO_MAX_MS = 29_000 // siempre menor al TTL de 30 s

let estado: EstadoConductores = {
  conductores: [],
  intervaloMs: INTERVALO_DEFAULT_MS,
  pausaGlobal: false,
}
const listeners = new Set<() => void>()

function notificar(): void {
  listeners.forEach((l) => l())
}

function existe(id: string): boolean {
  return estado.conductores.some((c) => c.id === id)
}

function reemplazar(id: string, cambios: Partial<ConductorSimulado>): void {
  estado = {
    ...estado,
    conductores: estado.conductores.map((c) => (c.id === id ? { ...c, ...cambios } : c)),
  }
  notificar()
}

export function agregarConductor(id: string, lat: number, lon: number): void {
  const ahora = Date.now()
  estado = {
    ...estado,
    conductores: [
      ...estado.conductores,
      {
        id,
        lat,
        lon,
        pausado: false,
        pausaActivaDesde: estado.pausaGlobal ? ahora : null,
        tiempoPausadoMs: 0,
        enVuelo: false,
        // El primer envío ocurre en el próximo tick (≤1 s) para ver estado rápido.
        proximoEnvio: ahora,
        creadoEn: ahora,
        ultimoStatus: null,
        ultimoExitoEn: null,
        expiraEn: null,
        ultimoError: null,
        estadoOperativo: { connected: false, available: false },
        actualizandoEstadoOperativo: false,
        statusEstadoOperativo: null,
        errorEstadoOperativo: null,
      },
    ],
  }
  notificar()
}

export function quitarConductor(id: string): void {
  // Si hay un PUT en vuelo, la respuesta se descarta (existe() = false).
  estado = { ...estado, conductores: estado.conductores.filter((c) => c.id !== id) }
  notificar()
}

/** Mueve el marcador; si el heartbeat del conductor está activo, envía ya. */
export function moverConductor(id: string, lat: number, lon: number): void {
  const c = estado.conductores.find((x) => x.id === id)
  if (!c) return
  reemplazar(id, { lat, lon })
  if (!c.pausado && !estado.pausaGlobal) {
    void enviarUbicacion(id)
  }
}

export function alternarPausa(id: string): void {
  const c = estado.conductores.find((x) => x.id === id)
  if (!c) return
  const pausado = !c.pausado
  const ahora = Date.now()
  const pausaActiva = pausado || estado.pausaGlobal
  const pausaEstabaActiva = c.pausado || estado.pausaGlobal
  reemplazar(id, {
    pausado,
    pausaActivaDesde: !pausaEstabaActiva && pausaActiva
      ? ahora
      : pausaEstabaActiva && !pausaActiva
        ? null
        : c.pausaActivaDesde,
    tiempoPausadoMs: pausaEstabaActiva && !pausaActiva
      ? c.tiempoPausadoMs + ahora - (c.pausaActivaDesde ?? ahora)
      : c.tiempoPausadoMs,
  })
}

export function alternarPausaGlobal(): void {
  const ahora = Date.now()
  const pausaGlobal = !estado.pausaGlobal
  estado = {
    ...estado,
    pausaGlobal,
    conductores: estado.conductores.map((c) => {
      const pausaEstabaActiva = c.pausado || estado.pausaGlobal
      const pausaActiva = c.pausado || pausaGlobal
      if (!pausaEstabaActiva && pausaActiva) {
        return { ...c, pausaActivaDesde: ahora }
      }
      if (pausaEstabaActiva && !pausaActiva) {
        return {
          ...c,
          pausaActivaDesde: null,
          tiempoPausadoMs:
            c.tiempoPausadoMs + ahora - (c.pausaActivaDesde ?? ahora),
        }
      }
      return c
    }),
  }
  notificar()
}

/** Actualiza el estado operativo completo; los fallos problem+json quedan visibles en la tarjeta. */
export async function cambiarEstadoOperativo(
  id: string,
  cambios: Pick<EstadoOperativoBody, 'connected' | 'available'>,
): Promise<void> {
  const c = estado.conductores.find((x) => x.id === id)
  if (!c || c.actualizandoEstadoOperativo) return
  reemplazar(id, {
    actualizandoEstadoOperativo: true,
    errorEstadoOperativo: null,
  })
  try {
    const respuesta = await actualizarEstadoOperativo(id, cambios)
    if (!existe(id)) return
    reemplazar(id, {
      actualizandoEstadoOperativo: false,
      statusEstadoOperativo: respuesta.status,
      estadoOperativo: respuesta.cuerpo
        ? {
            connected: respuesta.cuerpo.connected,
            available: respuesta.cuerpo.available,
          }
        : cambios,
      errorEstadoOperativo: null,
    })
  } catch (e) {
    if (!existe(id)) return
    const error = esApiError(e)
      ? e
      : new ApiError({ status: 0, message: e instanceof Error ? e.message : String(e) })
    reemplazar(id, {
      actualizandoEstadoOperativo: false,
      statusEstadoOperativo: error.status,
      errorEstadoOperativo: error,
    })
  }
}

/** Cadencia en segundos, siempre1..29 (menor al TTL de 30 s). */
export function setIntervaloSegundos(segundos: number): void {
  const ms = Math.min(INTERVALO_MAX_MS, Math.max(INTERVALO_MIN_MS, Math.round(segundos) * 1000))
  if (ms === estado.intervaloMs) return
  estado = { ...estado, intervaloMs: ms }
  notificar()
}

/**
 * Envía PUT /api/v1/conductores/{id}/ubicacion con la posición actual del
 * store. Reserva el turno antes de salir (enVuelo) para evitar solapes y
 * reprograma el próximo envío; en 429/503 respeta Retry-After si es mayor
 * que el intervalo.
 */
export async function enviarUbicacion(id: string): Promise<void> {
  const c = estado.conductores.find((x) => x.id === id)
  if (!c || c.enVuelo) return

  const intervalo = estado.intervaloMs
  reemplazar(id, { enVuelo: true, proximoEnvio: Date.now() + intervalo })

  try {
    const r = await actualizarUbicacion(id, {
      latitud: c.lat,
      longitud: c.lon,
      timestamp_ubicacion: new Date().toISOString(),
    })
    if (!existe(id)) return // se dio de baja mientras estaba en vuelo
    reemplazar(id, {
      enVuelo: false,
      ultimoStatus: r.status, // 200 (reemplazo) o 201 (primer registro)
      ultimoExitoEn: Date.now(),
      expiraEn: r.cuerpo?.expira_en ?? null,
      ultimoError: null,
    })
  } catch (e) {
    if (!existe(id)) return
    const err = esApiError(e)
      ? e
      : new ApiError({ status: 0, message: e instanceof Error ? e.message : String(e) })
    const esperaRetry =
      (err.status === 429 || err.status === 503) && err.retryAfter !== null
        ? err.retryAfter * 1000
        : 0
    reemplazar(id, {
      enVuelo: false,
      ultimoStatus: err.status,
      ultimoError: {
        status: err.status,
        code: err.code,
        detail: err.message,
        retryAfter: err.retryAfter,
      },
      // No insistir antes de Retry-After (ni antes del intervalo normal).
      proximoEnvio: Date.now() + Math.max(intervalo, esperaRetry),
    })
  }
}

export function obtenerEstadoConductores(): EstadoConductores {
  return estado
}

export function useEstadoConductores(): EstadoConductores {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => {
        listeners.delete(cb)
      }
    },
    obtenerEstadoConductores,
    obtenerEstadoConductores,
  )
}
