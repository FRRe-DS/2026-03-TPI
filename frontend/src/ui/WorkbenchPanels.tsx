import { useState, type FormEvent } from 'react'
import { v4 as uuidv4 } from 'uuid'
import {
  buscarCercanos,
  cambiarReservaTemporal,
  estimarRuta,
  geocodificarDireccion,
} from '@/api/endpoints'
import { ApiError, esApiError } from '@/api/problem'
import type {
  CuerpoJson,
  ConsultaQuery,
  Exito200,
  Exito201,
  OpCercanos,
  OpEstimacion,
  OpGeocodificacion,
  OpReserva,
  TipoVehiculo,
} from '@/api/types'
import { fijarPunto, setModoClick, useEstadoMapa, type ModoPunto, type PuntoMapa } from '@/mapa/mapaStore'
import { claseBadge, VistaProblema } from './VistaProblema'

type ResultadoCercanos = Exito200<OpCercanos>
type ResultadoRuta = Exito200<OpEstimacion>
type ResultadoGeocodificacion = Exito200<OpGeocodificacion>
type CambioReserva = CuerpoJson<OpReserva>
type ResultadoReserva = Exito200<OpReserva> | Exito201<OpReserva>

function normalizarError(error: unknown): ApiError {
  return esApiError(error)
    ? error
    : new ApiError({ status: 0, message: error instanceof Error ? error.message : String(error) })
}

function VistaError({ error }: { error: ApiError }) {
  return error.problem ? (
    <VistaProblema problem={error.problem} />
  ) : (
    <p className="aviso" role="alert">
      {error.status > 0 ? `HTTP ${error.status}: ` : ''}{error.message}
    </p>
  )
}

function Coordenadas({ punto }: { punto: PuntoMapa | null }) {
  return punto ? (
    <code>{punto.lat.toFixed(5)}, {punto.lon.toFixed(5)}</code>
  ) : (
    <span className="meta">Sin seleccionar</span>
  )
}

export function PanelCercanosYReservas() {
  const { puntos, modo } = useEstadoMapa()
  const origen = puntos['origen-busqueda']
  const [tipoVehiculo, setTipoVehiculo] = useState<TipoVehiculo>('AUTO')
  const [limite, setLimite] = useState(10)
  const [busqueda, setBusqueda] = useState<{
    resultado: ResultadoCercanos
    status: number
  } | null>(null)
  const [errorBusqueda, setErrorBusqueda] = useState<ApiError | null>(null)
  const [buscando, setBuscando] = useState(false)

  const [conductorId, setConductorId] = useState('')
  const [solicitudId, setSolicitudId] = useState(() => uuidv4())
  const [idempotencyKey, setIdempotencyKey] = useState(() => uuidv4())
  const [ultimaOperacion, setUltimaOperacion] = useState<{
    conductorId: string
    solicitudId: string
    estado: CambioReserva['estado_temporal']
    key: string
  } | null>(null)
  const [reserva, setReserva] = useState<{
    status: number
    resultado: ResultadoReserva | null
  } | null>(null)
  const [errorReserva, setErrorReserva] = useState<ApiError | null>(null)
  const [reservando, setReservando] = useState(false)

  async function ejecutarBusqueda(event: FormEvent): Promise<void> {
    event.preventDefault()
    if (!origen) return
    setBuscando(true)
    setErrorBusqueda(null)
    setBusqueda(null)
    try {
      const respuesta = await buscarCercanos({
        origen_latitud: origen.lat,
        origen_longitud: origen.lon,
        tipo_vehiculo: tipoVehiculo,
        limite,
      } satisfies ConsultaQuery<OpCercanos>)
      if (respuesta.cuerpo) {
        setBusqueda({ resultado: respuesta.cuerpo, status: respuesta.status })
      }
    } catch (error) {
      setErrorBusqueda(normalizarError(error))
    } finally {
      setBuscando(false)
    }
  }

  async function ejecutarReserva(
    operacion: NonNullable<typeof ultimaOperacion>,
  ): Promise<void> {
    setReservando(true)
    setErrorReserva(null)
    setReserva(null)
    setIdempotencyKey(operacion.key)
    setUltimaOperacion(operacion)
    try {
      const respuesta = await cambiarReservaTemporal(
        operacion.conductorId,
        { solicitud_id: operacion.solicitudId, estado_temporal: operacion.estado },
        operacion.key,
      )
      setReserva({ status: respuesta.status, resultado: respuesta.cuerpo })
    } catch (error) {
      setErrorReserva(normalizarError(error))
    } finally {
      setReservando(false)
    }
  }

  function reservarConNuevaClave(): void {
    if (!conductorId.trim()) return
    const operacion = {
      conductorId: conductorId.trim(),
      solicitudId,
      estado: 'RESERVADO' as const,
      key: uuidv4(),
    }
    void ejecutarReserva(operacion)
  }

  function liberar(): void {
    if (!conductorId.trim()) return
    const operacion = {
      conductorId: conductorId.trim(),
      solicitudId,
      estado: 'LIBERADO' as const,
      key: uuidv4(),
    }
    void ejecutarReserva(operacion)
  }

  function reintentarMismaClave(): void {
    if (ultimaOperacion) void ejecutarReserva(ultimaOperacion)
  }

  return (
    <div className="tab-contenido">
      <section className="subpanel">
        <div className="panel-cabecera">
          <div>
            <h2>Cercanos</h2>
            <p className="nota">GET /api/v1/conductores/cercanos</p>
          </div>
          <button
            type="button"
            className={modo === 'origen-busqueda' ? 'btn-seleccionado' : ''}
            onClick={() => setModoClick(modo === 'origen-busqueda' ? 'ninguno' : 'origen-busqueda')}
          >
            {modo === 'origen-busqueda' ? 'Cancelar selección' : 'Elegir origen en mapa'}
          </button>
        </div>
        <p>Origen: <Coordenadas punto={origen} /></p>
        <form className="form-grid" onSubmit={(event) => void ejecutarBusqueda(event)}>
          <label className="campo">
            Tipo de vehículo
            <select value={tipoVehiculo} onChange={(e) => setTipoVehiculo(e.target.value as TipoVehiculo)}>
              <option value="AUTO">AUTO</option>
              <option value="MOTO">MOTO</option>
            </select>
          </label>
          <label className="campo">
            Límite
            <input
              type="number"
              min={1}
              max={50}
              value={limite}
              onChange={(e) => setLimite(Number(e.target.value))}
            />
          </label>
          <button type="submit" disabled={!origen || buscando}>
            {buscando ? 'Buscando…' : 'Buscar conductores'}
          </button>
        </form>
        {errorBusqueda && <VistaError error={errorBusqueda} />}
        {busqueda && (
          <div className="resultado">
            <p><span className={`badge ${claseBadge(busqueda.status)}`}>{busqueda.status}</span> Radio aplicado: <strong>{busqueda.resultado.radio_aplicado_km} km</strong></p>
            {busqueda.resultado.conductores.length === 0 ? (
              <p className="meta">No se encontraron candidatos.</p>
            ) : (
              <div className="tabla-envoltorio">
                <table className="tabla-datos">
                  <thead><tr><th>Conductor</th><th>Tipo</th><th>Distancia</th><th>ETA retiro</th><th /></tr></thead>
                  <tbody>
                    {busqueda.resultado.conductores.map((candidato) => (
                      <tr key={candidato.conductor_id}>
                        <td><code>{candidato.conductor_id}</code></td>
                        <td>{candidato.tipo_vehiculo}</td>
                        <td>{candidato.distancia_origen_km} km</td>
                        <td>{candidato.eta_retiro_minutos ?? '—'} min</td>
                        <td>
                          <button type="button" onClick={() => setConductorId(candidato.conductor_id)}>
                            Seleccionar para reserva
                          </button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        )}
      </section>

      <section className="subpanel">
        <div>
          <h2>Reserva temporal</h2>
          <p className="nota">POST /api/v1/conductores/&#123;id&#125;/reserva</p>
        </div>
        <label className="campo">
          conductor_id
          <input value={conductorId} onChange={(e) => setConductorId(e.target.value)} />
        </label>
        <label className="campo">
          solicitud_id
          <span className="input-con-boton">
            <input value={solicitudId} onChange={(e) => setSolicitudId(e.target.value)} />
            <button type="button" onClick={() => setSolicitudId(uuidv4())}>Nuevo UUID</button>
          </span>
        </label>
        <p className="meta">Idempotency-Key actual: <code className="break-all">{idempotencyKey}</code></p>
        <div className="botones-estado">
          <button type="button" disabled={!conductorId.trim() || reservando} onClick={reservarConNuevaClave}>
            Reservar (nueva clave)
          </button>
          <button type="button" disabled={!ultimaOperacion || reservando} onClick={reintentarMismaClave}>
            Reintentar misma clave
          </button>
          <button type="button" className="btn-peligro" disabled={!conductorId.trim() || reservando} onClick={liberar}>
            Liberar
          </button>
        </div>
        {reservando && <p className="meta">Procesando reserva…</p>}
        {errorReserva && <VistaError error={errorReserva} />}
        {reserva && (
          reserva.resultado ? (
            <div className="resultado">
              <p><span className={`badge ${claseBadge(reserva.status)}`}>{reserva.status}</span> <strong>{reserva.resultado.estado_temporal}</strong></p>
              <p>Expira en: <code>{reserva.resultado.expira_en ?? '—'}</code></p>
              <p>Idempotente: {reserva.resultado.idempotente === undefined ? '—' : reserva.resultado.idempotente ? 'Sí' : 'No'}</p>
            </div>
          ) : (
            <p className="meta">HTTP {reserva.status}, respuesta sin cuerpo.</p>
          )
        )}
      </section>
    </div>
  )
}

export function PanelRutasYDirecciones() {
  const { puntos, modo } = useEstadoMapa()
  const origen = puntos['origen-ruta']
  const destino = puntos['destino-ruta']
  const [tipoVehiculo, setTipoVehiculo] = useState<TipoVehiculo>('AUTO')
  const [ruta, setRuta] = useState<{
    status: number
    resultado: ResultadoRuta
  } | null>(null)
  const [errorRuta, setErrorRuta] = useState<ApiError | null>(null)
  const [calculando, setCalculando] = useState(false)
  const [direccion, setDireccion] = useState('')
  const [localidad, setLocalidad] = useState('Resistencia')
  const [pais, setPais] = useState('AR')
  const [geocodificacion, setGeocodificacion] = useState<{
    status: number
    resultado: ResultadoGeocodificacion
  } | null>(null)
  const [errorGeocodificacion, setErrorGeocodificacion] = useState<ApiError | null>(null)
  const [geocodificando, setGeocodificando] = useState(false)

  async function calcularRuta(): Promise<void> {
    if (!origen || !destino) return
    setCalculando(true)
    setErrorRuta(null)
    setRuta(null)
    try {
      const respuesta = await estimarRuta({
        origen_latitud: origen.lat,
        origen_longitud: origen.lon,
        destino_latitud: destino.lat,
        destino_longitud: destino.lon,
        tipo_vehiculo: tipoVehiculo,
      } satisfies ConsultaQuery<OpEstimacion>)
      if (respuesta.cuerpo) setRuta({ status: respuesta.status, resultado: respuesta.cuerpo })
    } catch (error) {
      setErrorRuta(normalizarError(error))
    } finally {
      setCalculando(false)
    }
  }

  async function buscarDireccion(event: FormEvent): Promise<void> {
    event.preventDefault()
    setGeocodificando(true)
    setErrorGeocodificacion(null)
    setGeocodificacion(null)
    try {
      const respuesta = await geocodificarDireccion({
        direccion,
        localidad,
        pais,
      } satisfies CuerpoJson<OpGeocodificacion>)
      if (respuesta.cuerpo) {
        setGeocodificacion({ status: respuesta.status, resultado: respuesta.cuerpo })
      }
    } catch (error) {
      setErrorGeocodificacion(normalizarError(error))
    } finally {
      setGeocodificando(false)
    }
  }

  function aplicarCoincidencia(coincidencia: ResultadoGeocodificacion['coincidencias'][number], punto: ModoPunto): void {
    fijarPunto(punto, { lat: coincidencia.latitud, lon: coincidencia.longitud })
    setModoClick('ninguno')
  }

  return (
    <div className="tab-contenido">
      <section className="subpanel">
        <h2>Estimación de ruta</h2>
        <p className="nota">GET /api/v1/rutas/estimacion</p>
        <div className="ruta-puntos">
          <div>
            <button type="button" className={modo === 'origen-ruta' ? 'btn-seleccionado' : ''} onClick={() => setModoClick(modo === 'origen-ruta' ? 'ninguno' : 'origen-ruta')}>
              Fijar origen de ruta
            </button>
            <p>Origen: <Coordenadas punto={origen} /></p>
          </div>
          <div>
            <button type="button" className={modo === 'destino-ruta' ? 'btn-seleccionado' : ''} onClick={() => setModoClick(modo === 'destino-ruta' ? 'ninguno' : 'destino-ruta')}>
              Fijar destino de ruta
            </button>
            <p>Destino: <Coordenadas punto={destino} /></p>
          </div>
        </div>
        <label className="campo">
          Perfil de vehículo
          <select value={tipoVehiculo} onChange={(e) => setTipoVehiculo(e.target.value as TipoVehiculo)}>
            <option value="AUTO">AUTO</option>
            <option value="MOTO">MOTO</option>
          </select>
        </label>
        <button type="button" disabled={!origen || !destino || calculando} onClick={() => void calcularRuta()}>
          {calculando ? 'Calculando…' : 'Calcular ruta'}
        </button>
        {errorRuta && <VistaError error={errorRuta} />}
        {ruta && (
          <div className="resultado">
            <p><span className={`badge ${claseBadge(ruta.status)}`}>{ruta.status}</span></p>
            <p>Distancia: <strong>{ruta.resultado.distancia_estimada_km} km</strong></p>
            <p>ETA: <strong>{ruta.resultado.eta_minutos} min</strong></p>
            <p>Fuente: <code>{ruta.resultado.fuente}</code></p>
          </div>
        )}
      </section>

      <section className="subpanel">
        <h2>Geocodificación</h2>
        <p className="nota">POST /api/v1/geocodificaciones</p>
        <form onSubmit={(event) => void buscarDireccion(event)}>
          <label className="campo">
            Dirección
            <input required value={direccion} onChange={(e) => setDireccion(e.target.value)} />
          </label>
          <div className="form-grid">
            <label className="campo">
              Localidad
              <input value={localidad} onChange={(e) => setLocalidad(e.target.value)} />
            </label>
            <label className="campo">
              País
              <input maxLength={2} value={pais} onChange={(e) => setPais(e.target.value.toUpperCase())} />
            </label>
            <button type="submit" disabled={geocodificando}>
              {geocodificando ? 'Buscando…' : 'Buscar dirección'}
            </button>
          </div>
        </form>
        {errorGeocodificacion && <VistaError error={errorGeocodificacion} />}
        {geocodificacion && (
          <div className="resultado">
            <p><span className={`badge ${claseBadge(geocodificacion.status)}`}>{geocodificacion.status}</span> Coincidencias: {geocodificacion.resultado.coincidencias.length}</p>
            {geocodificacion.resultado.coincidencias.map((coincidencia, indice) => (
              <article className="coincidencia" key={`${coincidencia.etiqueta}-${indice}`}>
                <strong>{coincidencia.etiqueta}</strong>
                <p className="meta">
                  <Coordenadas punto={{ lat: coincidencia.latitud, lon: coincidencia.longitud }} />
                  {coincidencia.confianza !== undefined && ` · Confianza: ${coincidencia.confianza}`}
                </p>
                <div className="botones-estado">
                  <button type="button" onClick={() => aplicarCoincidencia(coincidencia, 'origen-ruta')}>
                    Usar como origen
                  </button>
                  <button type="button" onClick={() => aplicarCoincidencia(coincidencia, 'destino-ruta')}>
                    Usar como destino
                  </button>
                </div>
              </article>
            ))}
          </div>
        )}
      </section>
    </div>
  )
}
