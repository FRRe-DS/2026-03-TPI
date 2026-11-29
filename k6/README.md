# Pruebas de carga con k6 (M4 – G03)

El script simula usuarios que recorren el flujo principal de M4:
**ubicación → estado operativo → cercanos → reserva → estimación**.

- Ubicación y estado operativo usan el token del cliente `grupo-03`; cercanos, reserva y estimación, el de `grupo-04`.
  La reserva manda el encabezado `Idempotency-Key`.
- Las claves de los clientes se leen de `keycloak/realm-config/ds-2026-realm.json`; no están copiadas en el script.
- Los tokens se piden una sola vez al empezar y los comparten todos los usuarios virtuales, como haría el
  servicio que consume M4. Duran 300 s: si la prueba es más larga, se renuevan solos.
- Cada usuario: subida de 30 s, tiempo sostenido (`DURACION`), bajada de 15 s y 1 s de espera entre recorridos.
- Umbrales: menos de 1 % de errores y p95 por debajo de 1 s, en total y por paso (solo pedidos a la app, no a
  Keycloak). El resumen muestra la latencia de cada paso.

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
`./k6/resumen.sh k6/resultados/aws-29-11/*vus.json` arma una tabla con pedidos/s, errores y p95 por paso.
Con el túnel abierto, Grafana queda en `http://localhost:3001` y `k6/metricas-aws.sh` saca de Prometheus
CPU, memoria, pedidos por segundo y las métricas del módulo para cada corrida guardada en `resultados/aws/`
(otra carpeta con `DIR=...`).

## Resultados

### En AWS, 29/11/2026 (con desglose por paso)

| Usuarios | Pedidos/s | p95 total | Errores | p95 ubicación | p95 estado | p95 cercanos | p95 reserva | p95 estimación |
|---|---|---|---|---|---|---|---|---|
| 50 | 20,7 | 8,1 s | 0 % | 1,2 s | 1,3 s | 9,8 s | 860 ms | 1,2 s |
| 100 | 11,4 | 24,7 s | 0 % | 18,7 s | 18,2 s | 43,2 s | 11,4 s | 18,6 s |

Del lado del servidor (`resultados/aws-29-11/g03-metricas-servidor.txt`): con 50 usuarios la API usa hasta 1,1
núcleos; con 100, solo 0,65, porque la instancia ya estaba usando 811 MB de swap. Redis tenía 4.099 claves
(se acumulan los conductores de cada prueba). No se repitieron 500 y 1000 porque el 28/11 dejaron al servidor sin
memoria.

### En AWS, 28/11/2026 (instancia de 2 vCPU y 2 GB, con simulador de M3)

| Usuarios | Pedidos/s | Latencia p95 | Errores |
|---|---|---|---|
| 50 | 23,7 | 6,7 s | 0 % |
| 100 | 20,3 | 13,5 s | 0 % |
| 500 | – | 60 s (timeout) | 100 % |
| 1000 | – | 60 s (timeout) | 100 % |

Del lado del servidor (Prometheus, `resultados/aws/metricas-servidor.txt`): con 50 y 100 usuarios la búsqueda de
cercanos (`m4_busqueda_cercanos_duracion`) marca un p95 de 10 s, que es el último límite del histograma (el valor
real puede ser mayor); la API usa como mucho ~1,1 núcleos y ~140 MB. Con 500 y 1000 la API deja de atender: la
memoria del proceso cae a ~32 MB (pasa a swap), la CPU queda en cero y no se procesan ubicaciones ni reservas. Se
recupera sola uno o dos minutos después de terminada la carga, sin reiniciarse. Captura del dashboard durante las
corridas: `resultados/aws/dashboard-g03-carga.png`.

### En una compu local (para comparar)

| Usuarios | Sin cercanos: pedidos/s | Sin cercanos: p95 | Con cercanos: pedidos/s | Con cercanos: p95 |
|---|---|---|---|---|
| 50 | 114 | 0,1 s | 19 | 8,2 s |
| 100 | 168 | 0,3 s | | |
| 500 | 200 | 2,7 s | 15,4 | 41 s (0 % de errores) |
| 1000 | 210 | 6 s | | |

## Hallazgos

1. **"Cercanos" es el cuello de botella.** Sin ese pedido la app sostiene ~200 pedidos/s; con él baja a ~20.
   En cada búsqueda lista **todas** las ubicaciones de Redis (la traza de un pedido muestra 194 `SCAN`; Tempo muestra cada span dos veces), calcula la
   distancia en Python para cada una y, por cada candidato, hace dos consultas a M3 (`/estado` y
   `/vehiculos/{id}`), una detrás de otra. El costo crece con el total de conductores.
2. **La API corre en un solo proceso, y cercanos arrastra a todos los pasos.** Uvicorn sin workers usa ~1 núcleo
   aunque la máquina tenga 2. Mientras cercanos lo ocupa, los demás pedidos esperan: con 100 usuarios ubicación,
   estado y estimación tardan ~18 s (p95), aunque por sí solos son instantáneos.
3. **La caída con 500 usuarios en AWS fue por memoria.** La instancia de 2 GB comparte la RAM con todo el stack de
   observabilidad: la API pasó a swap y hubo que reiniciar Tempo. La misma carga en una compu con 11 GB no dio
   errores (p95 de 41 s, CPU ~1,2 núcleos; `resultados/local/g03-con-cercanos-500vus*`).
4. **El rendimiento cae con el tiempo.** Cada búsqueda recorre todas las claves, que crecen con cada prueba:
   con 100 usuarios la capacidad bajó de 20,3 pedidos/s (28/11) a 11,4 (29/11).
5. **El rendimiento real depende de M3.** Con el simulador M3 responde al instante; con el M3 real cada consulta
   suma su latencia, así que conviene repetir la prueba cuando esté integrado.

Posibles mejoras: buscar con un índice geográfico de Redis (`GEOSEARCH`) en vez de listar todo, consultar a M3 en
lote o en paralelo y cachear sus respuestas unos segundos, correr la API con más de un worker y darle más memoria
a la instancia (o separar la observabilidad).
