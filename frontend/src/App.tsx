import { useState } from 'react'
import { ConfigPanel } from './config/ConfigPanel'
import { PanelConductores } from './conductores/PanelConductores'
import { useHeartbeat } from './conductores/useHeartbeat'
import { MapaCompartido } from './mapa/MapaCompartido'
import { useEstadoMapa } from './mapa/mapaStore'
import { HealthPanel } from './ui/HealthPanel'
import { RequestLogPanel } from './ui/RequestLogPanel'
import { PanelCercanosYReservas, PanelRutasYDirecciones } from './ui/WorkbenchPanels'

const TABS = [
  'Conductores y Estado',
  'Cercanos y Reservas',
  'Rutas y Direcciones',
  'Salud y Logs',
] as const

type Tab = (typeof TABS)[number]

export default function App() {
  const [tab, setTab] = useState<Tab>(TABS[0])
  const ahora = useHeartbeat()
  const { modo } = useEstadoMapa()

  return (
    <main className="app-shell">
      <header className="topbar">
        <div className="marca">
          <span className="marca-icono" aria-hidden="true">M4</span>
          <h1>Simulador M4</h1>
        </div>
        <ConfigPanel />
      </header>

      <div className="dashboard">
        <section className="workbench" aria-label="Herramientas del simulador">
          <nav className="tabs" role="tablist" aria-label="Secciones del simulador">
            {TABS.map((nombre) => (
              <button
                key={nombre}
                id={`tab-${TABS.indexOf(nombre)}`}
                type="button"
                role="tab"
                aria-selected={tab === nombre}
                aria-controls="tab-panel"
                className={tab === nombre ? 'tab-activa' : ''}
                onClick={() => setTab(nombre)}
              >
                {nombre}
              </button>
            ))}
          </nav>
          <div className="tab-panel" id="tab-panel" role="tabpanel">
            {tab === 'Conductores y Estado' && <PanelConductores ahora={ahora} />}
            {tab === 'Cercanos y Reservas' && <PanelCercanosYReservas />}
            {tab === 'Rutas y Direcciones' && <PanelRutasYDirecciones />}
            {tab === 'Salud y Logs' && (
              <div className="tab-contenido">
                <HealthPanel />
                <RequestLogPanel />
              </div>
            )}
          </div>
        </section>

        <aside className="mapa-panel" aria-label="Mapa compartido">
          <div className="mapa-cabecera">
            <div className="mapa-titulo">
              <div>
                <h2>Mapa compartido</h2>
                <p className="nota">Ubicaciones y puntos de trabajo</p>
              </div>
              {modo !== 'ninguno' && (
                <span className="badge badge-info modo-activo">Click activo: {modo}</span>
              )}
            </div>
            <div className="mapa-leyenda" aria-label="Leyenda de colores de pines">
              <span><i className="leyenda-punto pin-leyenda-conductor" />Conductor</span>
              <span><i className="leyenda-punto pin-leyenda-pausado" />Pausado</span>
              <span><i className="leyenda-punto pin-leyenda-busqueda" />Búsqueda</span>
              <span><i className="leyenda-punto pin-leyenda-origen" />Origen ruta</span>
              <span><i className="leyenda-punto pin-leyenda-destino" />Destino ruta</span>
            </div>
          </div>
          <div className="mapa-cuerpo">
            <MapaCompartido />
          </div>
          <p className="mapa-privacidad">Las coordenadas se muestran solo en el mapa y no se guardan en los logs.</p>
        </aside>
      </div>
    </main>
  )
}
