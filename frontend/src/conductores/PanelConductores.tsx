// Panel de conductores simulados (Etapa 2): alta/baja, heartbeat con
// pausa individual y global, y estado del último envío por conductor.
// El reloj (para el badge "vencido") lo aporta useHeartbeat.
import { useState, type FormEvent } from 'react'
import { v5 as uuidv5 } from 'uuid'
import { CENTRO_MAPA } from '@/mapa/mapaStore'
import { claseBadge } from '@/ui/VistaProblema'
import {
  agregarConductor,
  alternarPausa,
  alternarPausaGlobal,
  quitarConductor,
  setIntervaloSegundos,
  useEstadoConductores,
  type ConductorSimulado,
} from './conductoresStore'
import { mensajeParaStatus } from './mensajesError'
import { useHeartbeat } from './useHeartbeat'

// Mismo cálculo que app/seed.py: uuid5(NAMESPACE_URL, "tpi-m4-seed-conductor-{n}").
// NAMESPACE_URL de la RFC 4122 (igual que uuid.NAMESPACE_URL de Python).
const NAMESPACE_URL = '6ba7b811-9dad-11d1-80b4-00c04fd430c8'
const CANTIDAD_SEED = 50

function uuidSeed(n: number): string {
  return uuidv5(`tpi-m4-seed-conductor-${n}`, NAMESPACE_URL)
}

/** Próximo UUID de la seed que no esté en uso (o uno aleatorio si se usaron todos). */
function siguienteSeed(idsExistentes: string[]): string {
  for (let n = 1; n <= CANTIDAD_SEED; n++) {
    const id = uuidSeed(n)
    if (!idsExistentes.includes(id)) return id
  }
  return crypto.randomUUID()
}

function TarjetaConductor({ c, ahora }: { c: ConductorSimulado; ahora: number }) {
  // Badge "vencido": 30 s (reloj del cliente) sin respuesta exitosa.
  const ref = c.ultimoExitoEn ?? c.creadoEn
  const vencido = ahora - ref > 30_000
  const segsDesdeRef = Math.max(0, Math.round((ahora - ref) / 1000))

  return (
    <article className="conductor-tarjeta">
      <div className="conductor-cabecera">
        <code className="conductor-id">{c.id}</code>
        <span className={`badge ${c.pausado ? 'badge-info' : 'badge-ok'}`}>
          {c.pausado ? 'pausado' : 'latiendo'}
        </span>
        {vencido && <span className="badge badge-error">vencido</span>}
        <span className="conductor-acciones">
          <button type="button" onClick={() => alternarPausa(c.id)}>
            {c.pausado ? 'Reanudar' : 'Pausar'}
          </button>
          <button type="button" className="btn-peligro" onClick={() => quitarConductor(c.id)}>
            Dar de baja
          </button>
        </span>
      </div>

      <p className="nota">
        Posición: <code>{c.lat.toFixed(5)}</code>, <code>{c.lon.toFixed(5)}</code>
        {c.enVuelo ? ' · envío en curso…' : ''}
      </p>

      <ul className="conductor-estado">
        <li>
          Último envío:{' '}
          {c.ultimoStatus === null ? (
            <span className="nota">sin intentos todavía</span>
          ) : (
            <>
              <span className={`badge ${claseBadge(c.ultimoStatus)}`}>{c.ultimoStatus}</span>{' '}
              <span className="nota">
                {c.ultimoError !== null
                  ? mensajeParaStatus(c.ultimoStatus, c.ultimoError.detail)
                  : 'respuesta exitosa'}
              </span>
            </>
          )}
        </li>
        <li>
          <span className="nota">code:</span>{' '}
          {c.ultimoError?.code !== undefined ? (
            <code className="codigo">{c.ultimoError.code}</code>
          ) : (
            <span className="nota">—</span>
          )}
        </li>
        <li>
          <span className="nota">expira_en:</span>{' '}
          {c.expiraEn !== null ? (
            <code>{c.expiraEn}</code>
          ) : (
            <span className="nota">—</span>
          )}
        </li>
        <li>
          <span className="nota">sin respuesta exitosa desde:</span> {segsDesdeRef} s
          {c.ultimoError?.retryAfter !== null && c.ultimoError?.retryAfter !== undefined && (
            <span className="nota"> · Retry-After: {c.ultimoError.retryAfter} s</span>
          )}
        </li>
      </ul>
    </article>
  )
}

export function PanelConductores() {
  // Un solo hook para todo el panel: trae el reloj (badge "vencido") y
  // deja correr el scheduler del heartbeat mientras el panel esté montado.
  const ahora = useHeartbeat()
  const { conductores, intervaloMs, pausaGlobal } = useEstadoConductores()

  const [id, setId] = useState('')
  const idsExistentes = conductores.map((c) => c.id)
  const idSugerido = siguienteSeed(idsExistentes)
  const idInvalido = id !== '' && !existeUuid(id)
  const sinEspacio = idsExistentes.includes(idSugerido)

  function alta(e: FormEvent): void {
    e.preventDefault()
    const final = id.trim() === '' ? idSugerido : id.trim()
    if (existeUuid(final) && !idsExistentes.includes(final)) {
      agregarConductor(final, CENTRO_MAPA.lat, CENTRO_MAPA.lon)
      setId('')
    }
  }

  return (
    <section className="panel">
      <div className="panel-cabecera">
        <h2>Conductores simulados</h2>
        <button type="button" onClick={alternarPausaGlobal}>
          {pausaGlobal ? 'Reanudar todo' : 'Pausar todo'}
        </button>
      </div>

      <form className="alta-conductor" onSubmit={alta}>
        <div className="campo">
          <label htmlFor="conductor-id">UUID del conductor</label>
          <input
            id="conductor-id"
            type="text"
            placeholder={idSugerido}
            value={id}
            aria-invalid={idInvalido}
            onChange={(e) => setId(e.target.value)}
          />
          {idInvalido && (
            <p className="aviso" role="alert">
              El identificador debe ser un UUID (por ejemplo{' '}
              <code>{idSugerido}</code>).
            </p>
          )}
          <p className="nota">
            Vacío = próximo UUID de la seed (uuid5, igual que app/seed.py). Se agrega en el centro
            del mapa; el marcador es arrastrable.{' '}
            {sinEspacio && 'Todos los UUID de la seed ya están en uso: se generará uno nuevo.'}
          </p>
        </div>
        <button type="submit" disabled={idInvalido}>
          Agregar conductor
        </button>
      </form>

      <div className="campo">
        <label htmlFor="intervalo">Intervalo del heartbeat (segundos, 1–29; TTL 30 s)</label>
        <input
          id="intervalo"
          type="number"
          min={1}
          max={29}
          value={Math.round(intervaloMs / 1000)}
          onChange={(e) => setIntervaloSegundos(Number(e.target.value))}
        />
      </div>

      {conductores.length === 0 ? (
        <p className="nota">Todavía no hay conductores: agregá uno para empezar el heartbeat.</p>
      ) : (
        <div className="conductores-lista">
          {conductores.map((c) => (
            <TarjetaConductor key={c.id} c={c} ahora={ahora} />
          ))}
        </div>
      )}
    </section>
  )
}

/** Validación mínima de UUID (formato 8-4-4-4-12 en hex). */
function existeUuid(valor: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(valor)
}
