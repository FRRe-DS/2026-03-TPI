// Mensajes de error del heartbeat, guiados SIEMPRE por el status HTTP
// (nunca por valores exactos de `code`; el `code` se muestra aparte, crudo).
export function mensajeParaStatus(status: number, detail: string): string {
  switch (status) {
    case 401:
    case 403:
      return 'token ausente, vencido o sin permisos'
    case 404:
      return 'el conductor no está sincronizado con M3'
    case 409:
      return 'timestamp anterior a la ubicación vigente'
    default:
      // 429/503/otros: se muestra el detail del problema (y Retry-After aparte).
      return detail !== '' ? detail : `HTTP ${status}`
  }
}
