// Prueba de carga de G03 (M4): ubicacion -> estado operativo -> cercanos -> reserva -> estimacion.
// Variables (con -e):
//   VUS=50|100|500|1000   usuarios simultaneos (default 50)
//   DURACION=1m            tiempo sostenido al maximo (default 1m)
//   API=http://localhost:8000   KC=http://localhost:8080
//   REALM_FILE=ruta al ds-2026-realm.json del repo (las claves se leen de ahi, no se copian aca)
//   CERCANOS=0             saltea "cercanos" (mientras M3 no este configurado da 500)
import http from 'k6/http';
import { check, group, sleep } from 'k6';
import { uuidv4, randomItem } from 'https://jslib.k6.io/k6-utils/1.4.0/index.js';

const API = __ENV.API || 'http://localhost:8000';
const KC = __ENV.KC || 'http://localhost:8080';
const VUS = parseInt(__ENV.VUS || '50');
const DURACION = __ENV.DURACION || '1m';
const CON_CERCANOS = __ENV.CERCANOS !== '0';

const realm = JSON.parse(open(__ENV.REALM_FILE || '../keycloak/realm-config/ds-2026-realm.json'));
const secreto = (id) => realm.clients.find((c) => c.clientId === id).secret;
const CLIENTES = { ubicacion: 'grupo-03', solicitud: 'grupo-04' };

export const options = {
  scenarios: {
    carga: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '30s', target: VUS }, // subida
        { duration: DURACION, target: VUS }, // sostenido
        { duration: '15s', target: 0 }, // bajada
      ],
      gracefulRampDown: '10s',
    },
  },
  // Solo se miden los pedidos a la app (no los de Keycloak)
  thresholds: {
    'http_req_failed{tipo:api}': ['rate<0.01'],
    'http_req_duration{tipo:api}': ['p(95)<1000'],
    // Uno por paso, para ver en el resumen cuanto tarda cada uno
    ...Object.fromEntries(['ubicacion', 'estado-operativo', 'cercanos', 'reserva', 'estimacion']
      .map((paso) => [`http_req_duration{name:${paso}}`, ['p(95)<1000']])),
  },
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

// Como en la realidad (un servicio usa un token para todos sus pedidos), los tokens se piden
// una sola vez en setup() y los comparten todos los usuarios virtuales.
// Duran 300 s: si la prueba es mas larga, cada usuario lo renueva por su cuenta a los 240 s.
function pedirToken(rol) {
  const id = CLIENTES[rol];
  const r = http.post(
    `${KC}/realms/ds-2026-realm/protocol/openid-connect/token`,
    { grant_type: 'client_credentials', client_id: id, client_secret: secreto(id) },
    { tags: { tipo: 'keycloak', name: 'token' } },
  );
  const ok = check(r, { 'token obtenido': (x) => x.status === 200 });
  return { valor: ok ? r.json('access_token') : null, desde: Date.now() };
}

export function setup() {
  const t = { ubicacion: pedirToken('ubicacion'), solicitud: pedirToken('solicitud') };
  if (!t.ubicacion.valor || !t.solicitud.valor) throw new Error(`No se pudo pedir token a ${KC}`);
  return t;
}

let tokens = null;
function token(rol, compartidos) {
  if (!tokens) tokens = { ...compartidos };
  if (Date.now() - tokens[rol].desde > 240000) tokens[rol] = pedirToken(rol);
  return tokens[rol].valor;
}

function params(rol, nombre, extra = {}) {
  return {
    headers: { Authorization: `Bearer ${token(rol, datosSetup)}`, 'Content-Type': 'application/json', ...extra },
    tags: { tipo: 'api', name: nombre },
  };
}

// Puntos alrededor de Resistencia
const lat = () => -27.451 + (Math.random() - 0.5) * 0.04;
const lon = () => -58.986 + (Math.random() - 0.5) * 0.04;

let datosSetup;
export default function (data) {
  datosSetup = data;
  const conductor = uuidv4();
  const ahora = new Date().toISOString().replace(/\.\d+Z$/, 'Z');
  const [oLat, oLon] = [lat(), lon()];
  const tipo = randomItem(['AUTO']);

  group('1 ubicacion', () => {
    const r = http.put(`${API}/api/v1/conductores/${conductor}/ubicacion`,
      JSON.stringify({ latitud: oLat, longitud: oLon, timestamp_ubicacion: ahora }),
      params('ubicacion', 'ubicacion'));
    check(r, { 'ubicacion 200/201': (x) => x.status === 200 || x.status === 201 });
  });

  group('2 estado operativo', () => {
    const r = http.put(`${API}/api/v1/conductores/${conductor}/estado-operativo`,
      JSON.stringify({ connected: true, available: true, event_id: uuidv4(), timestamp_evento: ahora }),
      params('ubicacion', 'estado-operativo'));
    check(r, { 'estado 200/201': (x) => x.status === 200 || x.status === 201 });
  });

  if (CON_CERCANOS) {
    group('3 cercanos', () => {
      const r = http.get(
        `${API}/api/v1/conductores/cercanos?origen_latitud=${oLat}&origen_longitud=${oLon}&tipo_vehiculo=${tipo}&limite=20`,
        params('solicitud', 'cercanos'));
      check(r, { 'cercanos 200': (x) => x.status === 200 });
    });
  }

  group('4 reserva', () => {
    const r = http.post(`${API}/api/v1/conductores/${conductor}/reserva`,
      JSON.stringify({ solicitud_id: uuidv4(), estado_temporal: 'RESERVADO' }),
      params('solicitud', 'reserva', { 'Idempotency-Key': uuidv4() }));
    check(r, { 'reserva 200/201': (x) => x.status === 200 || x.status === 201 });
  });

  group('5 estimacion', () => {
    const r = http.get(
      `${API}/api/v1/rutas/estimacion?origen_latitud=${oLat}&origen_longitud=${oLon}&destino_latitud=${lat()}&destino_longitud=${lon()}&tipo_vehiculo=${tipo}`,
      params('solicitud', 'estimacion'));
    check(r, { 'estimacion 200': (x) => x.status === 200 });
  });

  sleep(1); // un usuario real no dispara todo de corrido
}
