#!/usr/bin/env bash
# Lee de Prometheus (por el tunel SSH en localhost:9091) lo que paso en el servidor durante cada corrida de k6.
export LC_NUMERIC=C
# Uso: ./k6/metricas-aws.sh  (usa los archivos k6/resultados/aws/<app>-<vus>.inicio/.fin)
PROM=${PROM:-http://localhost:9091}
DIR=${DIR:-$(cd "$(dirname "$0")" && pwd)/resultados/aws}

q() { # consulta en rango y devuelve "max promedio"
  curl -s "$PROM/api/v1/query_range" --data-urlencode "query=$1" -d start="$2" -d end="$3" -d step=15 |
    jq -r '[.data.result[0].values[]?[1]|tonumber|select(. == . and . < 1e300)] | if length==0 then "s/d s/d" else "\(max) \(add/length)" end'
}
inc() { # aumento de un contador en la ventana
  curl -s "$PROM/api/v1/query" --data-urlencode "query=$1" -d time="$2" | jq -r '[.data.result[]?.value[1]|tonumber]|add // 0|floor'
}

printf "%-10s %-12s %-14s %-16s %-16s %-14s %-12s %s\n" corrida "pedidos/s" "p95 servidor" "p95 cercanos" "CPU (nucleos)" "memoria MB" ubicaciones reservas
for f in "$DIR"/*.inicio; do
  n=$(basename "$f" .inicio); s=$(cat "$f"); e=$(cat "$DIR/$n.fin"); d=$((e - s))
  read -r rps_max _ <<<"$(q 'sum(rate(http_server_duration_milliseconds_count[1m]))' "$s" "$e")"
  read -r p95_max _ <<<"$(q 'histogram_quantile(0.95, sum(rate(http_server_duration_milliseconds_bucket[1m])) by (le))' "$s" "$e")"
  read -r cer_max _ <<<"$(q 'histogram_quantile(0.95, sum(rate(m4_busqueda_cercanos_duracion_seconds_bucket[1m])) by (le))' "$s" "$e")"
  read -r cpu_max cpu_avg <<<"$(q 'sum(rate(process_cpu_time_seconds_total[1m]))' "$s" "$e")"
  read -r mem_max _ <<<"$(q 'sum(process_memory_usage_bytes)' "$s" "$e")"
  ubi=$(inc "sum(increase(m4_ubicaciones_procesadas_total[${d}s]))" "$e")
  res=$(curl -s "$PROM/api/v1/query" --data-urlencode "query=sum by (resultado) (increase(m4_reservas_total[${d}s]))" -d time="$e" |
    jq -r '[.data.result[]|"\(.metric.resultado // "?")=\(.value[1]|tonumber|floor)"]|join(" ")')
  printf "%-10s %-12.1f %-14s %-16s %-16s %-14.0f %-12s %s\n" "$n" "${rps_max/s\/d/0}" \
    "$(awk -v v="$p95_max" 'BEGIN{printf (v=="s/d")?"s/d":"%.0f ms", v}')" \
    "$(awk -v v="$cer_max" 'BEGIN{printf (v=="s/d")?"s/d":"%.2f s", v}')" \
    "$(awk -v m="$cpu_max" -v a="$cpu_avg" 'BEGIN{printf "max %.2f / prom %.2f", m, a}')" \
    "$(awk -v v="$mem_max" 'BEGIN{print v/1048576}')" "$ubi" "$res"
done
