// Store en memoria del mapa (Etapa 2): modo de click y puntos registrados.
// El selector queda preparado acá aunque solo se use desde la Etapa 4
// (origen de búsqueda) y la Etapa 6 (origen/destino de ruta).
import { useSyncExternalStore } from 'react'

export type ModoClick = 'ninguno' | 'origen-busqueda' | 'origen-ruta' | 'destino-ruta'
export type ModoPunto = Exclude<ModoClick, 'ninguno'>

export interface PuntoMapa {
  lat: number
  lon: number
}

/** Centro por defecto: zona de la seed (Resistencia, Chaco). */
export const CENTRO_MAPA: PuntoMapa = { lat: -27.449, lon: -58.9815 }
export const ZOOM_MAPA = 16

interface EstadoMapa {
  modo: ModoClick
  puntos: Record<ModoPunto, PuntoMapa | null>
}

let estado: EstadoMapa = {
  modo: 'ninguno',
  puntos: { 'origen-busqueda': null, 'origen-ruta': null, 'destino-ruta': null },
}
const listeners = new Set<() => void>()

function notificar(): void {
  listeners.forEach((l) => l())
}

export function setModoClick(modo: ModoClick): void {
  if (estado.modo === modo) return
  estado = { ...estado, modo }
  notificar()
}

/**
 * Registra el punto clickeado en el modo activo. En modo 'ninguno' el click
 * se ignora (el mapa no hace nada).
 */
export function registrarPunto(punto: PuntoMapa): void {
  const modo = estado.modo
  if (modo === 'ninguno') return
  const puntos: Record<ModoPunto, PuntoMapa | null> = { ...estado.puntos }
  puntos[modo] = punto
  estado = { ...estado, puntos }
  notificar()
}

export function fijarPunto(modo: ModoPunto, punto: PuntoMapa): void {
  estado = {
    ...estado,
    puntos: { ...estado.puntos, [modo]: punto },
  }
  notificar()
}

export function obtenerEstadoMapa(): EstadoMapa {
  return estado
}

export function useEstadoMapa(): EstadoMapa {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => {
        listeners.delete(cb)
      }
    },
    obtenerEstadoMapa,
    obtenerEstadoMapa,
  )
}
