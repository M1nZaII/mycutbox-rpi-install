#!/usr/bin/env bash
# OTA 후 a747a25(DNS 동기화 / 에러로그 순환 / 시계 보정)가 이 Pi에 실제로 반영됐는지 점검.
# rp3로 실행: bash ~/.pi/agent/scripts/check-ota-fixes.sh   (아무것도 바꾸지 않는다)
set -u
A=~/.pi/agent; C=mycutbox-composite-print
ok()   { printf 'OK     %s\n' "$*"; }
bad()  { printf '%-6s %s\n' "$1" "${*:2}"; }

echo "== 1. 파일 동기화 (agent 원본 ↔ 실행본) =="
while IFS='|' read -r kind s d; do
  if [ ! -e "$s" ]; then r="SKIP(agent에 없음)"
  elif [ ! -e "$d" ]; then r="MISSING"
  elif cmp -s "$s" "$d"; then r="OK"
  else r="DIFF"; fi
  printf '%-18s %-8s %s\n' "$r" "$kind" "$d"
done <<LIST
OTA|$A/mycutbox-ota-update.sh|/usr/local/bin/mycutbox-ota-update
설치시만|$A/scripts/https-time-fallback.sh|$HOME/.pi/https-time-fallback.sh
LIST

echo "== 2. DNS 동기화 (OTA 런처 → 컨테이너 resolv.conf) =="
grep -q 'sync_container_dns' /usr/local/bin/mycutbox-ota-update \
  && ok "런처에 sync_container_dns 있음" \
  || bad OLD "런처에 sync_container_dns 없음 → 전체 OTA 1회 후 런처가 갱신됨"
h=$(grep '^nameserver' /etc/resolv.conf); c=$(docker exec $C grep '^nameserver' /etc/resolv.conf 2>/dev/null)
if [ -z "$c" ]; then bad FAIL "컨테이너 nameserver 없음 (호스트: ${h:-없음})"
elif [ "$h" = "$c" ]; then ok "nameserver 일치: $(echo $c | tr '\n' ' ')"
else bad DIFF "호스트 [$(echo $h)] ≠ 컨테이너 [$(echo $c)] → 다음 network-online 때 동기화"; fi
docker exec $C getent hosts firestore.googleapis.com >/dev/null 2>&1 \
  && ok "컨테이너에서 firestore.googleapis.com 조회 성공" \
  || bad FAIL "컨테이너에서 firestore.googleapis.com 조회 실패"
journalctl --user-unit 'mycutbox-ota*' -b --no-pager 2>/dev/null | grep -E 'Synced host DNS|Could not sync DNS' | tail -2

echo "== 3. 에러로그 순환 (컨테이너 이미지의 print.mjs) =="
echo "agent AGENT_VERSION: $(cat $A/AGENT_VERSION)   실행 이미지: $(docker inspect -f '{{.Config.Image}}' $C)"
docker exec $C grep -q 'rotateErrorLogIfNeeded' /app/print.mjs 2>/dev/null \
  && ok "이미지 print.mjs에 rotateErrorLogIfNeeded 있음" \
  || bad OLD "이미지에 순환 코드 없음 → 새 이미지 태그 릴리스/OTA 필요"
docker exec $C sh -c 'ls -lh /home/rp3/.cache/mycutbox/print-error.log* 2>/dev/null' | awk '{print "       " $5 "  " $NF}'

echo "== 4. 시계 보정 타이머 (root, install.sh 재실행 시 설치) =="
t=mycutbox-time-fallback.timer
[ "$(systemctl is-enabled $t 2>/dev/null)" = enabled ] && [ "$(systemctl is-active $t 2>/dev/null)" = active ] \
  && ok "$t enabled+active (다음 실행: $(systemctl show -p NextElapseUSecRealtime --value $t))" \
  || bad MISSING "$t 미설치/비활성 → sudo로 install.sh 재실행 필요"
echo "       NTPSynchronized=$(timedatectl show -p NTPSynchronized --value)  now=$(date '+%F %T %Z')"
journalctl -u mycutbox-time-fallback.service -b --no-pager -o cat 2>/dev/null | grep time-fallback | tail -2
