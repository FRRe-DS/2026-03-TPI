// Mapa compartido (Etapa 2): tiles de OpenStreetMap, marcadores de los
// conductores simulados (arrastrables) y puntos del modo de click.
// RF-4.7: acá NO se loguea nada; las coordenadas solo viven en el store y
// en la UI del mapa.
import { useMemo } from 'react'
import { divIcon, type LeafletMouseEvent, type Marker as LeafletMarker } from 'leaflet'
import { MapContainer, Marker, TileLayer, Tooltip, useMapEvents } from 'react-leaflet'
import 'leaflet/dist/leaflet.css'
import {
  moverConductor,
  useEstadoConductores,
  type ConductorSimulado,
} from '@/conductores/conductoresStore'
import { registrarPunto, useEstadoMapa, CENTRO_MAPA, ZOOM_MAPA, type ModoPunto } from './mapaStore'

// Iconos creados una sola vez (sin churn de DOM en cada re-render).
const ICONO_ACTIVO = divIcon({
  className: '',
  html: '<div class="pin-conductor pin-activo"></div>',
  iconSize: [16, 16],
  iconAnchor: [8, 8],
})
const ICONO_PAUSADO = divIcon({
  className: '',
  html: '<div class="pin-conductor pin-pausado"></div>',
  iconSize: [16, 16],
  iconAnchor: [8, 8],
})

const PUNTOS: ModoPunto[] = ['origen-busqueda', 'origen-ruta', 'destino-ruta']
const ICONOS_PUNTO: Record<ModoPunto, ReturnType<typeof divIcon>> = {
  'origen-busqueda': divIcon({
    className: '',
    html: '<div class="pin-punto pin-origen-busqueda"></div>',
    iconSize: [14, 14],
    iconAnchor: [7, 7],
  }),
  'origen-ruta': divIcon({
    className: '',
    html: '<div class="pin-punto pin-origen-ruta"></div>',
    iconSize: [14, 14],
    iconAnchor: [7, 7],
  }),
  'destino-ruta': divIcon({
    className: '',
    html: '<div class="pin-punto pin-destino-ruta"></div>',
    iconSize: [14, 14],
    iconAnchor: [7, 7],
  }),
}

function ManejadorClicks() {
  // registrarPunto lee el modo directamente del store: el handler nunca
  // queda con un modo viejo en el closure.
  const handlers = useMemo(
    () => ({
      click: (e: LeafletMouseEvent) =>
        registrarPunto({ lat: e.latlng.lat, lon: e.latlng.lng }),
    }),
    [],
  )
  useMapEvents(handlers)
  return null
}

function MarcadorConductor({ c }: { c: ConductorSimulado }) {
  return (
    <Marker
      position={[c.lat, c.lon]}
      icon={c.pausado ? ICONO_PAUSADO : ICONO_ACTIVO}
      draggable
      eventHandlers={{
        dragend: (e) => {
          const ll = (e.target as LeafletMarker).getLatLng()
          moverConductor(c.id, ll.lat, ll.lng)
        },
      }}
    >
      <Tooltip direction="top" offset={[0, -8]}>
        {c.id}
      </Tooltip>
    </Marker>
  )
}

export function MapaCompartido() {
  const { conductores, pausaGlobal } = useEstadoConductores()
  const { puntos } = useEstadoMapa()

  return (
    <MapContainer
      center={[CENTRO_MAPA.lat, CENTRO_MAPA.lon]}
      zoom={ZOOM_MAPA}
      className="mapa-contenedor"
    >
      <TileLayer
        url="https://tile.openstreetmap.org/{z}/{x}/{y}.png"
        attribution='&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors'
      />
      <ManejadorClicks />
      {conductores.map((c) => (
        <MarcadorConductor
          key={c.id}
          c={pausaGlobal ? { ...c, pausado: true } : c}
        />
      ))}
      {PUNTOS.map((modo) =>
        puntos[modo] !== null ? (
          <Marker
            key={modo}
            position={[puntos[modo]!.lat, puntos[modo]!.lon]}
            icon={ICONOS_PUNTO[modo]}
          />
        ) : null,
      )}
    </MapContainer>
  )
}
