# Catálogo de Eventos Asíncronos — Módulo 4 (Ubicación y Disponibilidad)

## 1. Configuración del Broker (RabbitMQ)

| Parámetro | Valor por defecto | Descripción |
| :--- | :--- | :--- |
| **Exchange** | `eventos.dominio` | Tipo `topic`, durable (`durable=True`). |
| **Serialización** | `application/json` (UTF-8) | Mensajes persistentes (`delivery_mode=2`). |
| **Propiedades AMQP** | `message_id`, `correlation_id` | `message_id` = `event_id`; `correlation_id` = `trace_id` (`X-Request-ID`). |
| **Cola Consumida (M4)** | `m4.conductor.estado_operativo` | Bindeada a `eventos.dominio` con routing key `m3.conductor.estado_operativo`. |
| **Dead Letter Queue** | `m4.conductor.estado_operativo.dlq` | Recibe mensajes con JSON o esquema inválido (`requeue=False`). |

---

## 2. Evento Consumido por M4: `m3.conductor.estado_operativo`

* **Productor:** M3 (Conductores y Vehículos) — RF-3.6
* **Consumidor:** M4 (Ubicación y Disponibilidad) — RF-4.4
* **Routing Key:** `m3.conductor.estado_operativo`
* **Propósito:** Sincronizar de forma asíncrona la conexión y disponibilidad operativa del conductor en el caché de proximidad de M4 (Redis).

### Contrato JSON esperado

```json
{
  "event_id": "8f14e45f-ceea-467a-9a36-1234567890ab",
  "event_type": "m3.conductor.estado_operativo",
  "ocurrido_en": "2026-11-28T20:30:00Z",
  "trace_id": "req-987654321",
  "datos": {
    "conductor_id": "3fa85f64-5717-4562-b3fc-2c963f66afa6",
    "connected": true,
    "available": true,
    "timestamp_evento": "2026-11-28T20:30:00Z"
  }
}
```

> **Nota de compatibilidad:** El consumidor de M4 también acepta el payload plano si M3 envía `conductor_id`, `connected`, `available`, `event_id` y `timestamp_evento` en la raíz del JSON.

### Reglas de procesamiento e idempotencia (RNF-09 / RNF-13)

* **Regla de negocio:** Si `connected` es `false`, M4 fuerza `available = false` independientemente del valor recibido.
* **Duplicados (`event_id` repetido):** Se descarta sin modificar estado y se confirma con `ACK`.
* **Eventos fuera de orden (`timestamp_evento` anterior al guardado):** Se descarta para no pisar un estado más reciente y se confirma con `ACK`.
* **Payload malformado:** Se rechaza sin reencolar (`NACK / reject(requeue=False)`) hacia `m4.conductor.estado_operativo.dlq`.
* **Indisponibilidad de Redis:** Se rechaza con reencolado (`requeue=True`) para reintento controlado.

---

## 3. Evento Publicado por M4: `m4.ruta.estimada`

* **Productor:** M4 (Ubicación y Disponibilidad) — RF-4.6
* **Posibles Consumidores:** M7 (Tarifas y Pagos), M5 (Solicitud y Despacho), M8 (Auditoría y Notificaciones)
* **Routing Key:** `m4.ruta.estimada`
* **Disparador:** Ejecución