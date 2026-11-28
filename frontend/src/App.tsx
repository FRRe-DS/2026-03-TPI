// Etapa 2: mapa con conductores simulados y heartbeat de ubicación
// (RF-4.1 y RF-4.3), sobre la base de la Etapa 1b (cliente HTTP con
// problem+json, panel de logs y panel de salud).
// Las pantallas restantes (estado, cercanos, reservas, ruta y
// geocodificación) se agregan en las etapas siguientes.
import { ConfigPanel } from './config/ConfigPanel'
import { PanelConductores } from './conductores/PanelConductores'
import { MapaCompartido } from './mapa/MapaCompartido'
import { ControlModoClick } from './mapa/ControlModoClick'
import { HealthPanel } from './ui/HealthPanel'
import { RequestLogPanel } from './ui/RequestLogPanel'

export default function App() {
  return (
    <main className="app">
      <header>
        <h1>Simulador M4 — Ubicación y Disponibilidad</h1>
        <p className="etapa">
          Etapa 2: mapa, conductores simulados y heartbeat de ubicación.
        </p>
      </header>
      <ConfigPanel />
      <PanelConductores />
      <section className="panel">
        <h2>Mapa</h2>
        <ControlModoClick />
        <MapaCompartido />
      </section>
      <HealthPanel />
      <RequestLogPanel />
    </main>
  )
}
