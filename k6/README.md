# Pruebas de carga con k6 (M4 – G03)

El script simula usuarios que recorren el flujo principal de M4:
**ubicación → estado operativo → cercanos → reserva → estimación**.

- Ubicación y estado operativo usan el token del cliente `grupo-03`; cercanos, reserva y estimación, el de `grupo-04`.
  La reserva manda el encabezado `Idempotency-Key`.
- Las claves de los clientes se leen de `keycloak/realm-config/ds-2026-realm.json`; no están copiadas en el script.
- Los tokens se piden una sola vez al empezar y los comparten todos los usuarios virtuales, como haría el
  servicio que consume M4. Duran 300 s: si la prueba es más larga, se renuevan solos.
- Cada usuario: subida de 30 s, tiempo sostenido (`DURACION`), bajada de 15 s y 1 s de espera entre recorridos.
- Umbrales: menos de 1 % de errores y p95 por debajo de 1 s (solo pedidos a la app, no a Keycloak).

## Cómo correrlo

Hace falta Docker; k6 corre en un contenedor (`grafana/k6`), no hay que instalarlo.

```bash
# Contra el ambiente local (deploy/compose.ambiente.yml levantado)
./k6/correr.sh 50            # 50 usuarios, 1 minuto sostenido
./k6/correr.sh 500 2m        # 500 usuarios, 2 minutos

# Sin "cercanos" (por ejemplo, si M3 no está disponible)
./k6/correr.sh 100 1m -e CERCANOS=0

# Contra el servidor: Keycloak no está expuesto, se llega por túnel SSH
ssh -i <llave.pem> -N -L 8081:localhost:8080 -L 9091:localhost:9090 -L 3001:localhost:3000 ubuntu@<ip-del-servidor>
./k6/correr.sh 100 1m -e API=http://<ip-del-servidor> -e KC=http://localhost:8081
```

Cada corrida guarda el resumen en `k6/resultados/` (`.txt` legible y `.json`).
Con el túnel abierto, Grafana queda en `http://localhost:3001` y `k6/metricas-aws.sh` saca de Prometheus
CPU, memoria, pedidos por segundo y las métricas del módulo para cada corrida guardada en `resultados/aws/`.

## Resultados (28/11/2026)

### En AWS (instancia de 2 vCPU y 2 GB, con simulador de M3)

| Usuarios | Pedidos/s | Latencia p95 | Errores |
|---|---|---|---|
| 50 | 23,7 | 6,7 s | 0 % |
| 100 | 20,3 | 13,5 s | 0 % |
| 500 | – | 60 s (timeout) | 100 % |
| 1000 | – | 60 s (timeout) | 100 % |

Del lado del servidor (Prometheus, `resultados/aws/metricas-servidor.txt`): con 50 y 100 usuarios la búsqueda de
cercanos (`m4_busqueda_cercanos_duracion`) llega a un p95 de ~10 s, la CPU usa como mucho 1,1 núcleos y la memoria
de la API queda en ~140 MB. Con 500 y 1000 la API deja de atender (0 ubicaciones y 0 reservas procesadas, CPU casi
en cero) y se recupera sola uno o dos minutos después de terminada la carga, sin reiniciarse.

### En una compu local (para comparar)

| Usuarios | Sin cercanos: pedidos/s | Sin cercanos: p95 | Con cercanos: pedidos/s | Con cercanos: p95 |
|---|---|---|---|---|
| 50 | 114 | 0,1 s | 19 | 8,2 s |
| 100 | 168 | 0,3 s | | |
| 500 | 200 | 2,7 s | | |
| 1000 | 210 | 6 s | | |

## Hallazgos

1. **"Cercanos" es el cuello de botella.** Sin ese pedido la app sostiene ~200 pedidos/s; con él baja a ~20.
   Por cada candidato hace dos consultas a M3 (`/estado` y `/vehiculos/{id}`), una detrás de otra, así que tarda
   más cuantos más conductores hay cerca.
2. **Con mucha carga la app se traba en vez de degradarse.** Los endpoints son síncronos y comparten el grupo de
   hilos de FastAPI (~40). Cuando todos esperan respuestas de M3, el resto de los pedidos hace cola, incluido
   `/health/ready`, y el contenedor queda `unhealthy`. Opciones: consultar a M3 en paralelo o en lote, cachear sus
   respuestas por unos segundos, o limitar los candidatos que se validan.
3. **El rendimiento real depende de M3.** Con el simulador M3 responde al instante; con el M3 real cada consulta
   suma su latencia, así que conviene repetir la prueba cuando esté integrado.
