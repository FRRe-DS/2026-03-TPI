// Selector de modo de click en el mapa (control visible). El modo vive en
// mapaStore; la Etapa 2 solo lo deja preparado (las pantallas que lo usan
// son la4 y la 6).
import { useEstadoMapa, setModoClick, type ModoClick } from './mapaStore'

const OPCIONES: { valor: ModoClick; etiqueta: string }[] = [
  { valor: 'ninguno', etiqueta: 'Ninguno' },
  { valor: 'origen-busqueda', etiqueta: 'Origen de búsqueda' },
  { valor: 'origen-ruta', etiqueta: 'Origen de ruta' },
  { valor: 'destino-ruta', etiqueta: 'Destino de ruta' },
]

export function ControlModoClick() {
  const { modo, puntos } = useEstadoMapa()
  const punto = modo === 'ninguno' ? null : puntos[modo]
  const etiquetaActual = OPCIONES.find((o) => o.valor === modo)?.etiqueta

  return (
    <fieldset className="modo-click">
      <legend>Modo de click en el mapa</legend>
      {OPCIONES.map((o) => (
        <label key={o.valor}>
          <input
            type="radio"
            name="modo-click"
            checked={modo === o.valor}
            onChange={() => setModoClick(o.valor)}
          />
          {o.etiqueta}
        </label>
      ))}
      <p className="nota">
        {modo === 'ninguno'
          ? 'Los clicks sobre el mapa no registran nada.'
          : `Hacé click en el mapa para fijar el ${etiquetaActual?.toLowerCase()}.`}
        {punto !== null && (
          <>
            {' '}
            Punto fijado: <code>{punto.lat.toFixed(5)}</code>,{' '}
            <code>{punto.lon.toFixed(5)}</code>.
          </>
        )}
      </p>
    </fieldset>
  )
}
