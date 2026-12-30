#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/demo"
export MSYS_NO_PATHCONV=1
fail() { echo "FAIL: $1"; exit 1; }
dc() { docker compose -p s13e5 "$@"; }
trap 'dc down -v -t 1 >/dev/null 2>&1' EXIT
q() { dc exec -T prometheus promtool query instant http://localhost:9090 "$1" 2>/dev/null; }
targets() { curl -s "http://127.0.0.1:9195/api/v1/targets?state=active" | grep -o '"scrapePool":"service"' | wc -l; }
wait_n() { local s=$SECONDS; for i in $(seq 40); do [[ $(targets) == "$1" ]] && { echo "$1 container -> Prometheus thấy $1 target sau $((SECONDS-s)) giây"; return; }; sleep 1; done; fail "không thấy $1 target"; }

echo "== 1. Auto-scaling: không sửa cấu hình, không restart Prometheus"
dc up -d --scale service=2 >/dev/null 2>&1 || fail up; wait_n 2
dc up -d --scale service=6 >/dev/null 2>&1; wait_n 6
dc up -d --scale service=1 >/dev/null 2>&1; wait_n 1

echo "== 2. Cronjob chạy xong rồi tắt, đẩy kết quả qua Pushgateway"
docker run --rm --network s13e5_default curlimages/curl:latest sh -c \
  'printf "backup_records 1234\nbackup_last_success_timestamp_seconds %s\n" "$(date +%s)" | curl -s --data-binary @- http://pushgateway:9091/metrics/job/backup-dem'
echo "Container cronjob đã bị xóa."
for i in $(seq 20); do r=$(q backup_records || true); [[ $r == *1234* ]] && break; sleep 1; done
echo "$r"; [[ $r == *1234* ]] || fail pushgateway

echo "== 3. Điểm yếu của Pushgateway: số cũ nằm lại, up không nói gì về cronjob"
sleep 12
echo "tuổi dữ liệu (giây): $(q 'time() - backup_last_success_timestamp_seconds')"
echo "$(q 'up{job="pushgateway"}')"

echo "== 4. Một service chết: Pull thấy ngay qua up"
dc pause service >/dev/null 2>&1
for i in $(seq 40); do r=$(q 'up{job="service"} == 0' || true); [[ -n $r ]] && break; sleep 1; done
echo "$r"; [[ -n $r ]] || fail "up không về 0"
dc unpause service >/dev/null 2>&1

echo "== 5. Cú pháp mẫu Eureka / Consul / Kubernetes"
docker run --rm -v "$(pwd -W 2>/dev/null || pwd)/service-discovery-examples.yml:/c.yml:ro" --entrypoint promtool prom/prometheus:latest check config --syntax-only /c.yml
echo "== PASS"
